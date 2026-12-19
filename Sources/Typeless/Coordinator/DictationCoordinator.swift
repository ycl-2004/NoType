import AppKit
import Foundation

@MainActor
final class DictationCoordinator {
    private enum InsertOutcome {
        case usedSelectedMode
        case copiedBecauseTargetChanged
        case copiedBecauseInsertionWasUncertain

        var statusText: String {
            switch self {
            case .usedSelectedMode:
                ""
            case .copiedBecauseTargetChanged:
                "Copied, not inserted"
            case .copiedBecauseInsertionWasUncertain:
                "Copied, check text"
            }
        }

        var debugMessage: String {
            switch self {
            case .usedSelectedMode:
                "Transcript ready"
            case .copiedBecauseTargetChanged:
                "Original input changed during dictation; transcript copied to clipboard"
            case .copiedBecauseInsertionWasUncertain:
                "Accessibility insertion could not be verified; transcript copied without paste to avoid duplication"
            }
        }
    }

    /// Recording stops itself after this long so a forgotten session cannot run unbounded.
    static let maximumRecordingDuration: TimeInterval = 300

    /// Anything shorter than this cannot contain speech — it is a mistrigger, a key bounce, or a
    /// cough. Transcribing it only invites a hallucinated sign-off.
    static let minimumClipDuration: TimeInterval = 0.3

    private let appState: AppState
    private let microphonePermissionManager: MicrophonePermissionManaging
    private let accessibilityPermissionManager: AccessibilityPermissionManaging
    private let audioRecorder: AudioRecording
    private let transcriptionEngine: TranscriptionEngine
    private let focusedTextInserter: FocusedTextInserter
    private let fallbackTextInserter: FallbackTextInserter
    private let clipboardStore: ClipboardStoring
    private var targetApplication: NSRunningApplication?
    private var targetInput: FocusedInputTarget?
    private var recordingTimeoutTask: Task<Void, Never>?
    private var audioLevelTask: Task<Void, Never>?
    private var activeStreamingEngine: StreamingTranscriptionEngine?
    /// The transcription a stop is waiting on, so Escape can abandon it.
    private var transcriptionTask: Task<TranscriptResult, Error>?
    /// Set when Escape arrives while a stop is transcribing. The stop checks it once the
    /// transcription returns, so a cancelled result is never inserted or copied, even from an
    /// engine that finishes its decode instead of honoring task cancellation.
    private var cancellationRequested = false

    /// `startDictation` awaits a microphone permission check, and the state stays `.idle` for that
    /// whole window. A second shortcut press during it used to start a second session: the first
    /// one began recording and the second failed with `alreadyRecording`, overwriting the running
    /// session's state with an error. The recorder kept running while the menu bar insisted no
    /// audio had been captured, and every further press restarted instead of stopping — the app
    /// could not be recovered without a relaunch.
    private var isHandlingToggle = false

    /// What has to be loaded before a dictation can start without waiting. R2T2 is one model for
    /// every language; macOS Speech has one for each.
    private struct EnginePreparation: Equatable {
        let engine: TranscriptionEngineChoice
        var language: DictationRecognitionLanguage?
        var script: ChineseScriptPreference?
    }

    /// What was last loaded, or is being loaded. `nil` until the launch preparation starts.
    private var prepared: EnginePreparation?
    private var settingsTask: Task<Void, Never>?
    private let settingsSettleTime: Duration

    deinit {
        settingsTask?.cancel()
        audioLevelTask?.cancel()
        recordingTimeoutTask?.cancel()
    }

