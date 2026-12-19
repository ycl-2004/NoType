import Foundation
import Testing
@testable import Typeless

@MainActor
struct TranscriptionEngineRoutingTests {
    /// The rule that matters most: Auto asks for language detection, which macOS Speech cannot do.
    /// Honouring the preference there would force one language onto a mixed clip — R2T2 is the
    /// local multilingual fallback.
    @Test
    func autoAlwaysUsesR2T2EvenWhenMacOSSpeechIsPreferred() {
        #expect(TranscriptionEngineChoice.appleSpeech.resolvedEngine(for: .mixed) == .r2t2)
        #expect(TranscriptionEngineChoice.r2t2.resolvedEngine(for: .mixed) == .r2t2)
    }

    @Test
    func singleLanguageModesHonourTheMacOSSpeechPreference() {
        guard TranscriptionEngineChoice.isAppleSpeechAvailable else { return }

        #expect(TranscriptionEngineChoice.appleSpeech.resolvedEngine(for: .chinese) == .appleSpeech)
        #expect(TranscriptionEngineChoice.appleSpeech.resolvedEngine(for: .english) == .appleSpeech)
    }

    @Test
    func choosingR2T2KeepsEveryModeOnR2T2() {
        for language in DictationRecognitionLanguage.allCases {
            #expect(TranscriptionEngineChoice.r2t2.resolvedEngine(for: language) == .r2t2)
        }
    }

    @Test
    func newInstallsStartOnR2T2() {
        let appState = AppState(userDefaults: makeIsolatedDefaults())
        #expect(appState.selectedTranscriptionEngine == .r2t2)
    }

    /// Whisper, Qwen3-ASR and SenseVoice were removed; a saved preference for any of them must
    /// still load a working local engine.
    @Test(arguments: ["bundledWhisper", "qwen3ASR", "senseVoice"])
    func savedPreferenceForARemovedEngineLoadsR2T2(rawValue: String) {
        let defaults = makeIsolatedDefaults()
        defaults.set(rawValue, forKey: "transcriptionEngine")
        #expect(AppState(userDefaults: defaults).selectedTranscriptionEngine == .r2t2)
    }

    @Test
    func routingStreamsWheneverTheDictationReachesR2T2() async throws {
        let appState = AppState(userDefaults: makeIsolatedDefaults())
        let r2t2 = RoutingStreamingSpyEngine()
        let router = RoutingTranscriptionEngine(
            appState: appState,
            makeAppleEngine: { RoutingSpyEngine(name: "apple") },
            makeR2T2Engine: { r2t2 }
        )

        #expect(router.canStream)
        appState.setTranscriptionEngine(.appleSpeech)
        appState.setRecognitionLanguage(.mixed)
        #expect(router.canStream, "Auto falls back to R2T2, so it streams too")
        if TranscriptionEngineChoice.isAppleSpeechAvailable {
            appState.setRecognitionLanguage(.chinese)
            #expect(router.canStream == false)
        }
        appState.setTranscriptionEngine(.r2t2)

        let sink = try await router.beginStreaming(
            language: .mixed,
            chineseScriptPreference: .followModel
        )
        sink([0.1, 0.2, 0.3])
        await router.stopPreviews()
        #expect(r2t2.previewsStopped)
        let result = try await router.finishStreaming()

        #expect(r2t2.beginCount == 1)
        #expect(r2t2.chunkCount == 1)
        #expect(result.text == "streamed")
    }

    @Test
    func routerSendsSingleLanguageDictationToMacOSSpeech() async throws {
        guard TranscriptionEngineChoice.isAppleSpeechAvailable else { return }
        let appState = AppState(userDefaults: makeIsolatedDefaults())
        appState.setTranscriptionEngine(.appleSpeech)
        let apple = RoutingSpyEngine(name: "apple")
        let r2t2 = RoutingSpyEngine(name: "r2t2")
        let router = RoutingTranscriptionEngine(
            appState: appState,
            makeAppleEngine: { apple },
            makeR2T2Engine: { r2t2 }
        )

        _ = try await router.transcribe(makeClip(), language: .chinese, chineseScriptPreference: .simplified)

        #expect(apple.transcribeCount == 1)
        #expect(r2t2.transcribeCount == 0)
    }

    @Test
    func routerSendsAutoDictationToR2T2DespiteTheMacOSSpeechPreference() async throws {
        let appState = AppState(userDefaults: makeIsolatedDefaults())
        appState.setTranscriptionEngine(.appleSpeech)
        let apple = RoutingSpyEngine(name: "apple")
        let r2t2 = RoutingSpyEngine(name: "r2t2")
        let router = RoutingTranscriptionEngine(
            appState: appState,
            makeAppleEngine: { apple },
            makeR2T2Engine: { r2t2 }
        )

        _ = try await router.transcribe(makeClip(), language: .mixed, chineseScriptPreference: .followModel)

        #expect(r2t2.transcribeCount == 1)
        #expect(apple.transcribeCount == 0)
    }

