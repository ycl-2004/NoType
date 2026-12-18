import AppKit
import Combine
import Testing
@testable import Typeless

@MainActor
struct VoiceOverlayTests {
    @Test
    func allOverlayMessagesStayUnderFiveCharacters() {
        for status in VoiceOverlayStatus.allCases where status != .hidden {
            #expect((1..<5).contains(status.text.count))
        }
    }

    @Test
    func preferencesPersistAndZeroIsNotMistakenForMissing() {
        let name = "VoiceOverlayTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let state = AppState(userDefaults: defaults)
        #expect(state.showsVoiceOverlay)
        #expect(state.showsLiveTranscript)
        #expect(state.voiceOverlayTiming == VoiceOverlayTiming(successDuration: 1.5, failureDuration: 1.5))
        state.showsVoiceOverlay = false
        state.showsLiveTranscript = false
        state.setVoiceOverlayDuration(0, forFailure: false)
        state.setVoiceOverlayDuration(5, forFailure: true)
        let restored = AppState(userDefaults: defaults)
        #expect(!restored.showsVoiceOverlay)
        #expect(!restored.showsLiveTranscript)
        #expect(restored.voiceOverlayTiming.successDuration == 0)
        #expect(restored.voiceOverlayTiming.failureDuration == 5)
    }

    @Test
    func invalidDurationsAreBoundedAndContinuousStatesHaveNoTimeout() {
        let timing = VoiceOverlayTiming(successDuration: -1, failureDuration: 200)
        #expect(timing.duration(for: .copied) == 0)
        #expect(timing.duration(for: .insertionFailed) == 5)
        #expect(timing.duration(for: .recording) == nil)
        #expect(timing.duration(for: .transcribing) == nil)
        #expect(VoiceOverlayTiming(successDuration: .nan).successDuration == 1.5)
    }

    @Test
    func levelsDoNotRefreshMenusAndLateSamplesCannotReviveWaveform() {
        let state = makeOverlayState()
        state.update(for: .recording)
        var menuRefreshes = 0
        state.onChange = { menuRefreshes += 1 }
        state.appendVoiceAudioLevel(0.6)
        #expect(state.voiceAudioLevels.last == 0.6)
        #expect(menuRefreshes == 0)
        state.update(for: .transcribing)
        state.appendVoiceAudioLevel(1)
        #expect(state.voiceAudioLevels.allSatisfy { $0 == 0 })
        #expect(state.voiceOverlayStatus == .transcribing)
    }

    @Test
    func meterMappingRespondsToSpeechAndRejectsInvalidReadings() {
        #expect(AudioRecorder.normalizedLevel(decibels: -160) == 0)
        #expect(AudioRecorder.normalizedLevel(decibels: -55) == 0)
        #expect(AudioRecorder.normalizedLevel(decibels: -30) > 0)
        #expect(AudioRecorder.normalizedLevel(decibels: -10) > AudioRecorder.normalizedLevel(decibels: -30))
        #expect(AudioRecorder.normalizedLevel(decibels: 10) == 1)
        #expect(AudioRecorder.normalizedLevel(decibels: .nan) == 0)
    }

    /// Levels from logged dictations at the built-in microphone: room noise at -60 and below, the
    /// middle of speech at -40, its loudest hundredth at -28.
    @Test
    func ordinarySpeechUsesMostOfTheWaveformAndRoomNoiseNone() {
        #expect(AudioRecorder.normalizedLevel(decibels: -60) == 0)
        #expect((0.35...0.65).contains(AudioRecorder.normalizedLevel(decibels: -40)))
        #expect((0.7..<1).contains(AudioRecorder.normalizedLevel(decibels: -28)))
    }

    @Test
    func bottomCenterPlacementRespectsDockAndSecondaryScreenCoordinates() {
        let screen = NSRect(x: -1920, y: 90, width: 1920, height: 990)
        let frame = VoiceOverlayController.frame(in: screen)
        #expect(frame.midX == screen.midX)
        #expect(frame.minY + VoiceOverlayView.shadowMargin == screen.minY + 20)
        #expect(screen.contains(frame))
    }

    @Test
    func offeredDurationsIncludeOneSavedAsSomethingElse() {
        #expect(VoiceOverlayTiming.choices(including: 1.5) == [0, 0.5, 1, 1.5, 2, 3, 5])
        #expect(VoiceOverlayTiming.choices(including: 2.75) == [0, 0.5, 1, 1.5, 2, 2.75, 3, 5])
        #expect([0, 1, 2.75].map(VoiceOverlayTiming.label) == ["Hidden", "1 second", "2.75 seconds"])
    }

