import Foundation
import Testing
@testable import Typeless

struct R2T2StreamTests {
    @Test
    func contextGrowsOnlyWhenTheWholeOutputNoLongerFits() throws {
        #expect(R2T2DecodeBudget.outputTokens == 1_024)
        #expect(try R2T2DecodeBudget.contextSize(promptTokens: 1_023) == 2_048)
        #expect(try R2T2DecodeBudget.contextSize(promptTokens: 1_024) == 4_096)
        #expect(try R2T2DecodeBudget.contextSize(promptTokens: 3_071) == 4_096)
        #expect(try R2T2DecodeBudget.contextSize(promptTokens: 3_072) == 8_192)
        #expect(try R2T2DecodeBudget.contextSize(promptTokens: 7_167) == 8_192)
        #expect(throws: R2T2DecodeError.limitReached) {
            try R2T2DecodeBudget.contextSize(promptTokens: 7_168)
        }
    }

    @Test
    func stopPreviewsKeepsTheLastSyllableForFinalAndShadowWithoutAnotherPreview() async throws {
        let runtime = SampleRecordingRuntime()
        let session = R2T2StreamSession(runtime: runtime, language: .chinese,
                                       chineseScriptPreference: .simplified, keepsRecording: true)
        let speech = StreamTestAudio.speech(seconds: 0.3)
        let ending = StreamTestAudio.quietSpeech(seconds: 0.2)
        await session.append(speech)
        await session.stopPreviews()
        await session.append(ending) // crosses the first preview threshold
        await session.settle()
        #expect(await runtime.seen.isEmpty)
        _ = try await session.finish()
        #expect(await runtime.seen == [speech + ending])
        #expect(await session.takeRecording() == speech + ending)
    }

    @Test(.timeLimit(.minutes(1)))
    func aPreviewBecomesObsoleteWhenTheEndingArrives() async throws {
        let runtime = SlowFirstDecodeRuntime(firstDecode: .seconds(30))
        let session = R2T2StreamSession(runtime: runtime, language: .chinese,
                                       chineseScriptPreference: .simplified)
        await session.append(StreamTestAudio.speech(seconds: 1))
        await runtime.waitForFirstDecode()
        await session.stopPreviews()
        await session.append(StreamTestAudio.quietSpeech(seconds: 0.1))
        await session.settle()
        #expect(await runtime.cancelledFirstDecode)
        #expect(try await session.finish() == "17600")
        #expect(await runtime.calls == 2)
    }

    @Test
    func longerLivePreviewsBackOffWhileProvidingUpdatesThroughTheWholeSegment() async throws {
        let runtime = SampleRecordingRuntime()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel)
        let block = StreamTestAudio.speech(seconds: 0.1)
        for _ in 0..<240 {
            await session.append(block)
            await session.settle()
        }
        let previews = await runtime.seen.map { $0.count / block.count }
        // 81 and 161 are the first previews after an eight-second audio block is finished.
        #expect(previews == [4, 24, 44, 81, 135, 161, 221])
        #expect(try await session.finish() == "384000")
    }

    @Test
    func shadowReceivesEveryCommittedSegmentAndFinalTailOnceInOrder() async throws {
        let session = R2T2StreamSession(runtime: SampleRecordingRuntime(), language: .chinese,
                                       chineseScriptPreference: .simplified, previewsEnabled: false,
                                       keepsRecording: true)
        let blocks = (1...52).map { StreamTestAudio.level(Float($0) / 100, seconds: 1) }
        for block in blocks {
            await session.append(block)
            await session.settle()
        }
        _ = try await session.finish()
        #expect(await session.cuts.count >= 2)
        #expect(await session.takeRecording() == blocks.flatMap { $0 })
        #expect(await session.takeRecording().isEmpty)
    }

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
        let session = R2T2StreamSession(runtime: runtime, language: .chinese,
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
    func silenceAfterAPauseIsNotPreviewed() async throws {
        let runtime = SampleRecordingRuntime()
        let preview = StreamTestSignal()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel, policy: .decodingAtPauses,
                                       onPreview: { _ in Task { await preview.signal() } })
        await session.append(StreamTestAudio.speech(seconds: 1))
        await preview.wait()
        await session.append(StreamTestAudio.silence(seconds: 0.5))
        // Long enough for another preview to be due, had there been anything new to show.
        for _ in 0..<30 { await session.append(StreamTestAudio.silence(seconds: 0.1)) }
        let result = try await session.finish()
        #expect(result == "24000")
        #expect(await runtime.seen.map(\.count) == [16_000, 24_000])
    }

    /// With nothing louder to compare it with, silence cannot be told from quiet speech, which is
    /// exactly when the detector's judgement must not discard audio.
    @Test
    func aRecordingWithNoKnownRoomNoiseIsDecodedInFull() async throws {
        let runtime = SampleRecordingRuntime()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel, policy: .decodingAtPauses,
                                       previewsEnabled: false)
        for _ in 0..<30 { await session.append(StreamTestAudio.silence(seconds: 0.1)) }
        let result = try await session.finish()
        #expect(result == "48000")
        #expect(await runtime.seen.map(\.count) == [48_000])
    }

    /// A stretch that passed for a pause while the room seemed louder is speech once a quieter
    /// stretch shows what the room really sounds like. Nothing is cut there.
    @Test
    func aPauseThatTurnsOutLouderThanTheRoomIsNotCutAt() async throws {
        let runtime = SampleRecordingRuntime()
        let preview = StreamTestSignal()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel, policy: .decodingAtPauses, previewsEnabled: false,
                                       onPreview: { _ in Task { await preview.signal() } })
        await session.append(StreamTestAudio.speech(seconds: 7))
        await session.append(StreamTestAudio.level(0.004, seconds: 0.9))
        await preview.wait()
        await session.append(StreamTestAudio.level(0.000_5, seconds: 0.5))
        let result = try await session.finish()
        #expect(result == "134400")
        #expect(await runtime.seen.map(\.count) == [120_000, 134_400])
        #expect(await session.cuts.isEmpty)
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

    /// The built-in microphone at a low input volume: the click of the shortcut is far louder
    /// than the speech after it.
    @Test
    func quietSpeechAfterALoudClickIsPreviewedAndDecodedInFull() async throws {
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

    /// What a fixed threshold got wrong (ADR-015): it took the quiet speech after one loud frame
    /// for the silence after a pause, and stop returned the text decoded before it.
    @Test
    func pauseDecodingKeepsQuietSpeechAfterALoudClick() async throws {
        let runtime = SampleRecordingRuntime()
        let session = R2T2StreamSession(runtime: runtime, language: .mixed,
                                       chineseScriptPreference: .followModel, policy: .decodingAtPauses,
                                       previewsEnabled: false)
        await session.append(StreamTestAudio.speech(seconds: 0.1))
        for _ in 0..<29 { await session.append(StreamTestAudio.quietSpeech(seconds: 0.1)) }
        let result = try await session.finish()
        #expect(result == "48000")
        #expect(await runtime.seen.map(\.count) == [48_000])
    }

    @Test
    func aSessionKeepsItsRecordingOnlyWhenAsked() async throws {
        let audio = StreamTestAudio.speech(seconds: 30)
        for keeps in [false, true] {
            let session = R2T2StreamSession(runtime: SampleRecordingRuntime(), language: .mixed,
                                           chineseScriptPreference: .followModel, previewsEnabled: false,
                                           keepsRecording: keeps)
            await session.append(audio)
            _ = try await session.finish()
            // Segments are dropped from the buffer as they are committed; the recording is whole.
            #expect(await session.takeRecording() == (keeps ? audio : []))
            #expect(await session.takeRecording().isEmpty)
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

struct R2T2WaitMarkerTests {
    private let speech = StreamTestAudio.speech(seconds: 1)

    @Test
    func onlyMarkersAtTheEndAreRemoved() {
        #expect(R2T2WaitMarker.removed(from: "那你的|") == "那你的")
        #expect(R2T2WaitMarker.removed(from: "work ||") == "work")
        #expect(R2T2WaitMarker.removed(from: "|").isEmpty)
        #expect(R2T2WaitMarker.removed(from: "a | b") == "a | b")
    }

    @Test
    func finishedAudioIsDecodedAgainWithSilenceWhenTheModelWaits() async throws {
        let runtime = ScriptedRuntime(["那你的|", "那你的 actor"])
        let text = try await R2T2SegmentDecoder.transcribe(speech, runtime: runtime, language: .chinese, hotwords: "")
        #expect(text == "那你的 actor")
        #expect(await runtime.seen == [speech, speech + R2T2WaitMarker.silence])
    }

    @Test
    func finishedAudioIsDecodedOnceWhenTheModelDoesNotWait() async throws {
        let runtime = ScriptedRuntime(["那你的 actor"])
        _ = try await R2T2SegmentDecoder.transcribe(speech, runtime: runtime, language: .chinese, hotwords: "")
        #expect(await runtime.seen == [speech])
    }

    @Test(arguments: [("嗯，|", "嗯，"), ("", "嗯，")])
    func aMarkerNeverReachesTheTextEvenIfTheModelKeepsWaiting(second: String, expected: String) async throws {
        let runtime = ScriptedRuntime(["嗯，|", second])
        let text = try await R2T2SegmentDecoder.transcribe(speech, runtime: runtime, language: .chinese, hotwords: "")
        #expect(text == expected)
    }

    @Test
    func aPreviewHidesTheMarkerAndIsNotTakenAsTheFinalText() async throws {
        let runtime = ScriptedRuntime(["那你的|", "那你的|", "那你的 actor"])
        let shown = PreviewLog()
        let session = R2T2StreamSession(runtime: runtime, language: .chinese, chineseScriptPreference: .simplified,
                                       onPreview: { shown.append($0) })
        await session.append(speech)
        await session.settle()
        #expect(shown.texts == ["那你的"])
        // Nothing arrived after the preview, so without the marker it would have been reused.
        #expect(try await session.finish() == "那你的 actor")
        #expect(await runtime.seen == [speech, speech, speech + R2T2WaitMarker.silence])
    }

    @Test
    func aSegmentCutFromALongRecordingIsCompletedToo() async throws {
        let runtime = ScriptedRuntime(["前半|", "前半段", "后半段"])
        let session = R2T2StreamSession(runtime: runtime, language: .chinese, chineseScriptPreference: .simplified,
                                       previewsEnabled: false)
        await session.append(StreamTestAudio.speech(seconds: 25))
        await session.settle()
        #expect(try await session.finish() == "前半段后半段")
    }
}

struct R2T2AutoTests {
    private let speech = StreamTestAudio.speech(seconds: 1)

    @Test
    func anEmptyAutoDecodeIsTriedAgainChineseFirst() async throws {
        let runtime = ScriptedRuntime(["", "帮我 check 一下"])
        let text = try await R2T2SegmentDecoder.transcribe(speech, runtime: runtime, language: .mixed, hotwords: "")
        #expect(text == "帮我 check 一下")
        #expect(await runtime.languages == [.mixed, .chinese])
        #expect(await runtime.seen == [speech, speech])
    }

    @Test(arguments: [DictationRecognitionLanguage.chinese, .english])
    func aChosenLanguageIsNotTriedAgain(language: DictationRecognitionLanguage) async throws {
        let runtime = ScriptedRuntime([""])
        #expect(try await R2T2SegmentDecoder.transcribe(speech, runtime: runtime, language: language, hotwords: "").isEmpty)
        #expect(await runtime.languages == [language])
    }

    @Test
    func autoIsNotTriedAgainWhenItWroteSomething() async throws {
        let runtime = ScriptedRuntime(["language English<asr_text>Hello"])
        #expect(try await R2T2SegmentDecoder.transcribe(speech, runtime: runtime, language: .mixed, hotwords: "") == "Hello")
        #expect(await runtime.languages == [.mixed])
    }
}

struct R2T2AudioBlocksTests {
    private let rate = R2T2Paths.sampleRate

    @Test
    func finishedBlocksAreSharedAndTheUnfinishedOneIsNot() {
        let recording = Self.tone(seconds: 20)
        let preview = R2T2AudioBlocks(Array(recording[..<(17 * rate)]))
        #expect(R2T2AudioBlocks(recording).shared(with: preview) == 2)
        #expect(R2T2AudioBlocks(recording).shared(with: R2T2AudioBlocks(Array(recording[..<(9 * rate)]))) == 1)
        // The last frame of a block needs 200 samples more than the block.
        #expect(R2T2AudioBlocks(recording).shared(with: R2T2AudioBlocks(Array(recording[..<(8 * rate)]))) == 0)
        #expect(R2T2AudioBlocks(recording).shared(with: R2T2AudioBlocks(Array(recording[..<(8 * rate + 200)]))) == 1)
        #expect(R2T2AudioBlocks(recording).shared(with: R2T2AudioBlocks()) == 0)
    }

    @Test
    func nothingIsSharedOnceSomethingLouderWasSaid() {
        var recording = Self.tone(seconds: 20)
        let preview = R2T2AudioBlocks(Array(recording[..<(17 * rate)]))
        for index in (18 * rate)..<(19 * rate) { recording[index] *= 1.2 }
        #expect(R2T2AudioBlocks(recording).shared(with: preview) == 0)
    }

    @Test
    func anotherRecordingSharesNothing() {
        let recording = Self.tone(seconds: 20)
        var other = recording
        other[100] = 0
        #expect(R2T2AudioBlocks(recording).shared(with: R2T2AudioBlocks(other)) == 0)
    }

    @Test
    func theSameRecordingSharesEverything() {
        let recording = Self.tone(seconds: 3)
        #expect(R2T2AudioBlocks(recording).shared(with: R2T2AudioBlocks(recording)) == .max)
    }

    @Test
    func theNextBlockFinishesJustAfterEightSeconds() {
        #expect(R2T2AudioBlocks.nextFinish(after: 0) == 8 * rate + 200)
        #expect(R2T2AudioBlocks.nextFinish(after: 8 * rate + 199) == 8 * rate + 200)
        #expect(R2T2AudioBlocks.nextFinish(after: 8 * rate + 200) == 16 * rate + 200)
    }

    private static func tone(seconds: Int) -> [Float] {
        (0..<(seconds * R2T2Paths.sampleRate)).map { 0.1 * sin(Float($0 % 16_000) * 0.2) }
    }
}

/// Returns the given texts in order.
private actor ScriptedRuntime: R2T2Runtime {
    private(set) var seen: [[Float]] = []
    private(set) var languages: [DictationRecognitionLanguage] = []
    private var texts: [String]
    init(_ texts: [String]) { self.texts = texts }
    func transcribe(samples: [Float], language: DictationRecognitionLanguage, hotwords: String) async throws -> String {
        seen.append(samples)
        languages.append(language)
        return texts.removeFirst()
    }
}

private final class PreviewLog: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: [String] = []
    var texts: [String] { lock.withLock { stored } }
    func append(_ text: String) { lock.withLock { stored.append(text) } }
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

enum StreamTestAudio {
    /// 20 dB below full scale.
    static func speech(seconds: Double) -> [Float] { level(0.1, seconds: seconds) }

    /// 20 dB softer than `speech`, as ordinary speech is on the built-in microphone.
    static func quietSpeech(seconds: Double) -> [Float] { level(0.01, seconds: seconds) }

    static func silence(seconds: Double) -> [Float] { level(0, seconds: seconds) }

    static func level(_ level: Float, seconds: Double) -> [Float] {
        [Float](repeating: level, count: Int((seconds * Double(R2T2Paths.sampleRate)).rounded()))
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