    /// The local model costs seconds and gigabytes to load. A user who stays on macOS Speech must
    /// never pay for it, which is the entire reason the fast path is worth shipping.
    @Test
    func r2t2IsNeverBuiltWhileTheUserStaysOnMacOSSpeech() async throws {
        guard TranscriptionEngineChoice.isAppleSpeechAvailable else { return }
        let appState = AppState(userDefaults: makeIsolatedDefaults())
        appState.setTranscriptionEngine(.appleSpeech)
        appState.setRecognitionLanguage(.chinese)
        var r2t2BuildCount = 0
        let router = RoutingTranscriptionEngine(
            appState: appState,
            makeAppleEngine: { RoutingSpyEngine(name: "apple") },
            makeR2T2Engine: {
                r2t2BuildCount += 1
                return RoutingSpyEngine(name: "r2t2")
            }
        )

        await router.prewarm(language: appState.selectedRecognitionLanguage, chineseScriptPreference: .simplified)
        _ = try await router.transcribe(makeClip(), language: .chinese, chineseScriptPreference: .simplified)
        _ = try await router.transcribe(makeClip(), language: .english, chineseScriptPreference: .followModel)

        #expect(r2t2BuildCount == 0)
    }

    /// Switching modes must reuse the engine that was already built rather than rebuilding it,
    /// otherwise every dictation would reload the local model.
    @Test
    func eachEngineIsBuiltOnceAndReused() async throws {
        let appState = AppState(userDefaults: makeIsolatedDefaults())
        var r2t2BuildCount = 0
        let router = RoutingTranscriptionEngine(
            appState: appState,
            makeAppleEngine: { nil },
            makeR2T2Engine: {
                r2t2BuildCount += 1
                return RoutingSpyEngine(name: "r2t2")
            }
        )

        _ = try await router.transcribe(makeClip(), language: .mixed, chineseScriptPreference: .followModel)
        _ = try await router.transcribe(makeClip(), language: .chinese, chineseScriptPreference: .simplified)

        #expect(r2t2BuildCount == 1)
    }

    /// A settings file carried to an older Mac must not leave the app pointing at an engine that
    /// cannot run there.
    @Test
    func savedMacOSSpeechPreferenceDegradesWhenTheSystemCannotRunIt() {
        let defaults = makeIsolatedDefaults()
        defaults.set(TranscriptionEngineChoice.appleSpeech.rawValue, forKey: "transcriptionEngine")
        let appState = AppState(userDefaults: defaults)

        let expected: TranscriptionEngineChoice = TranscriptionEngineChoice.isAppleSpeechAvailable
            ? .appleSpeech
            : .r2t2
        #expect(appState.selectedTranscriptionEngine == expected)
    }

    @Test
    func engineChoicePersistsAcrossLaunches() {
        guard TranscriptionEngineChoice.isAppleSpeechAvailable else { return }
        let defaults = makeIsolatedDefaults()
        let first = AppState(userDefaults: defaults)
        first.setTranscriptionEngine(.appleSpeech)

        let second = AppState(userDefaults: defaults)
        #expect(second.selectedTranscriptionEngine == .appleSpeech)
    }

    @Test
    func switchingEnginesReleasesThePreviousModelButKeepsCurrentModelHot() async throws {
        guard TranscriptionEngineChoice.isAppleSpeechAvailable else { return }
        let appState = AppState(userDefaults: makeIsolatedDefaults())
        weak var oldEngine: RoutingSpyEngine?
        var builds = 0
        let router = RoutingTranscriptionEngine(
            appState: appState,
            makeAppleEngine: { RoutingSpyEngine(name: "apple") },
            makeR2T2Engine: {
                let engine = RoutingSpyEngine(name: "r2t2")
                oldEngine = engine
                builds += 1
                return engine
            }
        )
        _ = try await router.transcribe(makeClip(), language: .mixed, chineseScriptPreference: .followModel)
        #expect(oldEngine != nil)
        _ = try await router.transcribe(makeClip(), language: .mixed, chineseScriptPreference: .followModel)
        #expect(builds == 1)
        appState.setTranscriptionEngine(.appleSpeech)
        _ = try await router.transcribe(makeClip(), language: .chinese, chineseScriptPreference: .followModel)
        #expect(oldEngine == nil)
    }