    @Test
    func aBatchOfLiveTextIsTypedOutWithinHalfASecond() {
        // A few characters: one at a time, at the slowest pace.
        let few = LiveTranscriptReveal(shown: 10, total: 13)
        #expect(few.start == 10)
        #expect(few.counts == [11, 12, 13])
        #expect(few.pause == LiveTranscriptReveal.longestPause)

        // An ordinary batch: one at a time, sharing out the whole duration.
        let batch = LiveTranscriptReveal(shown: 10, total: 28)
        #expect(batch.counts == Array(11...28))
        // 500 ms does not divide evenly by 18; the steps fall short of it by less than a millisecond.
        let total = batch.pause * batch.counts.count
        #expect(total <= LiveTranscriptReveal.duration && total > LiveTranscriptReveal.duration - .milliseconds(1))

        // A large batch: several characters a step, never longer than the duration.
        let large = LiveTranscriptReveal(shown: 0, total: 100)
        #expect(large.counts.count == LiveTranscriptReveal.mostSteps)
        #expect(large.counts.last == 100)
        #expect(zip(large.counts, large.counts.dropFirst()).allSatisfy { $0 < $1 })
        #expect(large.pause * large.counts.count <= LiveTranscriptReveal.duration)
    }

    @Test
    func rewrittenOrShorterLiveTextChangesAtOnce() {
        // Same length or shorter: nothing to type out, and no more on show than the text has.
        #expect(LiveTranscriptReveal(shown: 20, total: 20) == LiveTranscriptReveal(shown: 25, total: 20))
        let shorter = LiveTranscriptReveal(shown: 50, total: 40)
        #expect(shorter.start == 40)
        #expect(shorter.counts.isEmpty)
    }

    @Test
    func liveTranscriptStaysUntilTheOutcomeReplacesIt() {
        for (end, outcome) in [(DictationState.idle, VoiceOverlayStatus.inserted), (.idle, .cancelled), (.error(.insertionFailed("test")), .insertionFailed)] {
            let state = makeOverlayState()
            var shown: [VoiceOverlayStatus] = []
            let subscription = state.$voiceOverlayStatus.removeDuplicates().dropFirst().sink { shown.append($0) }
            state.update(for: .recording)
            state.setLiveTranscript("  hello from the live buffer  ")
            for waiting in [DictationState.transcribing, .inserting] {
                state.update(for: waiting)
                #expect(state.liveTranscriptPreview == "hello from the live buffer")
            }
            state.update(for: end, outcome: outcome)
            #expect(state.liveTranscriptPreview == nil)
            // One wait, then the outcome: no separate insertion step and no hidden gap.
            #expect(shown == [.recording, .transcribing, outcome])
            subscription.cancel()
        }
    }
}

@Suite(.serialized)
@MainActor
struct VoiceOverlayWindowTests {
    @Test
    func recordingShowsImmediatelyWithoutTakingFocusAndCanBeHidden() {
        let state = makeOverlayState()
        let controller = VoiceOverlayController(appState: state)
        defer { controller.close() }
        let frontmost = NSWorkspace.shared.frontmostApplication?.processIdentifier
        state.update(for: .recording)
        #expect(controller.panel.isVisible)
        #expect(!controller.panel.canBecomeKey && !controller.panel.canBecomeMain)
        #expect(!controller.panel.isKeyWindow)
        #expect(controller.panel.ignoresMouseEvents)
        #expect(NSWorkspace.shared.frontmostApplication?.processIdentifier == frontmost)
        state.showsVoiceOverlay = false
        #expect(!controller.panel.isVisible)
        state.showsVoiceOverlay = true
        #expect(controller.panel.isVisible)
    }

    @Test
    func oneSessionKeepsOneViewAndTheNextStartsFresh() {
        let state = makeOverlayState()
        let controller = VoiceOverlayController(appState: state)
        defer { controller.close() }
        state.update(for: .recording)
        let first = controller.panel.contentView
        state.update(for: .transcribing)
        state.update(for: .idle, outcome: .inserted)
        #expect(controller.panel.contentView === first)
        state.setVoiceOverlayStatus(.hidden)
        #expect(!controller.panel.isVisible)
        state.update(for: .recording)
        #expect(controller.panel.contentView !== first)
    }

    @Test
    func zeroHidesSuccessButStillShowsRecordingAndFailure() {
        let state = makeOverlayState()
        state.setVoiceOverlayDuration(0, forFailure: false)
        let controller = VoiceOverlayController(appState: state)
        defer { controller.close() }
        state.update(for: .recording)
        #expect(controller.panel.isVisible)
        state.setVoiceOverlayStatus(.inserted)
        #expect(!controller.panel.isVisible)
        state.setError(.insertionFailed("test"))
        #expect(controller.panel.isVisible)
    }

