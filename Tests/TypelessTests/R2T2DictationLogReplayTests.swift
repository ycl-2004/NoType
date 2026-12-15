import Foundation
import Testing
@testable import Typeless

/// Opt-in check of pause finding against real dictations, from the debug log alone. See
/// docs/decisions/015-decode-at-pauses.md.
///
/// - `NOTYPE_R2T2_LOG_REPLAY`: a NoType debug log. Every dictation in it that has an
///   `R2T2: envelope` and an `R2T2: progress` line is replayed.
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
            let frameLength = AudioEnergyVAD().frameLengthSamples
            for level in dictation.frames {
                let amplitude = level >= RoomNoiseGate.quietest ? 0 : Float(pow(10, -Double(level) / 20))
                await session.append([Float](repeating: amplitude, count: frameLength))
                await session.settle()
            }
            _ = try await session.finish()
            let decoded = await runtime.decoded
            let reused = (await session.stopSummary ?? "").hasPrefix("path=reused")
            let rate = Double(R2T2Paths.sampleRate)
            let total = Double(dictation.frames.count) / 10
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
            let later = dictation.progress.dropLast().filter { $0.seconds >= listenedUntil - TrailingSilenceTrimmer.keptPadding }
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

    private static func dictations(in log: URL) throws -> [Dictation] {
        var dictations: [Dictation] = []
        var frames: [Int]?
        var owed = 0.0
        for line in try String(contentsOf: log, encoding: .utf8).split(separator: "\n") {
            if let range = line.range(of: "R2T2: stop "), let tail = line[range.upperBound...].firstMatch(of: /tail=([0-9.]+)s/) {
                owed = Double(tail.1) ?? 0
            } else if let range = line.range(of: "R2T2: envelope ") {
                let digits = Array(line[range.upperBound...])
                frames = stride(from: 0, to: digits.count - 1, by: 2).compactMap { Int(String(digits[$0...$0 + 1])) }
            } else if let range = line.range(of: "R2T2: progress "), let envelope = frames {
                let progress = line[range.upperBound...].split(separator: " ").compactMap { entry -> (seconds: Double, characters: Int)? in
                    let parts = entry.split(separator: "=")
                    guard parts.count == 2, let seconds = Double(parts[0].dropLast()), let characters = Int(parts[1]) else { return nil }
                    return (seconds, characters)
                }
                dictations.append(Dictation(frames: envelope, progress: progress.sorted { $0.seconds < $1.seconds }, owed: owed))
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