    /// llama.cpp aborts during exit if a model is still loaded, so termination must drop it first.
    @Test
    func releasingResourcesDropsTheLoadedModel() async throws {
        let appState = AppState(userDefaults: makeIsolatedDefaults())
        weak var loaded: RoutingSpyEngine?
        let router = RoutingTranscriptionEngine(
            appState: appState,
            makeAppleEngine: { nil },
            makeR2T2Engine: {
                let engine = RoutingSpyEngine(name: "r2t2")
                loaded = engine
                return engine
            }
        )
        await router.prewarm(language: appState.selectedRecognitionLanguage, chineseScriptPreference: .simplified)
        #expect(loaded != nil)

        router.releaseResources()
        #expect(loaded == nil)
    }

    /// macOS Speech keeps one model per language, so the one that is loaded has to be the one selected.
    @Test
    func prewarmingPassesTheSelectedLanguageOn() async {
        guard TranscriptionEngineChoice.isAppleSpeechAvailable else { return }
        let appState = AppState(userDefaults: makeIsolatedDefaults())
        appState.setTranscriptionEngine(.appleSpeech)
        let apple = RoutingSpyEngine(name: "apple")
        let router = RoutingTranscriptionEngine(
            appState: appState, makeAppleEngine: { apple }, makeR2T2Engine: { RoutingSpyEngine(name: "r2t2") }
        )

        await router.prewarm(language: .english, chineseScriptPreference: .simplified)

        #expect(apple.prewarmed == [.english])
    }

    /// Switching away from an engine does not stop the load it had begun, and the menu must go on
    /// describing the engine in use.
    @Test
    func aReplacedEngineNoLongerReportsItsReadiness() async {
        guard TranscriptionEngineChoice.isAppleSpeechAvailable else { return }
        let appState = AppState(userDefaults: makeIsolatedDefaults())
        let r2t2 = RoutingSpyEngine(name: "r2t2"), apple = RoutingSpyEngine(name: "apple")
        let router = RoutingTranscriptionEngine(appState: appState, makeAppleEngine: { apple }, makeR2T2Engine: { r2t2 })
        var reported: [LocalModelReadiness] = []
        router.onModelReadinessChange = { reported.append($0) }

        await router.prewarm(language: .chinese, chineseScriptPreference: .simplified)
        r2t2.onModelReadinessChange?(.preparing)
        appState.setTranscriptionEngine(.appleSpeech)
        await router.prewarm(language: .chinese, chineseScriptPreference: .simplified)
        apple.onModelReadinessChange?(.ready)
        r2t2.onModelReadinessChange?(.failed("The download was interrupted"))

        #expect(reported == [.preparing, .ready])
    }

    private func makeClip() -> RecordedAudioClip {
        RecordedAudioClip(fileURL: URL(fileURLWithPath: "/tmp/routing-test.wav"), duration: 1)
    }

    private func makeIsolatedDefaults() -> UserDefaults {
        UserDefaults(suiteName: "RoutingTests-\(UUID().uuidString)")!
    }
}

@MainActor
private final class RoutingSpyEngine: TranscriptionEngine, LocalModelReadinessReporting {
    var onModelReadinessChange: ((LocalModelReadiness) -> Void)?
    let name: String
    private(set) var transcribeCount = 0
    private(set) var prewarmed: [DictationRecognitionLanguage] = []

    init(name: String) {
        self.name = name
    }

    func transcribe(
        _ clip: RecordedAudioClip,
        language: DictationRecognitionLanguage,
        chineseScriptPreference: ChineseScriptPreference
    ) async throws -> TranscriptResult {
        transcribeCount += 1
        return TranscriptResult(text: name)
    }

    func prewarm(language: DictationRecognitionLanguage, chineseScriptPreference: ChineseScriptPreference) async {
        prewarmed.append(language)
    }
}

@MainActor
private final class RoutingStreamingSpyEngine: StreamingTranscriptionEngine {
    let canStream = true
    private(set) var previewsStopped = false
    private(set) var beginCount = 0
    private(set) var chunkCount = 0

    func transcribe(
        _ clip: RecordedAudioClip,
        language: DictationRecognitionLanguage,
        chineseScriptPreference: ChineseScriptPreference
    ) async throws -> TranscriptResult {
        TranscriptResult(text: "streamed")
    }

    func beginStreaming(
        language: DictationRecognitionLanguage,
        chineseScriptPreference: ChineseScriptPreference
    ) async throws -> @Sendable ([Float]) -> Void {
        beginCount += 1
        return { [weak self] samples in
            Task { @MainActor [weak self] in
                guard let self, samples.isEmpty == false else { return }
                self.chunkCount += 1
            }
        }
    }

    func stopPreviews() async { previewsStopped = true }

    func finishStreaming() async throws -> TranscriptResult {
        // The sink is scheduled through a Task so allow the main actor one turn to process it.
        await Task.yield()
        return TranscriptResult(text: "streamed")
    }

    func cancelStreaming() {}
}
