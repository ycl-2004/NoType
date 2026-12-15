import Foundation
import Testing
@testable import Typeless

struct R2T2PauseDecodingShadowTests {
    @Test
    func theSameTextMatches() {
        let result = R2T2PauseDecodingShadow.compare(dictation: "今天先到这里。", shadow: "今天先到这里。")
        #expect(result.match == .same)
        #expect(result.missing == 0 && result.extra == 0 && result.lostEnding == 0)
    }

    @Test
    func punctuationSpacingAndCaseAreNotADifferenceInWhatWasSaid() {
        let result = R2T2PauseDecodingShadow.compare(dictation: "先看 Parser，再看日志。", shadow: "先看parser。再看日志")
        #expect(result.match == .punctuation)
        #expect(result.missing == 0 && result.extra == 0 && result.lostEnding == 0)
    }

    @Test
    func aDroppedEndingIsCountedFromTheEnd() {
        let result = R2T2PauseDecodingShadow.compare(dictation: "今天先到这里，明天再继续。", shadow: "今天先到这里。")
        #expect(result.match == .different)
        #expect(result.missing == 5)
        #expect(result.extra == 0)
        #expect(result.lostEnding == 5)
    }

    @Test
    func aDifferenceInTheMiddleLosesNoEnding() {
        let result = R2T2PauseDecodingShadow.compare(dictation: "把阈值调低一点再试", shadow: "把预值调低一点再试")
        #expect(result.match == .different)
        #expect(result.missing == 1)
        #expect(result.extra == 1)
        #expect(result.lostEnding == 0)
    }

    /// A recording with a pause long enough to cut at. The replay decodes each side of the pause
    /// on its own, and a recognizer that hears the same words either way gives the same text.
    @Test
    func aRecordingCutAtAPauseStillMatches() async throws {
        let recording = StreamTestAudio.speech(seconds: 7) + StreamTestAudio.silence(seconds: 1)
            + StreamTestAudio.speech(seconds: 3) + StreamTestAudio.silence(seconds: 0.2)
        let report = try await R2T2PauseDecodingShadow.replay(
            recording, dictation: "啊啊啊啊啊啊啊啊啊啊", runtime: LoudSecondsRuntime(), language: .mixed, hotwords: ""
        )
        #expect(report.match == .same)
        #expect(report.audioSamples == recording.count)
        #expect(report.cuts == [120_000])
        #expect(report.stop.hasPrefix("path=decoded tail=3.70s segments=1 "))
        #expect(report.logLine.hasPrefix(
            "match=same audio=11.20s dictation=10 shadow=10 missing=0 extra=0 lostEnding=0 cuts=7.50 path=decoded tail=3.70s"
        ))
    }

    /// Silence at the end that the replay never decodes: the text it reuses must already be whole.
    @Test
    func aSilentEndingIsReusedWithoutLosingText() async throws {
        let recording = StreamTestAudio.speech(seconds: 3) + StreamTestAudio.silence(seconds: 2)
        let report = try await R2T2PauseDecodingShadow.replay(
            recording, dictation: "啊啊啊", runtime: LoudSecondsRuntime(), language: .mixed, hotwords: ""
        )
        #expect(report.match == .same)
        #expect(report.cuts.isEmpty)
        #expect(report.stop.hasPrefix("path=reused tail=5.00s segments=0 "))
    }

    /// What the shadow exists to catch: a replay that stops listening before the speaker did.
    @Test
    func aReplayThatDropsTheEndingIsReportedAsDifferent() async throws {
        let recording = StreamTestAudio.speech(seconds: 3) + StreamTestAudio.silence(seconds: 2)
        let report = try await R2T2PauseDecodingShadow.replay(
            recording, dictation: "啊啊啊然后呢", runtime: LoudSecondsRuntime(), language: .mixed, hotwords: ""
        )
        #expect(report.match == .different)
        #expect(report.lostEnding == 3)
    }

    @Test
    func cancellingTheReplayStopsItsDecode() async throws {
        let runtime = NeverFinishingRuntime()
        let replay = Task {
            try await R2T2PauseDecodingShadow.replay(
                StreamTestAudio.speech(seconds: 2) + StreamTestAudio.silence(seconds: 1),
                dictation: "", runtime: runtime, language: .mixed, hotwords: ""
            )
        }
        await runtime.waitForDecode()
        replay.cancel()
        await #expect(throws: CancellationError.self) { try await replay.value }
        #expect(await runtime.cancelled)
    }
}

/// One character for each second of loud audio, however the audio is cut.
private actor LoudSecondsRuntime: R2T2Runtime {
    func transcribe(samples: [Float], language: DictationRecognitionLanguage, hotwords: String) async throws -> String {
        String(repeating: "啊", count: samples.count(where: { $0 > 0.05 }) / R2T2Paths.sampleRate)
    }
}

private actor NeverFinishingRuntime: R2T2Runtime {
    private(set) var cancelled = false
    private var started = false
    private var waiter: CheckedContinuation<Void, Never>?

    func waitForDecode() async {
        if started { return }
        await withCheckedContinuation { waiter = $0 }
    }

    func transcribe(samples: [Float], language: DictationRecognitionLanguage, hotwords: String) async throws -> String {
        started = true
        waiter?.resume()
        waiter = nil
        do { try await Task.sleep(for: .seconds(60)) } catch {
            cancelled = true
            throw error
        }
        return ""
    }
}
