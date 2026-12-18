import AppKit
import Testing
@testable import Typeless

@MainActor
struct MenuBarMenuTests {
    private let defaults: UserDefaults
    private let state: AppState
    private let clipboard = RecordingClipboard()

    init() {
        defaults = UserDefaults(suiteName: "MenuBarMenuTests.\(UUID().uuidString)")!
        state = AppState(userDefaults: defaults)
    }

    private func makeController(
        accessibility: Bool = true, microphone: PermissionState = .authorized, modelInstalled: Bool = true
    ) -> MenuBarController {
        MenuBarController(
            appState: state, coordinator: DictationCoordinator(appState: state),
            microphonePermissionManager: FixedMicrophonePermission(state: microphone),
            accessibilityPermissionManager: FixedAccessibilityPermission(trusted: accessibility),
            localModelManager: FixedModel(installed: modelInstalled), clipboardStore: clipboard
        )
    }

    private func choose(_ item: NSMenuItem?) throws {
        let item = try #require(item)
        #expect(item.isEnabled)
        #expect(NSApplication.shared.sendAction(try #require(item.action), to: item.target, from: item))
    }

    private func saved() -> AppState { AppState(userDefaults: defaults) }

    // MARK: - Main menu

    @Test
    func mainMenuHoldsWhatIsUsedEveryDayWithItsCurrentValue() {
        state.setRecognitionLanguage(.chinese)
        state.setChineseScriptPreference(.simplified)
        let items = makeController().makeMenu().items
        #expect(items.map(\.name).filter { $0.isEmpty == false } == [
            "Ready", "Start Dictation", "Copy Last Transcript",
            "Language", "Chinese Script", "Output", "Hotwords…",
            "Overlay", "Shortcuts", "Advanced", "Quit NoType"
        ])
        func value(_ title: String) -> String? { items.first { $0.name == title }?.shownValue }
        #expect(value("Start Dictation") == "Double Command")
        #expect(value("Language") == "中文优先")
        #expect(value("Chinese Script") == "简体")
        #expect(value("Output") == "Insert + Copy")
    }

    /// A menu is as wide as its longest line, so a status or an error must never be that line.
    @Test
    func noStatusMakesTheMenuWider() {
        let controller = makeController()
        let width = controller.makeMenu().size.width
        let long = String(repeating: "Could not load audio for R2T2. ", count: 10)
        for state in [
            DictationState.recording, .transcribing, .inserting, .error(.transcriptionFailed(long)),
            .error(.insertionFailed(long)), .error(.microphonePermissionRequired),
            .error(.accessibilityPermissionRequired), .error(.noRecordedAudio), .error(.invalidAudioInput)
        ] {
            self.state.update(for: state)
            #expect(controller.makeMenu().size.width <= width, "\(state)")
        }
        state.update(for: .idle)
        // The outcomes the coordinator writes.
        for outcome in DictationSuccessStatusMode.allCases.map(\.statusText)
            + ["Copied, not inserted", "Copied, check text", "Nothing to insert", "Too short", "Cancelled", "Ready, press again"] {
            state.statusText = outcome
            #expect(controller.makeMenu().size.width <= width, "\(outcome)")
        }
        for readiness in [LocalModelReadiness.preparing, .failed(long)] {
            state.setLocalModelReadiness(readiness)
            #expect(controller.makeMenu().size.width <= width, "\(readiness)")
        }
    }

    @Test
    func aLongShortcutNameDoesNotMakeTheMenuWider() {
        let controller = makeController()
        let width = controller.makeMenu().size.width
        state.removeDictationShortcut(at: 0)
        state.addDictationShortcut(ShortcutBinding(
            keyCode: 14, keyName: "E", modifiers: [.leftCommand, .rightOption, .leftShift], pressStyle: .double
        ))
        #expect(controller.makeMenu().size.width <= width)
    }

    @Test
    func longDiagnosticsStayShortAndKeepTheWholeTextInTheTooltip() throws {
        let long = String(repeating: "Could not load audio for R2T2. ", count: 10)
        state.setError(.transcriptionFailed(long))
        state.setDebugMessage(long)
        state.setLocalModelReadiness(.failed(long))
        let controller = makeController()
        let width = NSMenu(items: controller.advancedItems()).size.width
        #expect(width < 420)
        #expect(controller.diagnosticsItems().contains { $0.toolTip == "Transcription failed: \(long)" })
    }

    @Test
    func nothingIsMoreThanTwoLevelsDownAndEveryChoiceWorks() {
        state.addRecognitionModeShortcut(ShortcutBinding(modifier: .rightOption, pressStyle: .single))
        var choices = 0
        func walk(_ menu: NSMenu, depth: Int) {
            #expect(depth <= 2)
            #expect(!menu.autoenablesItems)
            for item in menu.items {
                if let submenu = item.submenu {
                    walk(submenu, depth: depth + 1)
                } else if let action = item.action {
                    choices += 1
                    #expect((item.target as? NSObject)?.responds(to: action) == true, "\(item.title)")
                } else if !item.isSeparatorItem, !item.isSectionHeader {
                    #expect(!item.isEnabled, "\(item.title) does nothing when chosen")
                }
            }
        }
        walk(makeController().makeMenu(), depth: 0)
        #expect(choices > 30)
    }

    @Test
    func missingPermissionsAreOnTheFirstLevelUntilGranted() {
        let missing = makeController(accessibility: false, microphone: .denied).makeMenu().items.map(\.name)
        #expect(missing.contains("Allow Accessibility Access…"))
        #expect(missing.contains("Allow Microphone Access…"))
        // Not asked yet: macOS asks on the first dictation, and Settings has no entry to open before.
        let unasked = makeController(microphone: .notDetermined).makeMenu().items.map(\.name)
        #expect(!unasked.contains { $0.hasPrefix("Allow") })
    }

    @Test
    func lastTranscriptIsCopiedWholeAndNeverShown() throws {
        let controller = makeController()
        func item() -> NSMenuItem? { controller.makeMenu().items.first { $0.name == "Copy Last Transcript" } }
        #expect(item()?.isEnabled == false)
        let words = String(repeating: "一段很长的话。", count: 60)
        state.setLastTranscript(words)
        try choose(item())
        #expect(clipboard.text == words)
        #expect(!controller.makeMenu().items.contains { $0.name.contains("一段") || $0.toolTip?.contains("一段") == true })
    }

    // MARK: - Choices

    @Test
    func everyChoiceIsSavedAndChecked() throws {
        let controller = makeController()
        func check<Option: MenuOption>(
            _ items: () -> [NSMenuItem], _ setting: (AppState) -> Option
        ) throws {
            for (index, option) in Option.allCases.enumerated() where items()[index].isEnabled {
                try choose(items()[index])
                #expect(setting(saved()) == option)
                #expect(items().map { $0.state == .on } == Option.allCases.map { $0 == option })
                #expect(items()[index].subtitle?.isEmpty == false)
            }
        }
        try check(controller.languageItems) { $0.selectedRecognitionLanguage }
        try check(controller.chineseScriptItems) { $0.selectedChineseScriptPreference }
        try check(controller.outputItems) { $0.selectedSuccessStatusMode }
        try check(controller.engineItems) { $0.selectedTranscriptionEngine }
    }

    /// The setting is only real if it is reachable, and one that does nothing has to say so.
    @Test
    func engineChoiceIsUnderAdvancedAndSaysWhenItIsNotUsed() {
        let controller = makeController()
        #expect(controller.advancedItems().contains { $0.name == TranscriptionEngineChoice.r2t2.menuTitle })
        func macOSSpeech() -> NSMenuItem? {
            controller.advancedItems().first { $0.name == TranscriptionEngineChoice.appleSpeech.menuTitle }
        }
        #expect(macOSSpeech()?.isEnabled == TranscriptionEngineChoice.isAppleSpeechAvailable)
        guard TranscriptionEngineChoice.isAppleSpeechAvailable else { return }
        state.setRecognitionLanguage(.mixed)
        #expect(macOSSpeech()?.subtitle == "Auto uses R2T2 instead")
        state.setRecognitionLanguage(.chinese)
        #expect(macOSSpeech()?.subtitle == TranscriptionEngineChoice.appleSpeech.menuDetail)
    }

    @Test
    func overlayChoicesAreSavedAndGreyedOutWhileItIsOff() throws {
        let controller = makeController()
        func item(_ title: String) -> NSMenuItem? { controller.overlayItems().first { $0.name == title } }
        for (title, duration) in [("Success", \VoiceOverlayTiming.successDuration), ("Failure", \.failureDuration)] {
            for (index, seconds) in VoiceOverlayTiming.choices(including: 1.5).enumerated() {
                try choose(item(title)?.submenu?.items[index])
                #expect(saved().voiceOverlayTiming[keyPath: duration] == seconds)
                #expect(item(title)?.shownValue == VoiceOverlayTiming.label(for: seconds))
            }
        }
        try choose(item("Show Live Transcript"))
        #expect(!saved().showsLiveTranscript)
        try choose(item("Show Overlay"))
        #expect(!saved().showsVoiceOverlay)
        for title in ["Show Live Transcript", "Success", "Failure"] { #expect(item(title)?.isEnabled == false) }
        #expect(item("Show Overlay")?.isEnabled == true)
    }

    // MARK: - Shortcuts

    @Test
    func eachShortcutIsListedUnderItsActionAndCanBeRemoved() throws {
        let controller = makeController()
        state.addRecognitionModeShortcut(ShortcutBinding(modifier: .rightOption, pressStyle: .single))
        #expect(controller.shortcutItems().map(\.name) == [
            "Start and Stop Dictation", "Double Command", "Add Shortcut…",
            "Switch Language", "Right Option", "Add Shortcut…"
        ])
        try choose(controller.shortcutItems()[4].submenu?.items.first)
        #expect(saved().recognitionModeShortcuts.isEmpty)
        #expect(saved().dictationShortcuts.count == 1)
        try choose(controller.shortcutItems()[1].submenu?.items.first)
        #expect(saved().dictationShortcuts.isEmpty)
        #expect(controller.makeMenu().items.first { $0.name == "Start Dictation" }?.shownValue == nil)
    }

    @Test
    func recognitionLanguageCyclesInApprovedOrder() {
        #expect(DictationRecognitionLanguage.mixed.nextCycleValue == .chinese)
        #expect(DictationRecognitionLanguage.chinese.nextCycleValue == .english)
        #expect(DictationRecognitionLanguage.english.nextCycleValue == .mixed)
    }

    // MARK: - Advanced

    @Test
    func modelCanBeDeletedOnlyWhenInstalledAndIdle() {
        func delete(_ controller: MenuBarController) -> NSMenuItem? {
            controller.advancedItems().first { $0.name.hasPrefix("Delete") }
        }
        let controller = makeController()
        #expect(delete(controller)?.isEnabled == true)
        state.update(for: .recording)
        #expect(delete(controller)?.isEnabled == false)
        #expect(delete(makeController(modelInstalled: false)) == nil)
        // macOS manages its own speech assets.
        #expect(!controller.advancedItems().contains { $0.name.hasPrefix("Delete") && $0.name.contains("macOS") })
    }

    @Test
    func modelLifecycleIsShownWithoutOpeningTheLog() {
        let controller = makeController()
        func titles() -> [String] { controller.advancedItems().map(\.name) }
        func status() -> String? { controller.advancedItems().first { $0.name == "Status" }?.shownValue }
        state.setLocalModelReadiness(.preparing)
        #expect(status() == "Preparing…")
        #expect(controller.makeMenu().items.first?.name == "Preparing model…")
        state.setLocalModelReadiness(.ready)
        #expect(status() == "Ready")
        #expect(!titles().contains("Try Again"))
        state.setLocalModelReadiness(.failed("Required model is missing"))
        #expect(status() == "Failed")
        #expect(titles().contains("Required model is missing"))
        #expect(titles().contains("Try Again"))
    }
}

@MainActor
private extension NSMenuItem {
    /// An item that shows a value has the title "name, tab, value".
    var name: String { String(title.prefix { $0 != "\t" }) }
    var shownValue: String? { title.contains("\t") ? String(title.drop { $0 != "\t" }.dropFirst()) : nil }
}

@MainActor
private final class RecordingClipboard: ClipboardStoring {
    private(set) var text: String?
    func snapshot() -> ClipboardSnapshot? { nil }
    func setText(_ text: String) throws { self.text = text }
    func restore(_ snapshot: ClipboardSnapshot?) throws {}
}

@MainActor
private struct FixedMicrophonePermission: MicrophonePermissionManaging {
    let state: PermissionState
    func currentState() -> PermissionState { state }
    func requestIfNeeded() async -> PermissionState { state }
}

@MainActor
private struct FixedAccessibilityPermission: AccessibilityPermissionManaging {
    let trusted: Bool
    func isTrusted() -> Bool { trusted }
    func promptIfNeeded() {}
}

@MainActor
private struct FixedModel: LocalModelRemoving {
    let installed: Bool
    func isInstalled(_ model: DownloadedLocalModel) -> Bool { installed }
    func remove(_ model: DownloadedLocalModel) throws -> Bool { false }
}