    init(
        appState: AppState,
        microphonePermissionManager: MicrophonePermissionManaging = MicrophonePermissionManager(),
        accessibilityPermissionManager: AccessibilityPermissionManaging = AccessibilityPermissionManager(),
        audioRecorder: AudioRecording = AudioRecorder(),
        transcriptionEngine: TranscriptionEngine? = nil,
        focusedTextInserter: FocusedTextInserter = AccessibilityTextInserter(),
        fallbackTextInserter: FallbackTextInserter = ClipboardPasteFallback(),
        clipboardStore: ClipboardStoring = ClipboardStore(),
        settingsSettleTime: Duration = .seconds(1.5)
    ) {
        self.appState = appState
        self.settingsSettleTime = settingsSettleTime
        self.microphonePermissionManager = microphonePermissionManager
        self.accessibilityPermissionManager = accessibilityPermissionManager
        self.audioRecorder = audioRecorder
        // Built here rather than as a default argument because it needs `appState`, which a
        // default argument cannot reference.
        let resolvedEngine = transcriptionEngine ?? RoutingTranscriptionEngine(appState: appState)
        self.transcriptionEngine = resolvedEngine
        self.focusedTextInserter = focusedTextInserter
        self.fallbackTextInserter = fallbackTextInserter
        self.clipboardStore = clipboardStore

        if let readinessReporter = resolvedEngine as? LocalModelReadinessReporting {
            readinessReporter.onModelReadinessChange = { [weak appState] readiness in
                appState?.setLocalModelReadiness(readiness)
            }
        }
    }

    /// Called when the app terminates, so the local model is freed before exit-time teardown.
    func releaseTranscriptionResources() {
        settingsTask?.cancel()
        transcriptionTask?.cancel()
        activeStreamingEngine = nil
        transcriptionEngine.releaseResources()
    }

    /// What the current settings need.
    private var neededPreparation: EnginePreparation {
        let language = appState.selectedRecognitionLanguage
        let engine = appState.selectedTranscriptionEngine.resolvedEngine(for: language)
        guard engine == .appleSpeech else { return EnginePreparation(engine: engine) }
        return EnginePreparation(engine: engine, language: language, script: appState.selectedChineseScriptPreference)
    }

    private var canPrepare: Bool {
        switch appState.dictationState {
        case .idle, .error: true
        case .recording, .transcribing, .inserting: false
        }
    }

    /// Call after any change of state. When the settings have come to need another engine or
    /// language, it is loaded now instead of on the next dictation.
    ///
    /// The language shortcut steps through every language, and one of them may need a 1.5 GB
    /// download, so the settings have to stay as they are for a moment first.
    func prepareIfSettingsChanged() {
        guard let prepared, prepared != neededPreparation, canPrepare, settingsTask == nil else { return }
        settingsTask = Task { [weak self, settingsSettleTime] in
            var settled: EnginePreparation?
            while let needed = self?.neededPreparation, needed != settled {
                settled = needed
                try? await Task.sleep(for: settingsSettleTime)
            }
            guard let self, !Task.isCancelled else { return }
            self.settingsTask = nil
            guard self.prepared != self.neededPreparation, self.canPrepare else { return }
            await self.prepareForFirstDictation()
        }
    }

    /// Loads the model in the background at launch so the first dictation does not pay for it.
    func prepareForFirstDictation() async {
        prepared = neededPreparation
        appState.setLocalModelReadiness(.preparing)
        appState.setDebugMessage("Preloading transcription model")
        AppLogger.log("prepareForFirstDictation: preloading transcription model")
        await transcriptionEngine.prewarm(
            language: appState.selectedRecognitionLanguage,
            chineseScriptPreference: appState.selectedChineseScriptPreference
        )

        // Simple test or alternate engines do not report their own lifecycle. Reaching this point
        // still means their best-effort prewarm completed, so finish the state transition for them.
        if appState.localModelReadiness == .preparing {
            appState.setLocalModelReadiness(.ready)
        }

        switch appState.localModelReadiness {
        case .ready:
            appState.setDebugMessage("Transcription model ready")
            AppLogger.log("prepareForFirstDictation: transcription model ready")
        case let .failed(reason):
            appState.setDebugMessage("Transcription model preparation failed")
            AppLogger.log("prepareForFirstDictation: transcription model preparation failed: \(reason)")
        case .waiting, .preparing:
            break
        }
    }

    func toggleDictation() async {
        guard isHandlingToggle == false else {
            AppLogger.log("toggleDictation ignored: a start or stop is already in flight")
            return
        }
        isHandlingToggle = true
        defer { isHandlingToggle = false }

        AppLogger.log("toggleDictation called in state=\(String(describing: appState.dictationState))")
        switch appState.dictationState {
        case .idle, .error:
            await startDictation()
        case .recording:
            await stopDictation()
        case .transcribing, .inserting:
            break
        }
    }

