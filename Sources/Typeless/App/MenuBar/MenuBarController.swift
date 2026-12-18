import AppKit

@MainActor
final class MenuBarController: NSObject {
    private let appState: AppState
    private let coordinator: DictationCoordinator
    private let microphonePermissionManager: MicrophonePermissionManaging
    private let accessibilityPermissionManager: AccessibilityPermissionManaging
    private let permissionSettingsOpener: PermissionSettingsOpening
    private let localModelManager: LocalModelRemoving
    private let hotwordStore: HotwordStore
    private let clipboardStore: ClipboardStoring
    private let statusItem: NSStatusItem

    init(
        appState: AppState,
        coordinator: DictationCoordinator,
        microphonePermissionManager: MicrophonePermissionManaging = MicrophonePermissionManager(),
        accessibilityPermissionManager: AccessibilityPermissionManaging = AccessibilityPermissionManager(),
        permissionSettingsOpener: PermissionSettingsOpening = SystemSettingsOpener(),
        localModelManager: LocalModelRemoving = LocalModelManager(),
        hotwordStore: HotwordStore = .standard,
        clipboardStore: ClipboardStoring = ClipboardStore()
    ) {
        self.appState = appState
        self.coordinator = coordinator
        self.microphonePermissionManager = microphonePermissionManager
        self.accessibilityPermissionManager = accessibilityPermissionManager
        self.permissionSettingsOpener = permissionSettingsOpener
        self.localModelManager = localModelManager
        self.hotwordStore = hotwordStore
        self.clipboardStore = clipboardStore
        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()
        appState.onChange = { [weak self] in
            self?.refreshMenu()
        }
        refreshMenu()
    }

    func refreshMenu() {
        guard let button = statusItem.button else { return }
        button.image = MenuBarIconRenderer.makeImage(for: .init(
            state: appState.dictationState,
            recognitionLanguage: appState.selectedRecognitionLanguage,
            chineseScriptPreference: appState.selectedChineseScriptPreference
        )) ?? MenuBarIconRenderer.baseSymbolImage(for: appState.dictationState)
        button.imagePosition = .imageOnly
        button.toolTip = "NoType: \(appState.lastError?.userMessage ?? appState.statusText)"
        statusItem.menu = makeMenu()
    }

    // MARK: - Main menu

    /// What is used every day is on the first level with its current value; set-once things are under
    /// Overlay, Shortcuts and Advanced. No setting is more than two levels down. Only this level has
    /// icons: below it, checkmarks take that column.
    func makeMenu() -> NSMenu {
        NSMenu(items: [statusRow] + missingPermissionItems + [
            toggleItem,
            copyLastTranscriptItem,
            .separator(),
            .submenu("Language", symbol: "globe", value: appState.selectedRecognitionLanguage.menuTitle, items: languageItems()),
            .submenu("Chinese Script", symbol: "character.book.closed.zh", value: appState.selectedChineseScriptPreference.menuTitle, items: chineseScriptItems()),
            .submenu("Output", symbol: "text.cursor", value: appState.selectedSuccessStatusMode.menuTitle, items: outputItems()),
            hotwordsItem,
            .separator(),
            .submenu("Overlay", symbol: "capsule", items: overlayItems()),
            .submenu("Shortcuts", symbol: "keyboard", items: shortcutItems()),
            .submenu("Advanced", symbol: "gearshape", items: advancedItems()),
            .separator(),
            ActionMenuItem("Quit NoType", symbol: "power", keyEquivalent: "q") { NSApplication.shared.terminate(nil) }
        ])
    }

