import Testing
@testable import Typeless

struct TranscriptionEngineTests {
    @Test
    func transcriptResultPreservesRecognizedText() {
        let result = TranscriptResult(text: "Hello 你好")

        #expect(result.text == "Hello 你好")
        #expect(result.rawText == "Hello 你好")
    }

    @Test
    func transcriptResultCanPreserveRawTranscript() {
        let result = TranscriptResult(text: "开会 tomorrow", rawText: "嗯 开会 tomorrow")

        #expect(result.text == "开会 tomorrow")
        #expect(result.rawText == "嗯 开会 tomorrow")
    }

    @Test
    func audioEnergyVADDetectsSpeechFrames() {
        let vad = AudioEnergyVAD()
        let silence = [Float](repeating: 0, count: vad.frameLengthSamples)
        let speech = [Float](repeating: 0.1, count: vad.frameLengthSamples)

        #expect(vad.voiceActivity(in: silence + speech) == [false, true])
    }

    @Test
    func transcriptPostProcessorRemovesStandaloneFillers() {
        let cleaned = TranscriptPostProcessor.clean(
            "嗯 我想在 Slack 发一个 message 给 Amy you know",
            preferredLanguage: .chinese
        )

        #expect(cleaned == "我想在 Slack 发一个 message 给 Amy")
    }

    @Test
    func transcriptPostProcessorKeepsMeaningfulMixedContent() {
        let cleaned = TranscriptPostProcessor.clean(
            "然后 我们明天 sync 一下 roadmap",
            preferredLanguage: .mixed
        )

        #expect(cleaned == "我们明天 sync 一下 roadmap")
    }

    @Test
    func transcriptPostProcessorKeepsLikeYouKnowAndIMeanAsRealWords() {
        #expect(TranscriptPostProcessor.clean("I like it", preferredLanguage: .english) == "I like it")
        #expect(
            TranscriptPostProcessor.clean("I really like this design", preferredLanguage: .english)
                == "I really like this design"
        )
        #expect(
            TranscriptPostProcessor.clean("you know the answer", preferredLanguage: .english)
                == "you know the answer"
        )
        #expect(TranscriptPostProcessor.clean("I mean it", preferredLanguage: .english) == "I mean it")
        #expect(
            TranscriptPostProcessor.clean("this looks like a bug", preferredLanguage: .english)
                == "this looks like a bug"
        )
    }

    @Test
    func transcriptPostProcessorKeepsTrailingLikeButDropsTrailingYouKnow() {
        #expect(
            TranscriptPostProcessor.clean("what's it like", preferredLanguage: .english)
                == "what's it like"
        )
        #expect(
            TranscriptPostProcessor.clean("it went well you know", preferredLanguage: .english)
                == "it went well"
        )
    }

    @Test
    func transcriptPostProcessorRemovesFillersThatArePausedOnBothSides() {
        #expect(
            TranscriptPostProcessor.clean("I was, like, really tired", preferredLanguage: .english)
                == "I was, really tired"
        )
        #expect(
            TranscriptPostProcessor.clean("we should, you know, ship it", preferredLanguage: .english)
                == "we should, ship it"
        )
    }

    @Test
    func transcriptPostProcessorStillRemovesMeaninglessDisfluencies() {
        #expect(TranscriptPostProcessor.clean("um I think so", preferredLanguage: .english) == "I think so")
        #expect(TranscriptPostProcessor.clean("uh yes", preferredLanguage: .english) == "yes")
        #expect(
            TranscriptPostProcessor.clean("嗯 我想在 Slack 发个 message", preferredLanguage: .mixed)
                == "我想在 Slack 发个 message"
        )
    }

    @Test
    func transcriptPostProcessorLeavesConnectedChineseSpeechUntouched() {
        let spoken = "你先帮我看一下就是我们现在语音输入的话就是我们可能讲一句话然后它传给模型"

        #expect(TranscriptPostProcessor.clean(spoken, preferredLanguage: .mixed) == spoken)
    }

    @Test(arguments: [
        ("嗯，好的，我看一下。", "好的，我看一下。"), ("然后，我们再 push 上去。", "我们再 push 上去。"),
        ("嗯。好的。", "好的。"), ("好的，嗯，我知道了。", "好的，我知道了。"),
        ("可以。嗯，就这样。", "可以。就这样。"), ("Um, can you check this?", "can you check this?"),
        ("Right. Um, I think so.", "Right. I think so."), (".env 文件", ".env 文件")
    ])
    func aFillerTakesItsMarkWithIt(spoken: String, expected: String) {
        #expect(TranscriptPostProcessor.clean(spoken, preferredLanguage: .chinese) == expected)
    }

    @Test(arguments: ["嗯。", "啊，", "就是。"])
    func aFillerOnItsOwnIsKept(spoken: String) {
        #expect(TranscriptPostProcessor.clean(spoken, preferredLanguage: .chinese) == spoken)
    }

    /// R2T2 does not invent the sign-offs Whisper did, so one at the end was said (ADR-021).
    @Test(arguments: [
        "好的，谢谢。", "我们明天再同步一次进度 Thank you", "这样就可以了，谢谢大家。", "谢谢大家",
        "这个视频的字幕由我来写。"
    ])
    func transcriptPostProcessorKeepsTheWordsAtTheEnd(spoken: String) {
        #expect(TranscriptPostProcessor.clean(spoken, preferredLanguage: .chinese) == spoken)
    }

    @Test
    func transcriptPostProcessorCanConvertToTraditionalChinese() {
        let cleaned = TranscriptPostProcessor.clean(
            "后台开发要先发给Amy确认",
            preferredLanguage: .chinese,
            chineseScriptPreference: .traditional
        )

        #expect(cleaned == "後台開發要先發給Amy確認")
    }

    @Test
    func transcriptPostProcessorCanConvertToSimplifiedChinese() {
        let cleaned = TranscriptPostProcessor.clean(
            "後台開發要先發給Amy確認",
            preferredLanguage: .mixed,
            chineseScriptPreference: .simplified
        )

        #expect(cleaned == "后台开发要先发给Amy确认")
    }
}

