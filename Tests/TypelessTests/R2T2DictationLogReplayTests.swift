import Foundation
import Testing
@testable import Typeless

/// Opt-in check of pause finding against real dictations, from the debug log alone. See
/// docs/decisions/015-decode-at-pauses.md.
///
/// - `NOTYPE_R2T2_LOG_REPLAY`: a NoType debug log. Every dictation in it that has an
///   `R2T2: envelope` and an `R2T2: progress` line is replayed.
/// - `NOTYPE_R2T2_LOG_REPLAY_WAIT`: how many times faster than it was spoken to replay each
///   dictation when estimating the wait after stop, such as `10`. Unset skips the estimate.
///
/// The envelope holds each frame's level and nothing else, so the audio is rebuilt as frames of
/// that level and the recognizer is replaced by one that only reports how much it was given. What
/// is checked is where the session decides to decode, cut and stop listening, against where the
/// log says the text actually grew.
struct R2T2DictationLogReplayTests {
    private struct Dictation {
        let frames: [Int]
        /// Seconds into the recording and the characters there were by then, in time order.
        let progress: [(seconds: Double, characters: Int)]
        /// Seconds of audio the dictation itself still had to decode at stop.
        let owed: Double
        /// What the dictation's own `R2T2: stop` line reported.
        let segments: Int
        let finishMilliseconds: Double
        let decodes: Int
        let decodeMilliseconds: Double

        var seconds: Double { Double(frames.count) / 10 }
        var audio: [Float] {
            let frameLength = AudioFrameLevels().frameLengthSamples
            return frames.flatMap { level in
                [Float](repeating: level >= RoomNoiseGate.quietest ? 0 : Float(pow(10, -Double(level) / 20)), count: frameLength)
            }
        }
    }

    @Test
    func pausesFoundInLoggedDictationsNeverHoldText() async throws {
        guard let path = ProcessInfo.processInfo.environment["NOTYPE_R2T2_LOG_REPLAY"] else { return }
        let dictations = try Self.dictations(in: URL(fileURLWithPath: path))
        try #require(dictations.isEmpty == false)

        var knownRoom = 0, pauseDecodes = 0, cuts = 0, reusedEndings = 0, checkableEndings = 0
        var owedBefore = 0.0, owedAfter = 0.0
        for (index, dictation) in dictations.enumerated() {
            // The text may only grow where the gate, with what it knew by then, heard speech.
            var gate = RoomNoiseGate()
            let thresholds = dictation.frames.map { level -> Int? in
                gate.hear(level)
                return gate.silenceFrom
            }
            if gate.silenceFrom != nil { knownRoom += 1 }
            for (earlier, later) in zip(dictation.progress, dictation.progress.dropFirst()) where later.characters > earlier.characters {
                let last = min(dictation.frames.count, Int(later.seconds * 10)) - 1
                let first = min(Int(earlier.seconds * 10), last)
                guard last >= 0 else { continue }
                let heardSpeech = dictation.frames[first...last].contains { level in
                    thresholds[last].map { level < $0 } ?? true
                }
                #expect(heardSpeech, "dictation \(index): text grew between \(earlier.seconds)s and \(later.seconds)s in what was called silence")
            }

            // The session's own decisions on the same levels.
            let runtime = CountingRuntime()
            let session = R2T2StreamSession(
                runtime: runtime, language: .mixed, chineseScriptPreference: .followModel,
                policy: .decodingAtPauses, previewsEnabled: false, logsDiagnostics: false
            )
            let frameLength = AudioFrameLevels().frameLengthSamples
            let audio = dictation.audio
            for start in stride(from: 0, to: audio.count, by: frameLength) {
                await session.append(Array(audio[start..<start + frameLength]))
                await session.settle()
            }
            _ = try await session.finish()
            let decoded = await runtime.decoded
            let reused = (await session.stopSummary ?? "").hasPrefix("path=reused")
            let rate = Double(R2T2Paths.sampleRate)
            let total = dictation.seconds
            cuts += await session.cuts.count
            pauseDecodes += decoded.count - (reused ? 0 : 1)
            owedBefore += dictation.owed
            owedAfter += reused ? 0 : Double(decoded.last ?? 0) / rate

            guard reused, let cuts = Optional(await session.cuts), let kept = decoded.last else { continue }
            // The reused decode ends 0.5 s after the last speech the session heard. Whatever was
            // decoded from that speech's end onwards must already have had all the text.
            let listenedUntil = Double((cuts.last ?? 0) + kept) / rate
            guard listenedUntil < total else { continue }
            reusedEndings += 1
            let later = dictation.progress.dropLast().filter { $0.seconds >= listenedUntil - (R2T2StreamPolicy.decodingAtPauses.pauseDuration ?? 0) }
            if later.isEmpty == false { checkableEndings += 1 }
            let final = dictation.progress.last?.characters ?? 0
            for point in later {
                #expect(point.characters >= final, "dictation \(index): stopped listening at \(listenedUntil)s, text still grew after \(point.seconds)s")
            }
        }
        let count = Double(dictations.count)
        print(String(
            format: "log replay: dictations=%d knownRoom=%d pauseDecodes=%d cuts=%d reusedEndings=%d checkableEndings=%d owedAtStop=%.1fs->%.1fs",
            dictations.count, knownRoom, pauseDecodes, cuts, reusedEndings, checkableEndings, owedBefore / count, owedAfter / count
        ))
    }