    private func startDictation() async {
        cancellationRequested = false
        targetApplication = captureTargetApplication()
        targetInput = focusedTextInserter.captureTarget()
        appState.lastError = nil
        appState.setDebugMessage("Requesting microphone permission")
        AppLogger.log(
            "startDictation: requesting microphone permission, " +
            "targetApp=\(targetApplication?.bundleIdentifier ?? "unknown"), " +
            "targetInput=\(targetInput?.debugDescription ?? "none")"
        )

        let microphoneState = await microphonePermissionManager.requestIfNeeded()
        AppLogger.log("startDictation: microphone permission=\(String(describing: microphoneState))")
        guard microphoneState == .authorized else {
            appState.setError(.microphonePermissionRequired)
            appState.setDebugMessage("Microphone permission denied")
            return
        }

        do {
            appState.setDebugMessage("Starting recorder")
            if let streamingEngine = transcriptionEngine as? StreamingTranscriptionEngine,
               streamingEngine.canStream,
               let streamingRecorder = audioRecorder as? StreamingAudioRecording {
                let language = appState.selectedRecognitionLanguage
                let scriptPreference = appState.selectedChineseScriptPreference
                let sink = try await streamingEngine.beginStreaming(
                    language: language,
                    chineseScriptPreference: scriptPreference
                )
                activeStreamingEngine = streamingEngine
                do {
                    try await streamingRecorder.startRecording(onAudioChunk: sink)
                } catch {
                    activeStreamingEngine = nil
                    streamingEngine.cancelStreaming()
                    throw error
                }
            } else {
                try await audioRecorder.startRecording()
            }
            appState.update(for: .recording)
            startAudioLevelUpdates()
            appState.setDebugMessage("Recorder started")
            AppLogger.log("startDictation: recorder started")
            startRecordingTimeout()
        } catch AudioSessionError.alreadyRecording {
            // A recorder left running by an earlier failed transition would otherwise reject every
            // future dictation. Discard it and report a state the user can act on.
            AppLogger.log("startDictation: recorder was already running, discarding the stale session")
            activeStreamingEngine?.cancelStreaming()
            activeStreamingEngine = nil
            if let staleClip = try? await audioRecorder.stopRecording() {
                staleClip.deleteFile()
            }
            appState.update(for: .idle)
            appState.statusText = "Ready, press again"
            appState.setDebugMessage("Discarded a stale recording session; ready to start again")
        } catch AudioSessionError.invalidInputFormat {
            activeStreamingEngine?.cancelStreaming()
            activeStreamingEngine = nil
            appState.setError(.invalidAudioInput)
            appState.setDebugMessage("Invalid audio input format")
            AppLogger.log("startDictation: invalid audio input format")
        } catch {
            activeStreamingEngine?.cancelStreaming()
            activeStreamingEngine = nil
            appState.setError(.noRecordedAudio)
            appState.setDebugMessage("Recorder failed: \(error.localizedDescription)")
            AppLogger.log("startDictation: recorder failed \(error.localizedDescription)")
        }
    }

    /// Abandons the current session: the recording is deleted, nothing is inserted, and the
    /// clipboard is left as it was. Recording stops immediately; a transcription in progress is
    /// cancelled and its result discarded when it returns.
    func cancelDictation() async {
        switch appState.dictationState {
        case .recording:
            guard isHandlingToggle == false else { return }
            isHandlingToggle = true
            defer { isHandlingToggle = false }
            AppLogger.log("cancelDictation: cancelling recording")
            cancelRecordingTimeout()
            audioLevelTask?.cancel()
            audioLevelTask = nil
            activeStreamingEngine?.cancelStreaming()
            activeStreamingEngine = nil
            do {
                try await audioRecorder.stopRecording().deleteFile()
            } catch {
                AppLogger.log("cancelDictation: recorder stop failed while cancelling: \(error)")
            }
            finishCancelled()
        case .transcribing:
            guard cancellationRequested == false else { return }
            AppLogger.log("cancelDictation: cancelling transcription in progress")
            cancellationRequested = true
            transcriptionTask?.cancel()
            (transcriptionEngine as? StreamingTranscriptionEngine)?.cancelStreaming()
        case .idle, .inserting, .error:
            return
        }
    }

