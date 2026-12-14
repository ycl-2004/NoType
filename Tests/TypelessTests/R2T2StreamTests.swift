import Foundation
import Testing
@testable import Typeless

struct R2T2StreamTests {
    @Test
    func stopDrainsEveryAudioChunkInOrderWithoutPreviewWork() async throws {
        let runtime = SampleRecordingRuntime()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel, previewsEnabled: false)
        let stream = R2T2AudioStream(session: session)
        let chunks = (0..<1_000).map { [Float($0)] }
        for chunk in chunks { stream.append(chunk) }
        let result = try await stream.finish()
        let seen = await runtime.seen
        #expect(seen.flatMap { $0 } == chunks.flatMap { $0 })
        #expect(seen.count == 1)
        #expect(result == "1000")
    }

    @Test
    func fiveMinuteRecordingIsBoundedAndEverySampleIsDecodedOnce() async throws {
        let runtime = SampleRecordingRuntime()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel, previewsEnabled: false)
        let stream = R2T2AudioStream(session: session)
        let second = [Float](repeating: 0.1, count: R2T2Paths.sampleRate)
        for _ in 0..<300 { stream.append(second) }
        _ = try await stream.finish()
        let seen = await runtime.seen
        #expect(seen.count > 1)
        #expect(seen.allSatisfy { $0.count <= R2T2SegmentDecoder.maximumSamples })
        #expect(seen.reduce(0) { $0 + $1.count } == 300 * R2T2Paths.sampleRate)
    }

    @Test
    func exactPreviewIsReusedAtStop() async throws {
        let runtime = SampleRecordingRuntime()
        let preview = StreamTestSignal()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel,
                                       onPreview: { _ in Task { await preview.signal() } })
        await session.append([Float](repeating: 0.1, count: 16_000))
        await preview.wait()
        let result = try await session.finish()
        #expect(result == "16000")
        #expect(await runtime.seen.count == 1)
    }

    @Test
    func previewBackoffAvoidsDecodingEvery320Milliseconds() async throws {
        let runtime = SampleRecordingRuntime()
        let preview = StreamTestSignal()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel,
                                       onPreview: { _ in Task { await preview.signal() } })
        await session.append([Float](repeating: 0.1, count: 5_120))
        await preview.wait()
        for _ in 0..<5 { await session.append([Float](repeating: 0.1, count: 5_120)) }
        _ = try await session.finish()
        #expect(await runtime.seen.count == 2) // first preview, then final tail
    }

    @Test
    func stopCancelsAPreviewThatCannotCoverTheFinalAudio() async throws {
        let runtime = SlowFirstDecodeRuntime(firstDecode: .seconds(30))
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel)
        await session.append([Float](repeating: 0.1, count: 16_000))
        await runtime.waitForFirstDecode()
        // Speech continues while the preview decodes, so the preview can no longer be reused.
        await session.append([Float](repeating: 0.1, count: 16_000))

        let clock = ContinuousClock()
        let started = clock.now
        let result = try await session.finish()
        #expect(clock.now - started < .seconds(5))
        #expect(result == "32000")
        #expect(await runtime.cancelledFirstDecode)
    }

    @Test
    func stopWaitsForAPreviewThatCoversTheFinalAudio() async throws {
        let runtime = SlowFirstDecodeRuntime(firstDecode: .milliseconds(200))
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel)
        await session.append([Float](repeating: 0.1, count: 16_000))
        await runtime.waitForFirstDecode()

        let result = try await session.finish()
        #expect(result == "16000")
        #expect(await runtime.calls == 1)
        #expect(await runtime.cancelledFirstDecode == false)
    }

    @Test
    func pauseDecodeIsTheFinalTextWhenOnlySilenceFollows() async throws {
        let runtime = SampleRecordingRuntime()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel, policy: .decodingAtPauses, previewsEnabled: false)
        await session.append(StreamTestAudio.speech(seconds: 2))
        await session.append(StreamTestAudio.silence(seconds: 0.5))
        await session.append(StreamTestAudio.silence(seconds: 1))
        let result = try await session.finish()
        // Speech plus the 0.5 s kept after it; the later silence is never decoded.
        #expect(result == "40000")
        #expect(await runtime.seen.map(\.count) == [40_000])
    }

    @Test
    func speechAfterAShortPauseIsDecodedTogetherWithWhatCameBefore() async throws {
        let runtime = SampleRecordingRuntime()
        let preview = StreamTestSignal()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel, policy: .decodingAtPauses, previewsEnabled: false,
                                       onPreview: { _ in Task { await preview.signal() } })
        await session.append(StreamTestAudio.speech(seconds: 2))
        await session.append(StreamTestAudio.silence(seconds: 0.6))
        await preview.wait()
        await session.append(StreamTestAudio.speech(seconds: 1))
        let result = try await session.finish()
        // Two seconds is below the minimum segment, so the pause decode was only a preview.
        #expect(result == "57600")
        #expect(await runtime.seen.map(\.count) == [40_000, 57_600])
    }

    @Test
    func aLongEnoughPauseIsCommittedOnceSpeechResumes() async throws {
        let runtime = SampleRecordingRuntime()
        let preview = StreamTestSignal()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel, policy: .decodingAtPauses, previewsEnabled: false,
                                       onPreview: { _ in Task { await preview.signal() } })
        await session.append(StreamTestAudio.speech(seconds: 7))
        await session.append(StreamTestAudio.silence(seconds: 0.6))
        await preview.wait()
        await session.append(StreamTestAudio.speech(seconds: 1))
        let result = try await session.finish()
        // Stop owes only the audio after the committed pause: 0.1 s of silence and 1 s of speech.
        #expect(result == "120000 17600")
        #expect(await runtime.seen.map(\.count) == [120_000, 17_600])
    }

    @Test
    func aClickAfterAPauseCommitsNothingAndLosesNothing() async throws {
        let runtime = SampleRecordingRuntime()
        let preview = StreamTestSignal()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel, policy: .decodingAtPauses, previewsEnabled: false,
                                       onPreview: { _ in Task { await preview.signal() } })
        await session.append(StreamTestAudio.speech(seconds: 7))
        await session.append(StreamTestAudio.silence(seconds: 0.6))
        await preview.wait()
        await session.append(StreamTestAudio.speech(seconds: 0.1))
        let result = try await session.finish()
        // 0.1 s of sound is not the speaker continuing, but it may be a word: decode everything.
        #expect(result == "123200")
        #expect(await runtime.seen.map(\.count) == [120_000, 123_200])
    }

    @Test
    func anEmptyPauseDecodeIsNeverCommitted() async throws {
        let runtime = EmptyFirstDecodeRuntime()
        let preview = StreamTestSignal()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel, policy: .decodingAtPauses, previewsEnabled: false,
                                       onPreview: { _ in Task { await preview.signal() } })
        await session.append(StreamTestAudio.speech(seconds: 7))
        await session.append(StreamTestAudio.silence(seconds: 0.6))
        await preview.wait()
        await session.append(StreamTestAudio.speech(seconds: 1))
        let result = try await session.finish()
        #expect(result == "137600")
        #expect(await runtime.seen == [120_000, 137_600])
    }

    @Test
    func aPauseDecodeReplacesARunningPreview() async throws {
        let runtime = SlowFirstDecodeRuntime(firstDecode: .seconds(30))
        let preview = StreamTestSignal()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel, policy: .decodingAtPauses,
                                       onPreview: { _ in Task { await preview.signal() } })
        await session.append(StreamTestAudio.speech(seconds: 1))
        await runtime.waitForFirstDecode()
        await session.append(StreamTestAudio.silence(seconds: 0.6))
        await preview.wait()

        let clock = ContinuousClock()
        let started = clock.now
        let result = try await session.finish()
        #expect(clock.now - started < .seconds(5))
        #expect(result == "24000")
        #expect(await runtime.cancelledFirstDecode)
        #expect(await runtime.calls == 2)
    }

    @Test
    func silenceAloneIsNeverPreviewed() async throws {
        let runtime = SampleRecordingRuntime()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel, policy: .decodingAtPauses)
        for _ in 0..<30 { await session.append(StreamTestAudio.silence(seconds: 0.1)) }
        #expect(await runtime.seen.isEmpty)
        // The detector heard nothing, which is exactly when its judgement must not discard audio.
        let result = try await session.finish()
        #expect(result == "48000")
    }

    @Test
    func dictationDecodesTheWholeTailAtStop() async throws {
        let runtime = SampleRecordingRuntime()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel, previewsEnabled: false)
        await session.append(StreamTestAudio.speech(seconds: 7))
        await session.append(StreamTestAudio.silence(seconds: 1))
        await session.append(StreamTestAudio.speech(seconds: 1))
        let result = try await session.finish()
        #expect(result == "144000")
        #expect(await runtime.seen.map(\.count) == [144_000])
    }

    @Test
    func progressIsCountedFromTheStartOfTheRecordingAcrossSegments() async throws {
        let runtime = SampleRecordingRuntime()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel, previewsEnabled: false)
        // 30 s without a pause: one segment is cut at the limit and the rest is decoded at stop.
        for _ in 0..<30 { await session.append(StreamTestAudio.speech(seconds: 1)) }
        _ = try await session.finish()
        let progress = await session.progress
        try #require(progress.count == 2)
        #expect(progress[0].samples <= R2T2SegmentDecoder.maximumSamples)
        #expect(progress[1].samples == 480_000)
        #expect(progress[0].characters < progress[1].characters)
    }

    /// The built-in microphone at a low input volume: the click of the shortcut is over the
    /// detector's threshold and the speech after it is not.
    @Test
    func speechTheDetectorCannotHearIsPreviewedAndDecodedInFull() async throws {
        let runtime = SampleRecordingRuntime()
        let preview = StreamTestSignal()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel,
                                       onPreview: { _ in Task { await preview.signal() } })
        await session.append(StreamTestAudio.speech(seconds: 0.1))
        await session.append(StreamTestAudio.quietSpeech(seconds: 0.9))
        await preview.wait()
        for _ in 0..<20 { await session.append(StreamTestAudio.quietSpeech(seconds: 0.1)) }
        let result = try await session.finish()
        #expect(result == "48000")
        #expect(await runtime.seen.map(\.count) == [16_000, 48_000])
    }

    /// Why `decodingAtPauses` is not what dictation uses (ADR-015): the detector takes the quiet
    /// speech for the silence after a pause, and stop returns the text decoded before it.
    @Test
    func pauseDecodingLosesSpeechTheDetectorCannotHear() async throws {
        let runtime = SampleRecordingRuntime()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel, policy: .decodingAtPauses,
                                       previewsEnabled: false)
        await session.append(StreamTestAudio.speech(seconds: 0.1))
        for _ in 0..<29 { await session.append(StreamTestAudio.quietSpeech(seconds: 0.1)) }
        let result = try await session.finish()
        withKnownIssue("AudioEnergyVAD's fixed threshold is above quiet speech") {
            #expect(result == "48000")
        }
    }

    @Test
    func everyDecodeInASessionCarriesItsHotwords() async throws {
        let runtime = HotwordRecordingRuntime()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel, hotwords: "热词：\nGhostty")
        await session.append([Float](repeating: 0.1, count: 16_000))
        _ = try await session.finish()
        let seen = await runtime.hotwords
        #expect(seen.isEmpty == false)
        #expect(seen.allSatisfy { $0 == "热词：\nGhostty" })
    }

    @Test
    func decoderRetriesLimitsWithoutLosingEitherHalf() async throws {
        let runtime = SampleRecordingRuntime(limit: 16_000)
        let samples = (0..<32_000).map { Float($0) }
        let text = try await R2T2SegmentDecoder.transcribe(samples, runtime: runtime, language: .english, hotwords: "")
        #expect(text == "16000 16000")
        let seen = await runtime.seen
        #expect(seen.filter { $0.count <= 16_000 }.flatMap { $0 } == samples)
    }

    @Test
    func irreducibleLimitFailsInsteadOfReturningPartialText() async throws {
        let runtime = SampleRecordingRuntime(limit: 0)
        await #expect(throws: TranscriptionError.self) {
            try await R2T2SegmentDecoder.transcribe([Float](repeating: 0.1, count: 16_000),
                                                  runtime: runtime, language: .mixed, hotwords: "")
        }
    }

    @Test
    func cancelledSessionCannotReturnText() async throws {
        let runtime = SampleRecordingRuntime()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel, previewsEnabled: false)
        await session.append([0.1])
        await session.cancel()
        await #expect(throws: CancellationError.self) { try await session.finish() }
        #expect(await runtime.seen.isEmpty)
    }
}