struct ChineseSpacingTests {
    @Test
    func chunkBoundarySpacesBetweenHanCharactersAreRemoved() {
        let cleaned = TranscriptPostProcessor.clean(
            "我们用的是本地的麦克风输入 采样率是16000赫兹",
            preferredLanguage: .chinese,
            chineseScriptPreference: .simplified
        )

        #expect(cleaned == "我们用的是本地的麦克风输入采样率是16000赫兹")
    }

    @Test
    func spacesAroundLatinTextInMixedSentencesSurvive() {
        let cleaned = TranscriptPostProcessor.clean(
            "等下我们用 GitHub Action 跑一遍 CI",
            preferredLanguage: .mixed,
            chineseScriptPreference: .followModel
        )

        #expect(cleaned == "等下我们用 GitHub Action 跑一遍 CI")
    }

    @Test
    func spaceAfterFullWidthPunctuationIsRemoved() {
        let cleaned = TranscriptPostProcessor.clean(
            "回到这个app里面来使用。 或者是怎么样的， 用 GitHub 跑一遍。 GitHub 很好",
            preferredLanguage: .mixed,
            chineseScriptPreference: .followModel
        )

        #expect(cleaned == "回到这个app里面来使用。或者是怎么样的，用 GitHub 跑一遍。GitHub 很好")
    }

    @Test
    func droppedFillerDoesNotLeaveDoublePunctuation() {
        // Observed in a real dictation: "很多，然后。 只是" was inserted as "很多，。 只是".
        let cleaned = TranscriptPostProcessor.clean(
            "我其实用它用的很多，然后。 只是最近变慢了，，然后，我才想回来",
            preferredLanguage: .mixed,
            chineseScriptPreference: .followModel
        )

        #expect(cleaned == "我其实用它用的很多。只是最近变慢了，我才想回来")
    }

    @Test
    func spacesBetweenHanAndDigitsAreLeftAlone() {
        let cleaned = TranscriptPostProcessor.clean(
            "采样率是 16000 赫兹",
            preferredLanguage: .chinese,
            chineseScriptPreference: .simplified
        )

        #expect(cleaned == "采样率是 16000 赫兹")
    }
}