    private func finishCancelled() {
        cancellationRequested = false
        appState.update(for: .idle, outcome: .cancelled)
        appState.statusText = "Cancelled"
        appState.setDebugMessage("Dictation cancelled; nothing inserted and the clipboard was left untouched")
        AppLogger.log("cancelDictation: session cancelled")
    }

    private func startRecordingTimeout() {
        recordingTimeoutTask?.cancel()
        recordingTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(Self.maximumRecordingDuration))
            guard !Task.isCancelled, let self else { return }
            await self.stopDictationAfterReachingTimeLimit()
        }
    }

    private func startAudioLevelUpdates() {
        audioLevelTask?.cancel()
        let recorder = audioRecorder
        audioLevelTask = Task { [weak appState] in
            while !Task.isCancelled {
                guard let appState, appState.dictationState == .recording else { return }
                let enabled = appState.showsVoiceOverlay
                let level = await recorder.recordingLevel(meteringEnabled: enabled)
                guard !Task.isCancelled else { return }
                if enabled {
                    appState.appendVoiceAudioLevel(level)
                } else {
                    appState.resetVoiceAudioLevels()
                }
                try? await Task.sleep(for: .milliseconds(enabled ? 50 : 200))
            }
        }
    }

    private func cancelRecordingTimeout() {
        recordingTimeoutTask?.cancel()
        recordingTimeoutTask = nil
    }

    private func stopDictationAfterReachingTimeLimit() async {
        guard appState.dictationState == .recording else { return }

        AppLogger.log("stopDictation: reached the \(Int(Self.maximumRecordingDuration))s recording limit")
        appState.setDebugMessage("Reached the recording time limit; transcribing what was captured")
        await stopDictation()
    }

    /// Ends the session without inserting anything and, critically, without touching the
    /// clipboard — overwriting it with an empty string would destroy whatever the user had copied.
    private func finishWithoutInserting(statusText: String, debugMessage: String) {
        appState.update(for: .idle, outcome: .noSpeech)
        appState.statusText = statusText
        appState.setDebugMessage(debugMessage)
        AppLogger.log("stopDictation: \(debugMessage)")
    }

    private func stopDictation() async {
        cancelRecordingTimeout()
        audioLevelTask?.cancel()
        audioLevelTask = nil
        appState.update(for: .transcribing)
        appState.setDebugMessage("Stopping recorder")
        AppLogger.log("stopDictation: stopping recorder")
        let clock = ContinuousClock()
        let stopRequested = clock.now

        do {
            await activeStreamingEngine?.stopPreviews()
            await audioRecorder.captureRestOfSpeech(minimumDuration: Self.minimumClipDuration)
            let speechCaptured = clock.now
            let clip = try await audioRecorder.stopRecording()
            let recorderStopped = clock.now
            // Runs on every exit from this scope, so a failed transcription cannot leak the audio.
            defer { clip.deleteFile() }
            if let url = clip.fileURL { AppLogger.log("stopDictation: clip recorded at \(url.path)") }

            if let duration = clip.duration, duration < Self.minimumClipDuration {
                activeStreamingEngine?.cancelStreaming()
                activeStreamingEngine = nil
                finishWithoutInserting(
                    statusText: "Too short",
                    debugMessage: "Clip was \(String(format: "%.2f", duration))s, below the \(Self.minimumClipDuration)s minimum; skipped transcription"
                )
                return
            }
            let recognitionLanguage = appState.selectedRecognitionLanguage
            let chineseScriptPreference = appState.selectedChineseScriptPreference
            appState.setDebugMessage("Transcribing (\(recognitionLanguage.statusDescription))")
            let streamingEngine = activeStreamingEngine
            activeStreamingEngine = nil
            let transcriptionEngine = self.transcriptionEngine
            let task = Task { () throws -> TranscriptResult in
                if let streamingEngine {
                    return try await streamingEngine.finishStreaming()
                }
                return try await transcriptionEngine.transcribe(
                    clip,
                    language: recognitionLanguage,
                    chineseScriptPreference: chineseScriptPreference
                )
            }
            transcriptionTask = task
            defer { transcriptionTask = nil }
            let transcript: TranscriptResult
            do {
                transcript = try await task.value
            } catch where cancellationRequested {
                finishCancelled()
                return
            }
            if cancellationRequested {
                finishCancelled()
                return
            }
            let transcribed = clock.now
            guard transcript.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false else {
                finishWithoutInserting(
                    statusText: "Nothing to insert",
                    debugMessage: "Transcript was empty after cleanup; clipboard left untouched"
                )
                return
            }

            appState.setLastTranscript(transcript.text)
            appState.update(for: .inserting)
            AppLogger.log("stopDictation: transcript length=\(transcript.text.count)")
            let insertOutcome = try insert(transcript.text)
            let inserted = clock.now
            let onlyCopied = insertOutcome == .copiedBecauseTargetChanged
                || insertOutcome == .copiedBecauseInsertionWasUncertain
                || appState.selectedSuccessStatusMode == .transcriptCopied
            appState.update(for: .idle, outcome: onlyCopied ? .copied : .inserted)
            appState.statusText = insertOutcome == .usedSelectedMode
                ? appState.selectedSuccessStatusMode.statusText
                : insertOutcome.statusText
            appState.setDebugMessage(insertOutcome.debugMessage)
            AppLogger.log("stopDictation: transcript copied or inserted")
            // The wait the user feels after stopping, split by stage.
            AppLogger.log(
                "stopDictation: timing audio=\(clip.duration.map { String(format: "%.2f", $0) } ?? "n/a")s " +
                    "rest=\((speechCaptured - stopRequested).wholeMilliseconds)ms " +
                    "recorder=\((recorderStopped - speechCaptured).wholeMilliseconds)ms " +
                    "transcribe=\((transcribed - recorderStopped).wholeMilliseconds)ms " +
                    "insert=\((inserted - transcribed).wholeMilliseconds)ms " +
                    "total=\((inserted - stopRequested).wholeMilliseconds)ms"
            )
        } catch let error as DictationError {
            activeStreamingEngine?.cancelStreaming()
            activeStreamingEngine = nil
            appState.setError(error)
            appState.setDebugMessage("Dictation error: \(error.userMessage)")
            AppLogger.log("stopDictation: dictation error \(error.userMessage)")
        } catch let error as AudioSessionError {
            activeStreamingEngine?.cancelStreaming()
            activeStreamingEngine = nil
            appState.setError(.transcriptionFailed("Audio capture failed; incomplete recording was discarded. Please retry."))
            appState.setDebugMessage("Audio capture error: \(error)")
            AppLogger.log("stopDictation: audio capture failed: \(error)")
        } catch let error as TranscriptionError {
            activeStreamingEngine?.cancelStreaming()
            activeStreamingEngine = nil
            appState.setError(.transcriptionFailed(String(describing: error)))
            appState.setDebugMessage("Transcription error")
            AppLogger.log("stopDictation: transcription error \(String(describing: error))")
        } catch let error as InsertionError {
            activeStreamingEngine?.cancelStreaming()
            activeStreamingEngine = nil
            switch error {
            case .notTrusted:
                appState.setError(.accessibilityPermissionRequired)
                appState.setDebugMessage("Accessibility permission required")
                AppLogger.log("stopDictation: accessibility permission required")
            default:
                appState.setError(.insertionFailed(String(describing: error)))
                appState.setDebugMessage("Insertion error")
                AppLogger.log("stopDictation: insertion error \(String(describing: error))")
            }
            if appState.selectedSuccessStatusMode == .transcriptCopied {
                appState.setVoiceOverlayStatus(.copyFailed)
            }
        } catch {
            activeStreamingEngine?.cancelStreaming()
            activeStreamingEngine = nil
            let failedDuringInsertion = appState.dictationState == .inserting
            appState.setError(failedDuringInsertion
                ? .insertionFailed(error.localizedDescription)
                : .transcriptionFailed(error.localizedDescription))
            if failedDuringInsertion, appState.selectedSuccessStatusMode == .transcriptCopied {
                appState.setVoiceOverlayStatus(.copyFailed)
            }
            appState.setDebugMessage("Unexpected error")
            AppLogger.log("stopDictation: unexpected error \(error.localizedDescription)")
        }
    }

    private func insert(_ text: String) throws -> InsertOutcome {
        switch appState.selectedSuccessStatusMode {
        case .both:
            reactivateTargetApplicationIfNeeded()
            try clipboardStore.setText(text)
            AppLogger.log("insert: latest transcript synced to clipboard")

            guard accessibilityPermissionManager.isTrusted() else {
                accessibilityPermissionManager.promptIfNeeded()
                throw InsertionError.notTrusted
            }

            do {
                try insertIntoCapturedTargetOrCurrent(text)
                return .usedSelectedMode
            } catch InsertionError.capturedTargetUnavailable {
                AppLogger.log("insert: original input changed, keeping transcript in clipboard instead of inserting elsewhere")
                return .copiedBecauseTargetChanged
            } catch InsertionError.insertionMayHaveSucceeded {
                AppLogger.log("insert: accessibility write may have landed; skipping paste to avoid duplicate insertion")
                return .copiedBecauseInsertionWasUncertain
            } catch {
                AppLogger.log("insert: direct accessibility insert failed, falling back to paste")
                try fallbackTextInserter.paste(text, preserveClipboard: false)
                return .usedSelectedMode
            }
        case .transcriptCopied:
            try clipboardStore.setText(text)
            AppLogger.log("insert: transcript copied only")
            return .usedSelectedMode
        case .transcriptInserted:
            reactivateTargetApplicationIfNeeded()

            guard accessibilityPermissionManager.isTrusted() else {
                accessibilityPermissionManager.promptIfNeeded()
                throw InsertionError.notTrusted
            }

            AppLogger.log("insert: transcript inserted only")
            do {
                try insertIntoCapturedTargetOrCurrent(text)
                return .usedSelectedMode
            } catch InsertionError.capturedTargetUnavailable {
                AppLogger.log("insert: original input changed in insert-only mode, copying transcript instead of inserting into a different field")
                try clipboardStore.setText(text)
                return .copiedBecauseTargetChanged
            } catch InsertionError.insertionMayHaveSucceeded {
                AppLogger.log("insert: accessibility write may have landed in insert-only mode; copying without paste to avoid duplicate insertion")
                try clipboardStore.setText(text)
                return .copiedBecauseInsertionWasUncertain
            } catch {
                AppLogger.log("insert: direct accessibility insert failed in insert-only mode, falling back to paste")
                try fallbackTextInserter.paste(text, preserveClipboard: true)
                return .usedSelectedMode
            }
        }
    }

    private func insertIntoCapturedTargetOrCurrent(_ text: String) throws {
        if let targetInput {
            do {
                AppLogger.log("insert: trying captured input target \(targetInput.debugDescription)")
                try focusedTextInserter.insert(text, into: targetInput)
                return
            } catch InsertionError.insertionMayHaveSucceeded {
                throw InsertionError.insertionMayHaveSucceeded
            } catch {
                if focusedTextInserter.canPaste(into: targetInput) {
                    AppLogger.log("insert: original input still focused; using paste for unsupported accessibility insertion")
                    throw InsertionError.unsupportedFocusedElement
                }
                AppLogger.log("insert: captured input target failed, refusing to redirect into a different focused field")
                throw InsertionError.capturedTargetUnavailable
            }
        }

        try focusedTextInserter.insert(text)
    }

    private func captureTargetApplication() -> NSRunningApplication? {
        NSWorkspace.shared.frontmostApplication
    }

    /// Nothing to wait for when the target app never left the front, which is the usual dictation.
    private func reactivateTargetApplicationIfNeeded() {
        guard let targetApplication,
              targetApplication != NSRunningApplication.current,
              targetApplication != NSWorkspace.shared.frontmostApplication else {
            return
        }

        AppLogger.log("insert: reactivating target app \(targetApplication.bundleIdentifier ?? "unknown")")
        targetApplication.activate()

        let timeout = Date().addingTimeInterval(0.6)
        while NSWorkspace.shared.frontmostApplication?.processIdentifier != targetApplication.processIdentifier,
              Date() < timeout {
            RunLoop.current.run(until: Date().addingTimeInterval(0.03))
        }

        // An app can be frontmost before its window has keyboard focus back.
        RunLoop.current.run(until: Date().addingTimeInterval(0.26))
    }
}