    /// The wait after stop each policy would have had on the logged dictations, with the session
    /// run at the pace the audio arrived and decodes that take as long as the log says they took.
    ///
    /// An estimate, not a measurement: decode time is a straight-line fit to the log, a cancelled
    /// decode stops at once, and the recognizer never returns an empty segment. The same replay of
    /// what dictation does today is printed next to what the log recorded, to show how far off the
    /// model is.
    @Test
    func estimatesTheWaitAfterStopInLoggedDictations() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["NOTYPE_R2T2_LOG_REPLAY"],
              let compression = environment["NOTYPE_R2T2_LOG_REPLAY_WAIT"].flatMap(Double.init), compression >= 1 else { return }
        let dictations = try Self.dictations(in: URL(fileURLWithPath: path))
        let cost = try #require(Self.decodeCost(in: dictations))
        print(String(format: "wait estimate: a decode takes %.0f ms + %.0f ms per second of audio", cost.perDecode, cost.perSecond))

        var logged = 0.0, wholeTail = 0.0, atPauses = 0.0, faster = 0, slower = 0
        for (index, dictation) in dictations.enumerated() {
            let standard = try await Self.wait(after: dictation, policy: .standard, cost: cost, compression: compression)
            let pauses = try await Self.wait(after: dictation, policy: .decodingAtPauses, cost: cost, compression: compression)
            logged += dictation.finishMilliseconds
            wholeTail += standard
            atPauses += pauses
            if pauses < standard - 200 { faster += 1 }
            if pauses > standard + 200 { slower += 1 }
            print(String(format: "wait estimate: #%02d audio=%.1fs logged=%.0fms wholeTail=%.0fms atPauses=%.0fms",
                         index, dictation.seconds, dictation.finishMilliseconds, standard, pauses))
        }
        let count = Double(dictations.count)
        print(String(format: "wait estimate: dictations=%d logged=%.0fms wholeTail=%.0fms atPauses=%.0fms faster=%d slower=%d",
                     dictations.count, logged / count, wholeTail / count, atPauses / count, faster, slower))
    }

    /// Milliseconds a decode costs: a fixed part and a part for each second of audio, fitted to the
    /// dictations whose every decode is in the log. `nil` when they do not determine both.
    private static func decodeCost(in dictations: [Dictation]) -> (perDecode: Double, perSecond: Double)? {
        // Least squares for time = perDecode * decodes + perSecond * seconds, in closed form.
        var nn = 0.0, ns = 0.0, ss = 0.0, nt = 0.0, st = 0.0
        for dictation in dictations where dictation.segments == 0 && dictation.decodes == dictation.progress.count {
            let decodes = Double(dictation.decodes)
            let seconds = dictation.progress.reduce(0) { $0 + $1.seconds }
            nn += decodes * decodes
            ns += decodes * seconds
            ss += seconds * seconds
            nt += decodes * dictation.decodeMilliseconds
            st += seconds * dictation.decodeMilliseconds
        }
        let determinant = nn * ss - ns * ns
        guard determinant != 0 else { return nil }
        return ((nt * ss - st * ns) / determinant, (nn * st - ns * nt) / determinant)
    }

    private static func wait(
        after dictation: Dictation, policy: R2T2StreamPolicy,
        cost: (perDecode: Double, perSecond: Double), compression: Double
    ) async throws -> Double {
        let runtime = TimedRuntime(perDecode: cost.perDecode, perSecond: cost.perSecond, compression: compression)
        let session = R2T2StreamSession(
            runtime: runtime, language: .mixed, chineseScriptPreference: .followModel,
            policy: policy, logsDiagnostics: false
        )
        let stream = R2T2AudioStream(session: session)
        let audio = dictation.audio
        let clock = ContinuousClock()
        let started = clock.now
        var offset = 0
        while offset < audio.count {
            // A chunk exists once the microphone has finished capturing it.
            let end = min(offset + 320, audio.count)
            try await clock.sleep(until: started + .seconds(Double(end) / Double(R2T2Paths.sampleRate) / compression))
            stream.append(Array(audio[offset..<end]))
            offset = end
        }
        let stopped = clock.now
        _ = try await stream.finish()
        return (clock.now - stopped) / .milliseconds(1) * compression
    }

    private static func dictations(in log: URL) throws -> [Dictation] {
        var dictations: [Dictation] = []
        var frames: [Int]?
        var stop: (owed: Double, segments: Int, finish: Double, decodes: Int, decodeTime: Double) = (0, 0, 0, 0, 0)
        for line in try String(contentsOf: log, encoding: .utf8).split(separator: "\n") {
            if let range = line.range(of: "R2T2: stop "),
               let fields = line[range.upperBound...].firstMatch(of: /tail=([0-9.]+)s segments=([0-9]+) finish=([0-9]+)ms .*decodes=([0-9]+) decodeTime=([0-9]+)ms/) {
                stop = (Double(fields.1) ?? 0, Int(fields.2) ?? 0, Double(fields.3) ?? 0, Int(fields.4) ?? 0, Double(fields.5) ?? 0)
            } else if let range = line.range(of: "R2T2: envelope ") {
                let digits = Array(line[range.upperBound...])
                frames = stride(from: 0, to: digits.count - 1, by: 2).compactMap { Int(String(digits[$0...$0 + 1])) }
            } else if let range = line.range(of: "R2T2: progress "), let envelope = frames {
                let progress = line[range.upperBound...].split(separator: " ").compactMap { entry -> (seconds: Double, characters: Int)? in
                    let parts = entry.split(separator: "=")
                    guard parts.count == 2, let seconds = Double(parts[0].dropLast()), let characters = Int(parts[1]) else { return nil }
                    return (seconds, characters)
                }
                dictations.append(Dictation(
                    frames: envelope, progress: progress.sorted { $0.seconds < $1.seconds }, owed: stop.owed,
                    segments: stop.segments, finishMilliseconds: stop.finish, decodes: stop.decodes, decodeMilliseconds: stop.decodeTime
                ))
                frames = nil
            }
        }
        return dictations
    }
}

/// Reports how much audio it was given, in the order it was asked.
private actor CountingRuntime: R2T2Runtime {
    private(set) var decoded: [Int] = []
    func transcribe(samples: [Float], language: DictationRecognitionLanguage, hotwords: String) async throws -> String {
        decoded.append(samples.count)
        return String(samples.count)
    }
}

/// Takes as long over a decode as the log says decodes take, divided by the replay's speed.
private actor TimedRuntime: R2T2Runtime {
    private let perDecode: Double
    private let perSecond: Double
    private let compression: Double

    init(perDecode: Double, perSecond: Double, compression: Double) {
        self.perDecode = perDecode
        self.perSecond = perSecond
        self.compression = compression
    }

    func transcribe(samples: [Float], language: DictationRecognitionLanguage, hotwords: String) async throws -> String {
        let seconds = Double(samples.count) / Double(R2T2Paths.sampleRate)
        try await Task.sleep(for: .milliseconds(max(0, perDecode + perSecond * seconds) / compression))
        return String(samples.count)
    }
}