    @Test
    func editingDurationExpiresExistingResultAndDoesNotReviveIt() async throws {
        let state = makeOverlayState()
        state.setVoiceOverlayDuration(5, forFailure: false)
        let controller = VoiceOverlayController(appState: state)
        defer { controller.close() }
        state.setVoiceOverlayStatus(.copied)
        #expect(controller.panel.isVisible)
        state.setVoiceOverlayDuration(0, forFailure: false)
        #expect(!controller.panel.isVisible)
        try await Task.sleep(for: .milliseconds(100))
        #expect(state.voiceOverlayStatus == .hidden)
        state.setVoiceOverlayDuration(5, forFailure: false)
        state.showsVoiceOverlay = false
        state.showsVoiceOverlay = true
        #expect(!controller.panel.isVisible)
    }

    @Test(arguments: [100, 380])
    func previousCountdownCannotDismissNextRecording(startDelay: Int) async throws {
        let state = makeOverlayState()
        state.setVoiceOverlayDuration(0.5, forFailure: false)
        let controller = VoiceOverlayController(appState: state)
        defer { controller.close() }
        state.setVoiceOverlayStatus(.copied)
        // Cover both the hold and the active fade: cancelling a Task alone must not
        // leave an AppKit alpha animation fading out the next session.
        try await Task.sleep(for: .milliseconds(startDelay))
        state.update(for: .recording)
        try await Task.sleep(for: .milliseconds(600))
        #expect(state.voiceOverlayStatus == .recording)
        #expect(controller.panel.isVisible)
        #expect(controller.panel.alphaValue == 1)
    }

    @Test
    func resultsExpireEvenWhenOverlayIsDisabled() async throws {
        let state = makeOverlayState()
        state.showsVoiceOverlay = false
        state.setVoiceOverlayDuration(0.5, forFailure: true)
        let controller = VoiceOverlayController(appState: state)
        defer { controller.close() }
        state.setError(.transcriptionFailed("test detail"))
        try await Task.sleep(for: .milliseconds(700))
        state.showsVoiceOverlay = true
        #expect(!controller.panel.isVisible)
        #expect(state.lastError == .transcriptionFailed("test detail"))
    }

    // Optional native rendering evidence. Uses the actual NSHostingView and window, not HTML.
    @Test
    func captureNativeStatesWhenRequested() async throws {
        guard let path = ProcessInfo.processInfo.environment["NOTYPE_OVERLAY_QA_DIR"] else { return }
        let directory = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let state = makeOverlayState()
        let controller = VoiceOverlayController(appState: state)
        defer { controller.close() }
        state.update(for: .recording)
        for decibels: Float in [-47, -40, -30, -36, -43] {
            state.appendVoiceAudioLevel(AudioRecorder.normalizedLevel(decibels: decibels))
        }
        func capture(_ name: String, after wait: Duration = .milliseconds(250)) async throws {
            try await Task.sleep(for: wait)
            let view = try #require(controller.panel.contentView)
            view.layoutSubtreeIfNeeded()
            let bitmap = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: bitmap)
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: directory.appendingPathComponent("\(name).png"))
        }
        try await capture("recording")
        state.setLiveTranscript("最后这一句完整显示")
        try await capture("recordingTypingOut")
        // A batch is on show within `LiveTranscriptReveal.duration`.
        try await Task.sleep(for: LiveTranscriptReveal.duration)
        try await capture("recordingWithShortLiveTranscript")
        state.setLiveTranscript("我们现在先把这几个小问题改完，然后再看语义清洗要不要做，最后这一句应该完整显示在右边")
        try await Task.sleep(for: LiveTranscriptReveal.duration)
        try await capture("recordingWithLiveTranscript")
        // After stop the same words wait, dimmed, and the capsule moves to the outcome's shape.
        state.update(for: .transcribing)
        try await capture("transcribingWithLiveTranscript-060ms", after: .milliseconds(60))
        try await capture("transcribingWithLiveTranscript")
        try await capture("transcribingWithLiveTranscript-later", after: .milliseconds(700))
        state.update(for: .idle, outcome: .inserted)
        try await capture("insertedAfterLiveTranscript-060ms", after: .milliseconds(60))
        try await capture("insertedAfterLiveTranscript")
        for status in [VoiceOverlayStatus.transcribing, .inserted, .copied, .cancelled, .insertionFailed] {
            state.setVoiceOverlayStatus(status)
            try await capture("\(status)")
        }
    }
}

@MainActor
private func makeOverlayState() -> AppState {
    AppState(userDefaults: UserDefaults(suiteName: "VoiceOverlayTests.\(UUID().uuidString)")!)
}