private actor SampleRecordingRuntime: R2T2Runtime {
    private(set) var seen: [[Float]] = []
    let limit: Int?
    init(limit: Int? = nil) { self.limit = limit }
    func transcribe(samples: [Float], language: DictationRecognitionLanguage, hotwords: String) async throws -> String {
        seen.append(samples)
        if let limit, samples.count > limit { throw R2T2DecodeError.limitReached }
        return String(samples.count)
    }
}

/// Holds the first decode open, like a preview still running when the user stops.
private actor SlowFirstDecodeRuntime: R2T2Runtime {
    private(set) var calls = 0
    private(set) var cancelledFirstDecode = false
    private let firstDecode: Duration
    private let firstDecodeStarted = StreamTestSignal()
    init(firstDecode: Duration) { self.firstDecode = firstDecode }
    func waitForFirstDecode() async { await firstDecodeStarted.wait() }
    func transcribe(samples: [Float], language: DictationRecognitionLanguage, hotwords: String) async throws -> String {
        calls += 1
        if calls == 1 {
            await firstDecodeStarted.signal()
            do { try await Task.sleep(for: firstDecode) } catch {
                cancelledFirstDecode = true
                throw error
            }
        }
        return String(samples.count)
    }
}

private enum StreamTestAudio {
    /// Loud enough for `AudioEnergyVAD` to hear as speech.
    static func speech(seconds: Double) -> [Float] {
        [Float](repeating: 0.1, count: Int(seconds * Double(R2T2Paths.sampleRate)))
    }

