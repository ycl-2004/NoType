import Foundation
import Testing
@testable import Typeless

/// Opt-in measurement of the wait after stop: real recordings replayed at microphone speed through
/// the real model, once per stream policy. See docs/decisions/015-decode-at-pauses.md.
///
/// - `NOTYPE_R2T2_REPLAY_DIR`: a directory of 16 kHz mono WAV files, replayed in name order and
///   once more joined into a single long dictation.
/// - `NOTYPE_R2T2_REPLAY_OUT`: a file that receives one JSON line per replay.
/// - `NOTYPE_R2T2_REPLAY_GAPS`: seconds between the last speech and stop (default `0.3,1.0`).
/// - `NOTYPE_R2T2_REPLAY_SEGMENTS`: minimum segment durations to compare (default: the standard one).
///
/// Uses the installed model, the user's hotword list, 中文优先 and 简体. It does not record a
/// microphone, press keys, or touch the clipboard.
struct R2T2StreamReplayTests {
    private struct Row: Encodable {
        let clip: String
        let gap: Double
        let policy: String
        let audioSeconds: Double
        let stopWaitMilliseconds: Int
        let decodes: Int
        let decodeMilliseconds: Int
        let raw: String
        let text: String
    }

    @Test
    func replaysRecordingsAtMicrophoneSpeed() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["NOTYPE_R2T2_REPLAY_DIR"],
              let output = environment["NOTYPE_R2T2_REPLAY_OUT"] else { return }
        #expect(R2T2Paths.validationError() == nil)

        let files = try FileManager.default
            .contentsOfDirectory(at: URL(fileURLWithPath: directory), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "wav" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        let recordings = try files.map {
            (name: $0.deletingPathExtension().lastPathComponent,
             samples: try AudioSamplesLoader.loadSamples(for: RecordedAudioClip(fileURL: $0)))
        }
        try #require(recordings.isEmpty == false)

        let gaps = Self.numbers(environment["NOTYPE_R2T2_REPLAY_GAPS"]) ?? [0.3, 1.0]
        let standard = R2T2StreamPolicy.standard
        var policies = [(name: "whole-tail", policy: R2T2StreamPolicy(
            pauseDuration: nil,
            minimumSegmentDuration: standard.minimumSegmentDuration,
            resumedSpeechDuration: standard.resumedSpeechDuration
        ))]
        for minimum in Self.numbers(environment["NOTYPE_R2T2_REPLAY_SEGMENTS"]) ?? [standard.minimumSegmentDuration] {
            var policy = standard
            policy.minimumSegmentDuration = minimum
            policies.append((name: "pause-\(Int(minimum))s", policy: policy))
        }

        let runtime = TimedRuntime(try R2T2LlamaRuntime(modelURL: R2T2Paths.modelURL, projectorURL: R2T2Paths.projectorURL))
        let hotwords = HotwordStore.standard.promptContext()
        // The first decode after a load is slower than every later one.
        _ = try await runtime.transcribe(samples: recordings[0].samples, language: .chinese, hotwords: hotwords)

        let outputURL = URL(fileURLWithPath: output)
        FileManager.default.createFile(atPath: output, contents: nil)
        let handle = try FileHandle(forWritingTo: outputURL)
        defer { try? handle.close() }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]

        for gap in gaps {
            var clips = recordings.map { (name: $0.name, samples: Self.clip($0.samples, lead: nil, tail: gap)) }
            let joined = recordings.enumerated().flatMap { index, recording in
                Self.clip(recording.samples, lead: 0.3, tail: index == recordings.count - 1 ? gap : 0.3)
            }
            clips.append((name: "joined", samples: joined))

            for clip in clips {
                for (name, policy) in policies {
                    await runtime.reset()
                    let session = R2T2StreamSession(
                        runtime: runtime, language: .chinese, chineseScriptPreference: .simplified,
                        hotwords: hotwords, policy: policy
                    )
                    let stream = R2T2AudioStream(session: session)
                    let clock = ContinuousClock()
                    let recordingStarted = clock.now
                    var offset = 0
                    while offset < clip.samples.count {
                        // A chunk exists once the microphone has finished capturing it.
                        let end = min(offset + 320, clip.samples.count)
                        try await clock.sleep(until: recordingStarted + .seconds(Double(end) / Double(R2T2Paths.sampleRate)))
                        stream.append(Array(clip.samples[offset..<end]))
                        offset = end
                    }
                    let stopped = clock.now
                    let raw = try await stream.finish()
                    let wait = clock.now - stopped

                    let row = Row(
                        clip: clip.name, gap: gap, policy: name,
                        audioSeconds: Double(clip.samples.count) / Double(R2T2Paths.sampleRate),
                        stopWaitMilliseconds: wait.wholeMilliseconds,
                        decodes: await runtime.decodes,
                        decodeMilliseconds: await runtime.decodeTime.wholeMilliseconds,
                        raw: raw,
                        text: TranscriptPostProcessor.clean(raw, preferredLanguage: .chinese, chineseScriptPreference: .simplified)
                    )
                    try handle.write(contentsOf: try encoder.encode(row) + Data("\n".utf8))
                    #expect(raw.isEmpty == false)
                }
            }
        }
    }

    /// The recording from `lead` seconds before its first speech (or from its start) to `tail`
    /// seconds after its last.
    private static func clip(_ samples: [Float], lead: Double?, tail: Double) -> [Float] {
        let vad = AudioEnergyVAD()
        let activity = vad.voiceActivity(in: samples)
        guard let first = activity.firstIndex(of: true), let last = activity.lastIndex(of: true) else { return samples }
        let rate = Double(R2T2Paths.sampleRate)
        let start = lead.map { max(0, first * vad.frameLengthSamples - Int($0 * rate)) } ?? 0
        let end = min(samples.count, (last + 1) * vad.frameLengthSamples + Int(tail * rate))
        return Array(samples[start..<end])
    }

    private static func numbers(_ list: String?) -> [Double]? {
        list.map { $0.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) } }
    }
}

/// Counts the decodes one replay asks for and how long they took.
private actor TimedRuntime: R2T2Runtime {
    private let base: any R2T2Runtime
    private(set) var decodes = 0
    private(set) var decodeTime: Duration = .zero

    init(_ base: any R2T2Runtime) { self.base = base }

    func reset() {
        decodes = 0
        decodeTime = .zero
    }

    func transcribe(samples: [Float], language: DictationRecognitionLanguage, hotwords: String) async throws -> String {
        let clock = ContinuousClock()
        let started = clock.now
        defer {
            decodes += 1
            decodeTime += clock.now - started
        }
        return try await base.transcribe(samples: samples, language: language, hotwords: hotwords)
    }
}
