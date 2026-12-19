import Combine
import Foundation
import Testing
@testable import Typeless

@MainActor
struct DictationCoordinatorTests {
    @Test
    func audioCaptureFailureNeverTranscribesOrTouchesClipboard() async throws {
        let appState = makeTestAppState()
        let engine = CallCountingTranscriptionEngine(result: .init(text: "incomplete"))
        let clipboard = StubClipboardStore()
        try clipboard.setText("previous")
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: FailedCaptureRecorder(),
            transcriptionEngine: engine,
            focusedTextInserter: StubFocusedTextInserter(),
            fallbackTextInserter: StubFallbackInserter(),
            clipboardStore: clipboard
        )
        await coordinator.toggleDictation()
        await coordinator.toggleDictation()
        #expect(engine.transcribeCallCount == 0)
        #expect(clipboard.text == "previous")
        #expect(appState.lastError != nil)
        #expect(appState.statusText == "Transcription failed")
        #expect(appState.lastError?.userMessage.contains("Audio capture failed") == true)
    }

    @Test
    func cancelWhileRecordingDeletesTheAudioAndNeverTranscribes() async throws {
        let appState = makeTestAppState()
        let recorder = TempFileAudioRecorder()
        let engine = CallCountingTranscriptionEngine(result: .init(text: "should not appear"))
        let clipboard = StubClipboardStore()
        try clipboard.setText("previous")
        let inserter = RecordingFocusedTextInserter()
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: engine,
            focusedTextInserter: inserter,
            fallbackTextInserter: StubFallbackInserter(),
            clipboardStore: clipboard
        )

        await coordinator.toggleDictation()
        #expect(appState.dictationState == .recording)
        await coordinator.cancelDictation()

        #expect(appState.dictationState == .idle)
        #expect(appState.voiceOverlayStatus == .cancelled)
        #expect(engine.transcribeCallCount == 0)
        #expect(inserter.insertedText == nil)
        #expect(clipboard.text == "previous")
        let clipURL = try #require(recorder.lastClipURL)
        #expect(FileManager.default.fileExists(atPath: clipURL.path) == false)

        // The next press starts a fresh session.
        await coordinator.toggleDictation()
        #expect(appState.dictationState == .recording)
    }

    /// Stopping waits for the last word before it ends the recording; cancelling has no use for it.
    @Test(arguments: [true, false])
    func onlyAStopCapturesTheRestOfTheSpeech(stops: Bool) async {
        let recorder = StepRecordingAudioRecorder()
        let coordinator = DictationCoordinator(
            appState: makeTestAppState(),
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: CallCountingTranscriptionEngine(result: .init(text: "ok")),
            focusedTextInserter: RecordingFocusedTextInserter(),
            fallbackTextInserter: StubFallbackInserter(),
            clipboardStore: StubClipboardStore()
        )

        await coordinator.toggleDictation()
        if stops { await coordinator.toggleDictation() } else { await coordinator.cancelDictation() }

        #expect(recorder.steps == (stops ? ["start", "rest", "stop"] : ["start", "stop"]))
        #expect(recorder.minimumDuration == (stops ? DictationCoordinator.minimumClipDuration : nil))
    }

    @Test
    func cancelWhileTheRestOfTheSpeechIsCapturedInsertsNothing() async throws {
        let appState = makeTestAppState()
        let recorder = StepRecordingAudioRecorder()
        let clipboard = StubClipboardStore()
        try clipboard.setText("previous")
        let inserter = RecordingFocusedTextInserter()
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: CallCountingTranscriptionEngine(result: .init(text: "should not appear")),
            focusedTextInserter: inserter,
            fallbackTextInserter: StubFallbackInserter(),
            clipboardStore: clipboard
        )
        recorder.whileCapturingTheRest = { await coordinator.cancelDictation() }

        await coordinator.toggleDictation()
        await coordinator.toggleDictation()

        #expect(recorder.steps == ["start", "rest", "stop"])
        #expect(appState.dictationState == .idle)
        #expect(appState.voiceOverlayStatus == .cancelled)
        #expect(inserter.insertedText == nil)
        #expect(clipboard.text == "previous")
    }

    @Test(arguments: [true, false])
    func cancelWhileTranscribingDiscardsTheResult(engineHonorsCancellation: Bool) async throws {
        let appState = makeTestAppState()
        let engine = SlowTranscriptionEngine(
            result: .init(text: "should not appear"),
            duration: engineHonorsCancellation ? .seconds(30) : .milliseconds(300),
            honorsCancellation: engineHonorsCancellation
        )
        let clipboard = StubClipboardStore()
        try clipboard.setText("previous")
        let inserter = RecordingFocusedTextInserter()
        let fallback = StubFallbackInserter()
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: TempFileAudioRecorder(),
            transcriptionEngine: engine,
            focusedTextInserter: inserter,
            fallbackTextInserter: fallback,
            clipboardStore: clipboard
        )

        await coordinator.toggleDictation()
        let stop = Task { await coordinator.toggleDictation() }
        await engine.waitUntilTranscribing()
        #expect(appState.dictationState == .transcribing)

        let clock = ContinuousClock()
        let started = clock.now
        await coordinator.cancelDictation()
        await stop.value

        #expect(clock.now - started < .seconds(5))
        #expect(appState.dictationState == .idle)
        #expect(appState.voiceOverlayStatus == .cancelled)
        #expect(appState.lastError == nil)
        #expect(inserter.insertedText == nil)
        #expect(fallback.pastedText == nil)
        #expect(clipboard.text == "previous")
    }

    @Test
    func cancelOutsideASessionDoesNothing() async {
        let appState = makeTestAppState()
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: StubAudioRecorder(),
            transcriptionEngine: StubTranscriptionEngine(result: .init(text: "Hello")),
            focusedTextInserter: StubFocusedTextInserter(),
            fallbackTextInserter: StubFallbackInserter()
        )

        await coordinator.cancelDictation()

        #expect(appState.dictationState == .idle)
        #expect(appState.voiceOverlayStatus == .hidden)
    }

    @Test
    func toggleFromIdleStartsRecording() async {
        let appState = makeTestAppState()
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: StubAudioRecorder(),
            transcriptionEngine: StubTranscriptionEngine(result: .init(text: "Hello 你好")),
            focusedTextInserter: StubFocusedTextInserter(),
            fallbackTextInserter: StubFallbackInserter()
        )

        await coordinator.toggleDictation()

        #expect(appState.dictationState == .recording)
    }

    @Test
    func emptyTranscriptLeavesTheClipboardUntouched() async throws {
        // Saying only "嗯" cleans down to an empty string. Writing that to the pasteboard would
        // wipe whatever the user had copied, with no way to get it back.
        let appState = makeTestAppState()
        let recorder = StubAudioRecorder()
        let clipboard = StubClipboardStore()
        try clipboard.setText("something the user copied earlier")
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: StubTranscriptionEngine(result: .init(text: "   ")),
            focusedTextInserter: StubFocusedTextInserter(),
            fallbackTextInserter: StubFallbackInserter(),
            clipboardStore: clipboard
        )
        appState.update(for: .recording)
        try await recorder.startRecording()

        await coordinator.toggleDictation()

        #expect(clipboard.text == "something the user copied earlier")
        #expect(appState.dictationState == .idle)
        #expect(appState.statusText == "Nothing to insert")
        #expect(appState.voiceOverlayStatus == .noSpeech)
        #expect(appState.lastError == nil)
    }

    @Test
    func clipShorterThanTheMinimumSkipsTranscriptionEntirely() async throws {
        let appState = makeTestAppState()
        let recorder = FixedDurationAudioRecorder(duration: 0.1)
        let engine = CallCountingTranscriptionEngine(result: .init(text: "谢谢大家"))
        let clipboard = StubClipboardStore()
        try clipboard.setText("previous clipboard")
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: engine,
            focusedTextInserter: StubFocusedTextInserter(),
            fallbackTextInserter: StubFallbackInserter(),
            clipboardStore: clipboard
        )
        appState.update(for: .recording)
        try await recorder.startRecording()

        await coordinator.toggleDictation()

        #expect(engine.transcribeCallCount == 0)
        #expect(clipboard.text == "previous clipboard")
        #expect(appState.dictationState == .idle)
        #expect(appState.statusText == "Too short")
    }

    @Test
    func clipWithUnknownDurationIsStillTranscribed() async throws {
        // A recorder that cannot report its duration must not be mistaken for a zero-length clip.
        let appState = makeTestAppState()
        let recorder = FixedDurationAudioRecorder(duration: nil)
        let engine = CallCountingTranscriptionEngine(result: .init(text: "Hello 你好"))
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: engine,
            focusedTextInserter: StubFocusedTextInserter(),
            fallbackTextInserter: StubFallbackInserter(),
            clipboardStore: StubClipboardStore()
        )
        appState.update(for: .recording)
        try await recorder.startRecording()

        await coordinator.toggleDictation()

        #expect(engine.transcribeCallCount == 1)
    }

    @Test
    func clipLongerThanTheMinimumIsTranscribedNormally() async throws {
        let appState = makeTestAppState()
        let recorder = FixedDurationAudioRecorder(duration: 2.5)
        let engine = CallCountingTranscriptionEngine(result: .init(text: "Hello 你好"))
        let clipboard = StubClipboardStore()
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: engine,
            focusedTextInserter: StubFocusedTextInserter(),
            fallbackTextInserter: StubFallbackInserter(),
            clipboardStore: clipboard
        )
        appState.update(for: .recording)
        try await recorder.startRecording()

        await coordinator.toggleDictation()

        #expect(engine.transcribeCallCount == 1)
        #expect(clipboard.text == "Hello 你好")
    }

    @Test
    func recordedClipIsDeletedAfterSuccessfulTranscription() async throws {
        let appState = makeTestAppState()
        let recorder = TempFileAudioRecorder()
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: StubTranscriptionEngine(result: .init(text: "Hello 你好")),
            focusedTextInserter: StubFocusedTextInserter(),
            fallbackTextInserter: StubFallbackInserter(),
            clipboardStore: StubClipboardStore()
        )
        appState.update(for: .recording)
        try await recorder.startRecording()

        await coordinator.toggleDictation()

        let clipURL = try #require(recorder.lastClipURL)
        #expect(FileManager.default.fileExists(atPath: clipURL.path) == false)
    }

    @Test
    func recordedClipIsDeletedWhenTranscriptionFails() async throws {
        let appState = makeTestAppState()
        let recorder = TempFileAudioRecorder()
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: FailingTranscriptionEngine(),
            focusedTextInserter: StubFocusedTextInserter(),
            fallbackTextInserter: StubFallbackInserter(),
            clipboardStore: StubClipboardStore()
        )
        appState.update(for: .recording)
        try await recorder.startRecording()

        await coordinator.toggleDictation()

        let clipURL = try #require(recorder.lastClipURL)
        #expect(FileManager.default.fileExists(atPath: clipURL.path) == false)
        #expect(appState.lastError != nil)
    }

    @Test
    func prepareForFirstDictationPrewarmsTheTranscriptionEngine() async {
        let appState = makeTestAppState()
        let engine = PrewarmCountingTranscriptionEngine()
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: StubAudioRecorder(),
            transcriptionEngine: engine,
            focusedTextInserter: StubFocusedTextInserter(),
            fallbackTextInserter: StubFallbackInserter()
        )

        await coordinator.prepareForFirstDictation()

        #expect(engine.prewarmed == [appState.selectedRecognitionLanguage])
        #expect(appState.dictationState == .idle)
        #expect(appState.localModelReadiness == .ready)
    }

    /// Auto always uses R2T2, so someone who prefers macOS Speech used to meet a cold model there.
    @Test
    func switchingToAnotherEngineLoadsItBeforeTheNextDictation() async throws {
        guard TranscriptionEngineChoice.isAppleSpeechAvailable else { return }
        let (appState, engine, coordinator) = makePreparation(engine: .appleSpeech, language: .chinese)
        coordinator.prepareIfSettingsChanged()
        await coordinator.prepareForFirstDictation()

        appState.setRecognitionLanguage(.mixed)
        try await waitUntil { engine.prewarmed.count == 2 }

        #expect(engine.prewarmed == [.chinese, .mixed], "launch loads once, the switch once more")
    }

    /// The language shortcut steps through Auto on the way to the next language.
    @Test
    func passingThroughASettingLoadsNothingForIt() async throws {
        guard TranscriptionEngineChoice.isAppleSpeechAvailable else { return }
        let (appState, engine, coordinator) = makePreparation(engine: .appleSpeech, language: .english)
        await coordinator.prepareForFirstDictation()

        appState.setRecognitionLanguage(.mixed)
        appState.setRecognitionLanguage(.chinese)
        try await waitUntil { engine.prewarmed.count == 2 }
        appState.setRecognitionLanguage(.mixed)
        appState.setRecognitionLanguage(.chinese)
        try await Task.sleep(for: .milliseconds(120))

        #expect(engine.prewarmed == [.english, .chinese])
    }

    @Test
    func aLanguageTheLoadedModelCoversLoadsNothing() async throws {
        let (appState, engine, coordinator) = makePreparation(engine: .r2t2, language: .chinese)
        await coordinator.prepareForFirstDictation()

        appState.setRecognitionLanguage(.mixed)
        appState.setChineseScriptPreference(.traditional)
        try await Task.sleep(for: .milliseconds(120))

        #expect(engine.prewarmed == [.chinese])
    }

    @Test
    func anEngineChosenWhileRecordingLoadsAfterTheDictation() async throws {
        guard TranscriptionEngineChoice.isAppleSpeechAvailable else { return }
        let (appState, engine, coordinator) = makePreparation(engine: .r2t2, language: .chinese)
        await coordinator.prepareForFirstDictation()

        appState.update(for: .recording)
        appState.setTranscriptionEngine(.appleSpeech)
        try await Task.sleep(for: .milliseconds(120))
        #expect(engine.prewarmed.count == 1)

        appState.update(for: .idle)
        try await waitUntil { engine.prewarmed.count == 2 }
    }

    /// Wired as the app delegate does, with a short settling time.
    private func makePreparation(
        engine choice: TranscriptionEngineChoice, language: DictationRecognitionLanguage
    ) -> (AppState, PrewarmCountingTranscriptionEngine, DictationCoordinator) {
        let appState = makeTestAppState()
        appState.setTranscriptionEngine(choice)
        appState.setRecognitionLanguage(language)
        let engine = PrewarmCountingTranscriptionEngine()
        let coordinator = DictationCoordinator(
            appState: appState, transcriptionEngine: engine, settingsSettleTime: .milliseconds(30)
        )
        appState.onChange = { [weak coordinator] in coordinator?.prepareIfSettingsChanged() }
        return (appState, engine, coordinator)
    }

    private func waitUntil(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while condition() == false, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        #expect(condition())
    }

    @Test
    func failedModelPreparationRemainsVisibleInAppState() async {
        let appState = makeTestAppState()
        let engine = FailingPrewarmTranscriptionEngine(reason: "Model package is missing")
        let coordinator = DictationCoordinator(
            appState: appState,
            transcriptionEngine: engine
        )

        await coordinator.prepareForFirstDictation()

        #expect(appState.localModelReadiness == .failed("Model package is missing"))
        #expect(appState.lastDebugMessage == "Transcription model preparation failed")
    }

    @Test
    func toggleFromRecordingReturnsToIdle() async {
        let appState = makeTestAppState()
        let recorder = StubAudioRecorder()
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: StubTranscriptionEngine(result: .init(text: "Hello 你好")),
            focusedTextInserter: StubFocusedTextInserter(),
            fallbackTextInserter: StubFallbackInserter()
        )
        appState.update(for: .recording)
        try? await recorder.startRecording()

        await coordinator.toggleDictation()

        #expect(appState.dictationState == .idle)
    }

    @Test
    func missingAccessibilityPermissionDoesNotBlockRecordingStart() async {
        let appState = makeTestAppState()
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: false),
            audioRecorder: StubAudioRecorder(),
            transcriptionEngine: StubTranscriptionEngine(result: .init(text: "Hello 你好")),
            focusedTextInserter: StubFocusedTextInserter(),
            fallbackTextInserter: StubFallbackInserter()
        )

        await coordinator.toggleDictation()

        #expect(appState.dictationState == .recording)
    }

    @Test
    func missingAccessibilityPermissionPromptsAndStopsInsertion() async {
        let appState = makeTestAppState()
        let recorder = StubAudioRecorder()
        let accessibilityManager = StubAccessibilityPermissionManager(trusted: false)
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: accessibilityManager,
            audioRecorder: recorder,
            transcriptionEngine: StubTranscriptionEngine(result: .init(text: "Hello 你好")),
            focusedTextInserter: StubFocusedTextInserter(),
            fallbackTextInserter: StubFallbackInserter()
        )
        appState.update(for: .recording)
        try? await recorder.startRecording()

        await coordinator.toggleDictation()

        #expect(appState.dictationState == .error(.accessibilityPermissionRequired))
        #expect(appState.voiceOverlayStatus == .insertionFailed)
        #expect(accessibilityManager.prompted == true)
    }

    @Test
    func insertionFailureUsesFallback() async {
        let appState = makeTestAppState()
        let recorder = StubAudioRecorder()
        let fallback = StubFallbackInserter()
        let clipboardStore = StubClipboardStore()
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: StubTranscriptionEngine(result: .init(text: "Hello 你好")),
            focusedTextInserter: FailingFocusedTextInserter(),
            fallbackTextInserter: fallback,
            clipboardStore: clipboardStore
        )
        appState.update(for: .recording)
        try? await recorder.startRecording()
        var overlay: [VoiceOverlayStatus] = []
        let subscription = appState.$voiceOverlayStatus.removeDuplicates().sink { overlay.append($0) }
        defer { subscription.cancel() }

        await coordinator.toggleDictation()

        #expect(appState.dictationState == .idle)
        #expect(fallback.pastedText == "Hello 你好")
        #expect(clipboardStore.text == "Hello 你好")
        // The overlay goes straight from waiting to the outcome, without being hidden in between.
        #expect(overlay == [.recording, .transcribing, .inserted])
    }

    @Test
    func selectedRecognitionLanguageIsPassedToTranscriptionEngine() async {
        let appState = makeTestAppState()
        appState.setRecognitionLanguage(.chinese)
        let recorder = StubAudioRecorder()
        let transcriptionEngine = RecordingStubTranscriptionEngine(result: .init(text: "你好"))
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: transcriptionEngine,
            focusedTextInserter: StubFocusedTextInserter(),
            fallbackTextInserter: StubFallbackInserter()
        )
        appState.update(for: .recording)
        try? await recorder.startRecording()

        await coordinator.toggleDictation()

        #expect(transcriptionEngine.receivedLanguage == .chinese)
    }

    @Test
    func selectedChineseScriptPreferenceIsPassedToTranscriptionEngine() async {
        let appState = makeTestAppState()
        appState.setChineseScriptPreference(.traditional)
        let recorder = StubAudioRecorder()
        let transcriptionEngine = RecordingStubTranscriptionEngine(result: .init(text: "你好"))
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: transcriptionEngine,
            focusedTextInserter: StubFocusedTextInserter(),
            fallbackTextInserter: StubFallbackInserter()
        )
        appState.update(for: .recording)
        try? await recorder.startRecording()

        await coordinator.toggleDictation()

        #expect(transcriptionEngine.receivedChineseScriptPreference == .traditional)
    }

    @Test
    func successfulInsertionStillUpdatesClipboard() async {
        let appState = makeTestAppState()
        let recorder = StubAudioRecorder()
        let clipboardStore = StubClipboardStore()
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: StubTranscriptionEngine(result: .init(text: "Hello 你好")),
            focusedTextInserter: StubFocusedTextInserter(),
            fallbackTextInserter: StubFallbackInserter(),
            clipboardStore: clipboardStore
        )
        appState.update(for: .recording)
        try? await recorder.startRecording()

        await coordinator.toggleDictation()

        #expect(appState.dictationState == .idle)
        #expect(clipboardStore.text == "Hello 你好")
    }

    @Test
    func insertionUsesCapturedInputTargetWhenAvailable() async {
        let appState = makeTestAppState()
        let recorder = StubAudioRecorder()
        let focusedTextInserter = RecordingFocusedTextInserter(capturedTarget: FocusedInputTarget(element: nil, debugDescription: "chat-input"))
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: StubTranscriptionEngine(result: .init(text: "Hello 你好")),
            focusedTextInserter: focusedTextInserter,
            fallbackTextInserter: StubFallbackInserter()
        )

        await coordinator.toggleDictation()
        try? await recorder.startRecording()
        appState.update(for: .recording)

        await coordinator.toggleDictation()

        #expect(focusedTextInserter.insertedIntoCapturedTargetText == "Hello 你好")
        #expect(focusedTextInserter.insertedText == nil)
    }

    @Test
    func insertionFallsBackToCurrentFocusWhenCapturedTargetInsertFails() async {
        let appState = makeTestAppState()
        let recorder = StubAudioRecorder()
        let focusedTextInserter = RecordingFocusedTextInserter(
            capturedTarget: FocusedInputTarget(element: nil, debugDescription: "chat-input"),
            failCapturedInsert: true
        )
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: StubTranscriptionEngine(result: .init(text: "Hello 你好")),
            focusedTextInserter: focusedTextInserter,
            fallbackTextInserter: StubFallbackInserter()
        )

        await coordinator.toggleDictation()
        try? await recorder.startRecording()
        appState.update(for: .recording)

        await coordinator.toggleDictation()

        #expect(focusedTextInserter.insertedIntoCapturedTargetText == nil)
        #expect(focusedTextInserter.insertedText == nil)
        #expect(appState.statusText == "Copied, not inserted")
    }

    @Test(arguments: [DictationSuccessStatusMode.both, .transcriptInserted])
    func unchangedCapturedTerminalUsesPaste(mode: DictationSuccessStatusMode) async {
        let appState = makeTestAppState()
        appState.setSuccessStatusMode(mode)
        let recorder = StubAudioRecorder()
        let fallback = StubFallbackInserter()
        let inserter = RecordingFocusedTextInserter(
            capturedTarget: FocusedInputTarget(element: nil, debugDescription: "terminal"),
            failCapturedInsert: true,
            pasteAllowed: true
        )
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: StubTranscriptionEngine(result: .init(text: "Hello 你好")),
            focusedTextInserter: inserter,
            fallbackTextInserter: fallback,
            clipboardStore: StubClipboardStore()
        )
        await coordinator.toggleDictation()
        await coordinator.toggleDictation()
        #expect(fallback.pastedText == "Hello 你好")
        #expect(fallback.preserveClipboard == (mode == .transcriptInserted))
        #expect(inserter.insertedText == nil)
    }

    @Test
    func insertOnlyModeCopiesTranscriptWhenCapturedTargetChanges() async {
        let appState = makeTestAppState()
        appState.setSuccessStatusMode(.transcriptInserted)
        let recorder = StubAudioRecorder()
        let clipboardStore = StubClipboardStore()
        let focusedTextInserter = RecordingFocusedTextInserter(
            capturedTarget: FocusedInputTarget(element: nil, debugDescription: "chat-input"),
            failCapturedInsert: true
        )
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: StubTranscriptionEngine(result: .init(text: "Hello 你好")),
            focusedTextInserter: focusedTextInserter,
            fallbackTextInserter: StubFallbackInserter(),
            clipboardStore: clipboardStore
        )

        await coordinator.toggleDictation()
        try? await recorder.startRecording()
        appState.update(for: .recording)

        await coordinator.toggleDictation()

        #expect(clipboardStore.text == "Hello 你好")
        #expect(appState.statusText == "Copied, not inserted")
        #expect(appState.lastDebugMessage == "Original input changed during dictation; transcript copied to clipboard")
        #expect(appState.voiceOverlayStatus == .copied)
    }

    @Test
    func successfulDictationUsesSelectedSuccessStatusMode() async {
        let appState = makeTestAppState()
        appState.setSuccessStatusMode(.transcriptCopied)
        let recorder = StubAudioRecorder()
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: StubTranscriptionEngine(result: .init(text: "Hello 你好")),
            focusedTextInserter: StubFocusedTextInserter(),
            fallbackTextInserter: StubFallbackInserter()
        )
        appState.update(for: .recording)
        try? await recorder.startRecording()

        await coordinator.toggleDictation()

        #expect(appState.statusText == "Copied")
        #expect(appState.voiceOverlayStatus == .copied)
    }

    @Test
    func transcriptCopiedModeDoesNotInsertText() async {
        let appState = makeTestAppState()
        appState.setSuccessStatusMode(.transcriptCopied)
        let recorder = StubAudioRecorder()
        let focusedTextInserter = RecordingFocusedTextInserter()
        let clipboardStore = StubClipboardStore()
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: StubTranscriptionEngine(result: .init(text: "Hello 你好")),
            focusedTextInserter: focusedTextInserter,
            fallbackTextInserter: StubFallbackInserter(),
            clipboardStore: clipboardStore
        )
        appState.update(for: .recording)
        try? await recorder.startRecording()

        await coordinator.toggleDictation()

        #expect(clipboardStore.text == "Hello 你好")
        #expect(focusedTextInserter.insertedText == nil)
    }

    @Test
    func transcriptInsertedModeDoesNotSyncClipboardOrPasteFallback() async {
        let appState = makeTestAppState()
        appState.setSuccessStatusMode(.transcriptInserted)
        let recorder = StubAudioRecorder()
        let focusedTextInserter = RecordingFocusedTextInserter()
        let fallback = StubFallbackInserter()
        let clipboardStore = StubClipboardStore()
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: StubTranscriptionEngine(result: .init(text: "Hello 你好")),
            focusedTextInserter: focusedTextInserter,
            fallbackTextInserter: fallback,
            clipboardStore: clipboardStore
        )
        appState.update(for: .recording)
        try? await recorder.startRecording()

        await coordinator.toggleDictation()

        #expect(focusedTextInserter.insertedText == "Hello 你好")
        #expect(clipboardStore.text == nil)
        #expect(fallback.pastedText == nil)
    }

    @Test
    func transcriptInsertedModeFallsBackToPasteWhenDirectInsertIsUnsupported() async {
        let appState = makeTestAppState()
        appState.setSuccessStatusMode(.transcriptInserted)
        let recorder = StubAudioRecorder()
        let fallback = StubFallbackInserter()
        let clipboardStore = StubClipboardStore()
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: StubTranscriptionEngine(result: .init(text: "Hello 你好")),
            focusedTextInserter: FailingFocusedTextInserter(),
            fallbackTextInserter: fallback,
            clipboardStore: clipboardStore
        )
        appState.update(for: .recording)
        try? await recorder.startRecording()

        await coordinator.toggleDictation()

        #expect(appState.dictationState == .idle)
        #expect(fallback.pastedText == "Hello 你好")
        #expect(fallback.preserveClipboard == true)
        #expect(clipboardStore.text == nil)
        #expect(appState.statusText == "Inserted")
    }

    @Test
    func uncertainDirectInsertCopiesWithoutPastingAgain() async {
        let appState = makeTestAppState()
        appState.setSuccessStatusMode(.transcriptInserted)
        let recorder = StubAudioRecorder()
        let fallback = StubFallbackInserter()
        let clipboardStore = StubClipboardStore()
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: StubTranscriptionEngine(result: .init(text: "Hello 你好")),
            focusedTextInserter: UncertainFocusedTextInserter(),
            fallbackTextInserter: fallback,
            clipboardStore: clipboardStore
        )
        appState.update(for: .recording)
        try? await recorder.startRecording()

        await coordinator.toggleDictation()

        #expect(clipboardStore.text == "Hello 你好")
        #expect(fallback.pastedText == nil)
        #expect(appState.statusText == "Copied, check text")
        #expect(appState.voiceOverlayStatus == .copied)
    }

    @Test
    func bothModeFallbackStillLeavesTranscriptInClipboard() async {
        let appState = makeTestAppState()
        appState.setSuccessStatusMode(.both)
        let recorder = StubAudioRecorder()
        let fallback = StubFallbackInserter()
        let clipboardStore = StubClipboardStore()
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: StubTranscriptionEngine(result: .init(text: "Hello 你好")),
            focusedTextInserter: FailingFocusedTextInserter(),
            fallbackTextInserter: fallback,
            clipboardStore: clipboardStore
        )
        appState.update(for: .recording)
        try? await recorder.startRecording()

        await coordinator.toggleDictation()

        #expect(fallback.pastedText == "Hello 你好")
        #expect(fallback.preserveClipboard == false)
        #expect(clipboardStore.text == "Hello 你好")
    }

    @Test(arguments: [DictationSuccessStatusMode.transcriptCopied, .transcriptInserted])
    func failedDeliveryReportsTheCorrectShortFeedback(mode: DictationSuccessStatusMode) async throws {
        let state = makeTestAppState()
        state.setSuccessStatusMode(mode)
        let coordinator = DictationCoordinator(
            appState: state,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: StubAudioRecorder(),
            transcriptionEngine: StubTranscriptionEngine(result: .init(text: "test")),
            focusedTextInserter: FailingFocusedTextInserter(),
            fallbackTextInserter: FailedDeliveryStore(),
            clipboardStore: FailedDeliveryStore()
        )
        await coordinator.toggleDictation()
        await coordinator.toggleDictation()
        #expect(state.voiceOverlayStatus == (mode == .transcriptCopied ? .copyFailed : .insertionFailed))
        #expect(state.lastError != nil)
    }

    @Test
    func meterPipelineTracksVisibilityAndStopsAfterRecording() async throws {
        let state = makeTestAppState()
        state.setSuccessStatusMode(.transcriptCopied)
        state.showsVoiceOverlay = true
        let recorder = MeteredAudioRecorder()
        let coordinator = DictationCoordinator(
            appState: state,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            audioRecorder: recorder,
            transcriptionEngine: StubTranscriptionEngine(result: .init(text: "test")),
            focusedTextInserter: StubFocusedTextInserter(),
            clipboardStore: StubClipboardStore()
        )
        await coordinator.toggleDictation()
        for _ in 0..<100 {
            if state.voiceAudioLevels.last == 0.8 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(state.voiceAudioLevels.last == 0.8)
        state.showsVoiceOverlay = false
        for _ in 0..<100 {
            if await recorder.lastMeteringEnabled == false { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await recorder.lastMeteringEnabled == false)
        await coordinator.toggleDictation()
        let reads = await recorder.readCount
        try await Task.sleep(for: .milliseconds(250))
        #expect(await recorder.readCount == reads)
        #expect(state.voiceAudioLevels.allSatisfy { $0 == 0 })
        #expect(state.voiceOverlayStatus == .copied)
    }

    @Test
    func selectedMixedRecognitionLanguageIsPassedToTranscriptionEngine() async {
        let appState = makeTestAppState()
        appState.setRecognitionLanguage(.mixed)
        let recorder = StubAudioRecorder()
        let transcriptionEngine = RecordingStubTranscriptionEngine(result: .init(text: "I like 西瓜"))
        let coordinator = DictationCoordinator(
            appState: appState,
            microphonePermissionManager: StubMicrophonePermissionManager(state: .authorized),
            accessibilityPermissionManager: StubAccessibilityPermissionManager(trusted: true),
            audioRecorder: recorder,
            transcriptionEngine: transcriptionEngine,
            focusedTextInserter: StubFocusedTextInserter(),
            fallbackTextInserter: StubFallbackInserter()
        )
        appState.update(for: .recording)
        try? await recorder.startRecording()

        await coordinator.toggleDictation()

        #expect(transcriptionEngine.receivedLanguage == .mixed)
    }
}

@MainActor
private final class FixedDurationAudioRecorder: AudioRecording, @unchecked Sendable {
    private let duration: TimeInterval?
    private var started = false

    init(duration: TimeInterval?) {
        self.duration = duration
    }

    func startRecording() async throws {
        started = true
    }

    func stopRecording() async throws -> RecordedAudioClip {
        guard started else {
            throw AudioSessionError.missingOutputFile
        }
        started = false
        return RecordedAudioClip(fileURL: URL(fileURLWithPath: "/tmp/fake.wav"), duration: duration)
    }
}

/// Records the order the coordinator asks for things in.
@MainActor
private final class StepRecordingAudioRecorder: AudioRecording, @unchecked Sendable {
    private(set) var steps: [String] = []
    private(set) var minimumDuration: TimeInterval?
    var whileCapturingTheRest: () async -> Void = {}

    func startRecording() async throws { steps.append("start") }

    func captureRestOfSpeech(minimumDuration: TimeInterval) async {
        steps.append("rest")
        self.minimumDuration = minimumDuration
        await whileCapturingTheRest()
    }

    func stopRecording() async throws -> RecordedAudioClip {
        steps.append("stop")
        return RecordedAudioClip(fileURL: URL(fileURLWithPath: "/tmp/fake.wav"), duration: 1)
    }
}

@MainActor
private final class CallCountingTranscriptionEngine: TranscriptionEngine {
    let result: TranscriptResult
    private(set) var transcribeCallCount = 0

    init(result: TranscriptResult) {
        self.result = result
    }

    func transcribe(
        _ clip: RecordedAudioClip,
        language: DictationRecognitionLanguage,
        chineseScriptPreference: ChineseScriptPreference
    ) async throws -> TranscriptResult {
        transcribeCallCount += 1
        return result
    }
}

/// Writes a real file so tests can assert the clip is actually removed from disk.
private final class TempFileAudioRecorder: AudioRecording, @unchecked Sendable {
    private(set) var lastClipURL: URL?
    private var started = false

    func startRecording() async throws {
        started = true
    }

    func stopRecording() async throws -> RecordedAudioClip {
        guard started else {
            throw AudioSessionError.missingOutputFile
        }
        started = false

        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("notype-test-\(UUID().uuidString)")
            .appendingPathExtension("wav")
        try Data("fake audio".utf8).write(to: url)
        lastClipURL = url
        return RecordedAudioClip(fileURL: url)
    }
}

/// Stands in for a decode that is still running when the user presses Escape.
@MainActor
private final class SlowTranscriptionEngine: TranscriptionEngine {
    let result: TranscriptResult
    private let duration: Duration
    private let honorsCancellation: Bool
    private var started = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(result: TranscriptResult, duration: Duration, honorsCancellation: Bool) {
        self.result = result
        self.duration = duration
        self.honorsCancellation = honorsCancellation
    }

    func waitUntilTranscribing() async {
        if started { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func transcribe(
        _ clip: RecordedAudioClip,
        language: DictationRecognitionLanguage,
        chineseScriptPreference: ChineseScriptPreference
    ) async throws -> TranscriptResult {
        started = true
        waiters.forEach { $0.resume() }
        waiters.removeAll()
        if honorsCancellation {
            try await Task.sleep(for: duration)
        } else {
            // Finishes its work regardless, like a decode that never checks for cancellation.
            let end = ContinuousClock.now + duration
            while ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(20)) }
        }
        return result
    }
}

private struct FailingTranscriptionEngine: TranscriptionEngine {
    func transcribe(
        _ clip: RecordedAudioClip,
        language: DictationRecognitionLanguage,
        chineseScriptPreference: ChineseScriptPreference
    ) async throws -> TranscriptResult {
        throw TranscriptionError.failed("stub failure")
    }
}

@MainActor
private final class PrewarmCountingTranscriptionEngine: TranscriptionEngine {
    private(set) var prewarmed: [DictationRecognitionLanguage] = []

    func transcribe(
        _ clip: RecordedAudioClip,
        language: DictationRecognitionLanguage,
        chineseScriptPreference: ChineseScriptPreference
    ) async throws -> TranscriptResult {
        .init(text: "")
    }

    func prewarm(language: DictationRecognitionLanguage, chineseScriptPreference: ChineseScriptPreference) async {
        prewarmed.append(language)
    }
}

@MainActor
private final class FailingPrewarmTranscriptionEngine: TranscriptionEngine, LocalModelReadinessReporting {
    let reason: String
    var onModelReadinessChange: ((LocalModelReadiness) -> Void)?

    init(reason: String) {
        self.reason = reason
    }

    func transcribe(
        _ clip: RecordedAudioClip,
        language: DictationRecognitionLanguage,
        chineseScriptPreference: ChineseScriptPreference
    ) async throws -> TranscriptResult {
        throw TranscriptionError.modelUnavailable(reason)
    }

    func prewarm(language: DictationRecognitionLanguage, chineseScriptPreference: ChineseScriptPreference) async {
        onModelReadinessChange?(.failed(reason))
    }
}

private final class StubAudioRecorder: AudioRecording, @unchecked Sendable {
    private var started = false

    func startRecording() async throws {
        started = true
    }

    func stopRecording() async throws -> RecordedAudioClip {
        let url = URL(fileURLWithPath: "/tmp/fake.wav")
        guard started else {
            throw AudioSessionError.missingOutputFile
        }
        started = false
        return RecordedAudioClip(fileURL: url)
    }
}

private struct StubMicrophonePermissionManager: MicrophonePermissionManaging {
    let state: PermissionState

    func currentState() -> PermissionState { state }
    func requestIfNeeded() async -> PermissionState { state }
}

@MainActor
private final class StubAccessibilityPermissionManager: AccessibilityPermissionManaging {
    let trusted: Bool
    private(set) var prompted = false

    init(trusted: Bool) {
        self.trusted = trusted
    }

    func isTrusted() -> Bool { trusted }
    func promptIfNeeded() {
        prompted = true
    }
}

private struct StubTranscriptionEngine: TranscriptionEngine {
    let result: TranscriptResult

    func transcribe(
        _ clip: RecordedAudioClip,
        language: DictationRecognitionLanguage,
        chineseScriptPreference _: ChineseScriptPreference
    ) async throws -> TranscriptResult {
        result
    }
}

@MainActor
private final class RecordingStubTranscriptionEngine: TranscriptionEngine {
    let result: TranscriptResult
    private(set) var receivedLanguage: DictationRecognitionLanguage?
    private(set) var receivedChineseScriptPreference: ChineseScriptPreference?

    init(result: TranscriptResult) {
        self.result = result
    }

    func transcribe(
        _ clip: RecordedAudioClip,
        language: DictationRecognitionLanguage,
        chineseScriptPreference: ChineseScriptPreference
    ) async throws -> TranscriptResult {
        receivedLanguage = language
        receivedChineseScriptPreference = chineseScriptPreference
        return result
    }
}

private struct StubFocusedTextInserter: FocusedTextInserter {
    func captureTarget() -> FocusedInputTarget? { nil }
    func insert(_ text: String) throws {}
    func insert(_ text: String, into target: FocusedInputTarget) throws {}
}

@MainActor
private final class RecordingFocusedTextInserter: FocusedTextInserter {
    private(set) var insertedText: String?
    private(set) var insertedIntoCapturedTargetText: String?
    private let capturedTarget: FocusedInputTarget?
    private let failCapturedInsert: Bool
    private let pasteAllowed: Bool

    init(
        capturedTarget: FocusedInputTarget? = nil,
        failCapturedInsert: Bool = false,
        pasteAllowed: Bool = false
    ) {
        self.capturedTarget = capturedTarget
        self.failCapturedInsert = failCapturedInsert
        self.pasteAllowed = pasteAllowed
    }

    func captureTarget() -> FocusedInputTarget? {
        capturedTarget
    }

    func canPaste(into target: FocusedInputTarget) -> Bool { pasteAllowed }

    func insert(_ text: String) throws {
        insertedText = text
    }

    func insert(_ text: String, into target: FocusedInputTarget) throws {
        if failCapturedInsert {
            throw InsertionError.unsupportedFocusedElement
        }

        insertedIntoCapturedTargetText = text
    }
}

@MainActor
private final class StubFallbackInserter: FallbackTextInserter {
    private(set) var pastedText: String?
    private(set) var preserveClipboard: Bool?

    func paste(_ text: String, preserveClipboard: Bool) throws {
        pastedText = text
        self.preserveClipboard = preserveClipboard
    }
}

@MainActor
private final class StubClipboardStore: ClipboardStoring {
    private(set) var text: String?
    private(set) var restoredSnapshot: ClipboardSnapshot?

    func snapshot() -> ClipboardSnapshot? {
        text.map { ClipboardSnapshot(items: [ClipboardSnapshotItem(representations: [.string: Data($0.utf8)])]) }
    }

    func setText(_ text: String) throws {
        self.text = text
    }

    func restore(_ snapshot: ClipboardSnapshot?) throws {
        restoredSnapshot = snapshot
        guard let snapshot,
              let item = snapshot.items.first,
              let data = item.representations[.string],
              let restoredText = String(data: data, encoding: .utf8) else {
            text = nil
            return
        }

        text = restoredText
    }
}

private struct FailingFocusedTextInserter: FocusedTextInserter {
    func captureTarget() -> FocusedInputTarget? { nil }
    func insert(_ text: String) throws {
        throw InsertionError.unsupportedFocusedElement
    }

    func insert(_ text: String, into target: FocusedInputTarget) throws {
        throw InsertionError.unsupportedFocusedElement
    }
}

private struct UncertainFocusedTextInserter: FocusedTextInserter {
    func captureTarget() -> FocusedInputTarget? { nil }

    func insert(_ text: String) throws {
        throw InsertionError.insertionMayHaveSucceeded
    }

    func insert(_ text: String, into target: FocusedInputTarget) throws {
        throw InsertionError.insertionMayHaveSucceeded
    }

    func canPaste(into target: FocusedInputTarget) -> Bool { true }
}

private struct FailedDeliveryStore: ClipboardStoring, FallbackTextInserter {
    func snapshot() -> ClipboardSnapshot? { nil }
    func setText(_ text: String) throws { throw InsertionError.pasteFailed }
    func restore(_ snapshot: ClipboardSnapshot?) throws {}
    func paste(_ text: String, preserveClipboard: Bool) throws { throw InsertionError.pasteFailed }
}

private actor MeteredAudioRecorder: AudioRecording {
    private(set) var lastMeteringEnabled: Bool?
    private(set) var readCount = 0
    func startRecording() async throws {}
    func stopRecording() async throws -> RecordedAudioClip {
        .init(fileURL: URL(fileURLWithPath: "/tmp/fake.wav"), duration: 1)
    }
    func recordingLevel(meteringEnabled: Bool) async -> Double {
        lastMeteringEnabled = meteringEnabled
        readCount += 1
        return meteringEnabled ? 0.8 : 0
    }
}

@MainActor
private func makeTestAppState() -> AppState {
    let suiteName = "DictationCoordinatorTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defaults.removePersistentDomain(forName: suiteName)
    return AppState(userDefaults: defaults)
}

private actor FailedCaptureRecorder: AudioRecording {
    func startRecording() async throws {}
    func stopRecording() async throws -> RecordedAudioClip {
        throw AudioSessionError.captureFailed("Disk is full")
    }
}