    /// Speech below `AudioEnergyVAD`'s threshold.
    static func quietSpeech(seconds: Double) -> [Float] {
        [Float](repeating: 0.01, count: Int(seconds * Double(R2T2Paths.sampleRate)))
    }

    static func silence(seconds: Double) -> [Float] {
        [Float](repeating: 0, count: Int(seconds * Double(R2T2Paths.sampleRate)))
    }
}

/// Returns no text for its first decode, like R2T2's empty transcripts in Auto (known issue 13).
private actor EmptyFirstDecodeRuntime: R2T2Runtime {
    private(set) var seen: [Int] = []
    func transcribe(samples: [Float], language: DictationRecognitionLanguage, hotwords: String) async throws -> String {
        seen.append(samples.count)
        return seen.count == 1 ? "" : String(samples.count)
    }
}

private actor HotwordRecordingRuntime: R2T2Runtime {
    private(set) var hotwords: [String] = []
    func transcribe(samples: [Float], language: DictationRecognitionLanguage, hotwords: String) async throws -> String {
        self.hotwords.append(hotwords)
        return String(samples.count)
    }
}

private actor StreamTestSignal {
    private var fired = false
    private var waiter: CheckedContinuation<Void, Never>?
    func signal() { fired = true; waiter?.resume(); waiter = nil }
    func wait() async {
        if fired { return }
        await withCheckedContinuation { waiter = $0 }
    }
}

struct R2T2PromptTests {
    @Test
    func hotwordsGoInTheSystemTurnAndTheUserTurnHoldsOnlyAudio() {
        let prompt = R2T2Prompt.text(language: .mixed, hotwords: "  Ghostty, Claude Code \n")
        #expect(prompt == "<|im_start|>system\nGhostty, Claude Code<|im_end|>\n<|im_start|>user\n<__media__><|im_end|>\n<|im_start|>assistant\n")
    }

    @Test
    func aForcedLanguageIsPrefilledInTheAssistantTurn() {
        #expect(R2T2Prompt.text(language: .chinese, hotwords: "").hasSuffix("<|im_start|>assistant\nlanguage Chinese<asr_text>"))
        #expect(R2T2Prompt.text(language: .english, hotwords: "").hasSuffix("<|im_start|>assistant\nlanguage English<asr_text>"))
    }
}