    private var statusRow: NSMenuItem {
        let (text, color): (String, NSColor) = switch (appState.dictationState, appState.localModelReadiness) {
        case (.recording, _): (appState.statusText, .systemRed)
        case (.transcribing, _), (.inserting, _): (appState.statusText, .systemBlue)
        case (.error, _): (appState.statusText, .systemOrange)
        case (.idle, .preparing): ("Preparing model…", .systemBlue)
        case (.idle, .failed): ("Speech model failed", .systemOrange)
        case (.idle, _): (appState.statusText, .systemGreen)
        }
        let item = NSMenuItem.note(text)
        item.show(image: NSImage(systemSymbolName: "circle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 9, weight: .regular).applying(.init(paletteColors: [color]))))
        item.toolTip = appState.lastError?.userMessage
        return item
    }

    /// Permissions live under Advanced once they are granted. Until then nothing else works, so a
    /// missing one is on the first level.
    private var missingPermissionItems: [NSMenuItem] {
        var items: [NSMenuItem] = []
        if !accessibilityPermissionManager.isTrusted() {
            items.append(permissionItem("Allow Accessibility Access…", symbol: "exclamationmark.triangle", destination: .accessibility))
        }
        if microphonePermissionManager.currentState() == .denied {
            items.append(permissionItem("Allow Microphone Access…", symbol: "exclamationmark.triangle", destination: .microphone))
        }
        return items
    }

    private var toggleItem: NSMenuItem {
        let isRecording = appState.dictationState == .recording
        let item = ActionMenuItem(
            isRecording ? "Stop Dictation" : "Start Dictation",
            symbol: isRecording ? "stop.fill" : "mic",
            value: appState.dictationShortcuts.first?.menuTitle
        ) { [coordinator] in
            Task { await coordinator.toggleDictation() }
        }
        item.isEnabled = appState.dictationState != .transcribing && appState.dictationState != .inserting
        return item
    }

    /// Copies without showing the words: the menu can be open while others look at the screen.
    private var copyLastTranscriptItem: NSMenuItem {
        let item = ActionMenuItem("Copy Last Transcript", symbol: "doc.on.doc") { [appState, clipboardStore] in
            guard let transcript = appState.lastTranscript else { return }
            do {
                try clipboardStore.setText(transcript)
                appState.setDebugMessage("Copied the last transcript again")
            } catch {
                appState.setDebugMessage("Could not copy the last transcript: \(error.localizedDescription)")
            }
        }
        item.isEnabled = appState.lastTranscript != nil
        return item
    }

    private var hotwordsItem: NSMenuItem {
        let item = ActionMenuItem("Hotwords…", symbol: "text.badge.star", value: "\(hotwordStore.terms().count)") { [appState, hotwordStore] in
            do {
                try hotwordStore.createFileIfMissing()
                NSWorkspace.shared.open(hotwordStore.fileURL)
                appState.setDebugMessage("Opened the hotword list")
            } catch {
                appState.setDebugMessage("Could not open the hotword list: \(error.localizedDescription)")
            }
        }
        item.toolTip = "Names and terms NoType should spell your way, one per line"
        return item
    }

    // MARK: - Choices

    private func choiceItems<Option: MenuOption>(
        selected: Option, choose: @escaping @MainActor (Option) -> Void
    ) -> [NSMenuItem] {
        Option.allCases.map { option in
            let item = ActionMenuItem(option.menuTitle) { choose(option) }
            item.subtitle = option.menuDetail
            item.state = option == selected ? .on : .off
            return item
        }
    }

    func languageItems() -> [NSMenuItem] {
        choiceItems(selected: appState.selectedRecognitionLanguage) { [appState] language in
            appState.setRecognitionLanguage(language)
            appState.setDebugMessage("Recognition language set to \(language.statusDescription)")
        }
    }

    func chineseScriptItems() -> [NSMenuItem] {
        choiceItems(selected: appState.selectedChineseScriptPreference) { [appState] preference in
            appState.setChineseScriptPreference(preference)
            appState.setDebugMessage("Chinese script set to \(preference.statusDescription)")
        }
    }

    func outputItems() -> [NSMenuItem] {
        choiceItems(selected: appState.selectedSuccessStatusMode) { [appState] mode in
            appState.setSuccessStatusMode(mode)
            appState.setDebugMessage("Output set to \(mode.menuTitle)")
        }
    }

    func engineItems() -> [NSMenuItem] {
        let items = choiceItems(selected: appState.selectedTranscriptionEngine) { [appState] (engine: TranscriptionEngineChoice) in
            appState.setTranscriptionEngine(engine)
        }
        for (engine, item) in zip(TranscriptionEngineChoice.allCases, items) where engine == .appleSpeech {
            if !TranscriptionEngineChoice.isAppleSpeechAvailable {
                // Offering macOS Speech on a system without it would be a setting that does nothing.
                item.isEnabled = false
                item.subtitle = "Needs macOS 26"
            } else if engine.resolvedEngine(for: appState.selectedRecognitionLanguage) != engine {
                // macOS Speech cannot detect the language, so Auto runs R2T2 whatever is selected.
                item.subtitle = "Auto uses R2T2 instead"
            }
        }
        return items
    }

    // MARK: - Overlay

    func overlayItems() -> [NSMenuItem] {
        let overlay = ActionMenuItem("Show Overlay") { [appState] in appState.showsVoiceOverlay.toggle() }
        overlay.state = appState.showsVoiceOverlay ? .on : .off

        let liveTranscript = ActionMenuItem("Show Live Transcript") { [appState] in appState.showsLiveTranscript.toggle() }
        liveTranscript.state = appState.showsLiveTranscript ? .on : .off

        let durations = [false, true].map { forFailure in
            let current = forFailure ? appState.voiceOverlayTiming.failureDuration : appState.voiceOverlayTiming.successDuration
            return NSMenuItem.submenu(
                forFailure ? "Failure" : "Success", value: VoiceOverlayTiming.label(for: current),
                items: VoiceOverlayTiming.choices(including: current).map { seconds in
                    let item = ActionMenuItem(VoiceOverlayTiming.label(for: seconds)) { [appState] in
                        appState.setVoiceOverlayDuration(seconds, forFailure: forFailure)
                    }
                    item.state = seconds == current ? .on : .off
                    return item
                }
            )
        }
        // Nothing below the first item shows while the overlay is off.
        for item in [liveTranscript] + durations { item.isEnabled = appState.showsVoiceOverlay }

        return [overlay, liveTranscript, .sectionHeader(title: "How Long Results Stay")] + durations
    }

    // MARK: - Shortcuts

    private enum ShortcutAction: CaseIterable {
        case dictation, recognitionMode

        var title: String {
            switch self {
            case .dictation: "Start and Stop Dictation"
            case .recognitionMode: "Switch Language"
            }
        }
    }

    func shortcutItems() -> [NSMenuItem] {
        ShortcutAction.allCases.flatMap { action in
            [NSMenuItem.sectionHeader(title: action.title)]
                + shortcuts(for: action).enumerated().map { index, shortcut in
                    .submenu(shortcut.menuTitle, items: [
                        ActionMenuItem("Remove") { [weak self] in self?.removeShortcut(at: index, from: action) }
                    ])
                }
                + [ActionMenuItem("Add Shortcut…") { [weak self] in self?.addShortcut(to: action) }]
        }
    }

    private func shortcuts(for action: ShortcutAction) -> [ShortcutBinding] {
        switch action {
        case .dictation: appState.dictationShortcuts
        case .recognitionMode: appState.recognitionModeShortcuts
        }
    }

    private func addShortcut(to action: ShortcutAction) {
        guard let shortcut = recordShortcut() else { return }
        for other in ShortcutAction.allCases where shortcuts(for: other).contains(where: { $0.conflicts(with: shortcut) }) {
            showShortcutConflict(message: "“\(other.title)” already uses that shortcut.")
            return
        }
        switch action {
        case .dictation: appState.addDictationShortcut(shortcut)
        case .recognitionMode: appState.addRecognitionModeShortcut(shortcut)
        }
        appState.setDebugMessage("\(action.title): added \(shortcut.menuTitle)")
    }

    private func removeShortcut(at index: Int, from action: ShortcutAction) {
        switch action {
        case .dictation: appState.removeDictationShortcut(at: index)
        case .recognitionMode: appState.removeRecognitionModeShortcut(at: index)
        }
        appState.setDebugMessage("\(action.title): removed a shortcut")
    }

    private func recordShortcut() -> ShortcutBinding? {
        guard let shortcut = ShortcutRecorder.record() else { return nil }
        if shortcut.isModifierOnly || shortcut.modifiers.isEmpty == false {
            return shortcut
        } else {
            let alert = NSAlert()
            alert.messageText = "Use \(shortcut.menuTitle) as a shortcut?"
            alert.informativeText = "A regular key without a modifier can interfere with typing in other apps."
            alert.alertStyle = .warning
            alert.addButton(withTitle: "Use Anyway")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() != .alertFirstButtonReturn { return nil }
        }
        return shortcut
    }

    private func showShortcutConflict(message: String) {
        let alert = NSAlert()
        alert.messageText = "Shortcut Already Used"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    // MARK: - Advanced

    func advancedItems() -> [NSMenuItem] {
        [.sectionHeader(title: "Speech Engine")] + engineItems()
            + [.sectionHeader(title: "Speech Model")] + modelItems()
            + [.sectionHeader(title: "Permissions")] + permissionItems()
            + [.sectionHeader(title: "Diagnostics")] + diagnosticsItems()
    }

    private func modelItems() -> [NSMenuItem] {
        let readiness = appState.localModelReadiness
        let status = NSMenuItem.note("Status", value: readiness.menuTitle)
        if let detail = readiness.detailText { status.subtitle = detail }
        var items = [status]

        if let reason = readiness.failureReason {
            items.append(detail(reason))
            items.append(ActionMenuItem("Try Again") { [coordinator] in
                Task { await coordinator.prepareForFirstDictation() }
            })
        }
        for model in DownloadedLocalModel.allCases where localModelManager.isInstalled(model) {
            let delete = ActionMenuItem("Delete \(model.menuTitle)…") { [weak self] in self?.delete(model) }
            delete.isEnabled = appState.dictationState == .idle
            items.append(delete)
        }
        return items
    }

    private func permissionItems() -> [NSMenuItem] {
        let accessibility = accessibilityPermissionManager.isTrusted()
        let microphone = microphonePermissionManager.currentState() == .authorized
        return [
            permissionItem("Accessibility", value: accessibility ? "Allowed" : "Needed", destination: .accessibility),
            permissionItem("Microphone", value: microphone ? "Allowed" : "Needed", destination: .microphone)
        ]
    }

    private func permissionItem(
        _ title: String, symbol: String? = nil, value: String? = nil, destination: PermissionSettingsDestination
    ) -> NSMenuItem {
        ActionMenuItem(title, symbol: symbol, value: value) { [appState, permissionSettingsOpener] in
            permissionSettingsOpener.openSettings(for: destination)
            appState.setDebugMessage("Opened \(destination == .accessibility ? "Accessibility" : "Microphone") settings")
        }
    }

    func diagnosticsItems() -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if let error = appState.lastError { items.append(detail(error.userMessage)) }
        if let message = appState.lastDebugMessage { items.append(detail(message)) }
        let log = ActionMenuItem("View Debug Log") { [appState] in
            NSWorkspace.shared.open(AppLogger.debugLogURL)
            appState.setDebugMessage("Opened debug log")
        }
        log.toolTip = AppLogger.debugLogURL.path
        return items + [log]
    }

    /// Text of any length on one short line, whole in its tooltip: a menu is as wide as its longest
    /// line.
    private func detail(_ text: String) -> NSMenuItem {
        let line = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        let limit = 36
        let item = NSMenuItem.note(line.count > limit ? "\(line.prefix(limit - 1))…" : line)
        item.toolTip = text
        return item
    }

    private func delete(_ model: DownloadedLocalModel) {
        guard appState.dictationState == .idle, localModelManager.isInstalled(model) else { return }

        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Delete \(model.menuTitle)?"
        alert.informativeText = "This removes \(model.locationDescription). macOS Speech assets are not affected."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Delete Model")
        alert.addButton(withTitle: "Cancel")

        guard alert.runModal() == .alertFirstButtonReturn else { return }

        do {
            let removed = try localModelManager.remove(model)
            guard removed else { return }
            appState.setLocalModelReadiness(.waiting)
            appState.setDebugMessage("Deleted \(model.menuTitle) from the NoType model folders")
        } catch {
            let errorAlert = NSAlert(error: error)
            errorAlert.messageText = "Could not delete \(model.menuTitle)"
            errorAlert.informativeText = "The model files were left in place."
            errorAlert.runModal()
        }
    }
}
