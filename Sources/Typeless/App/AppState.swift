import Foundation

@MainActor
final class AppState: ObservableObject {
    private enum DefaultsKey {
        static let recognitionLanguage = "recognitionLanguage"
        static let chineseScriptPreference = "chineseScriptPreference"
        static let successStatusMode = "successStatusMode"
        static let transcriptionEngine = "transcriptionEngine"
        static let dictationShortcuts = "dictationShortcuts"
        static let recognitionModeShortcuts = "recognitionModeShortcuts"
        static let showsVoiceOverlay = "showsVoiceOverlay"
        static let showsLiveTranscript = "showsLiveTranscript"
        static let overlaySuccessDuration = "overlaySuccessDuration"
        static let overlayFailureDuration = "overlayFailureDuration"
        static let shadowsPauseDecoding = "shadowsPauseDecoding"
    }

    private let userDefaults: UserDefaults

    @Published var dictationState: DictationState = .idle
    @Published var lastError: DictationError?
    @Published var statusText = "Idle"
    @Published var lastTranscriptPreview: String?
    @Published var lastDebugMessage: String?
    @Published private(set) var voiceOverlayStatus: VoiceOverlayStatus = .hidden
    @Published private(set) var voiceAudioLevels: [Double] = Array(repeating: 0, count: 5)
    @Published private(set) var voiceOverlayTiming: VoiceOverlayTiming {
        didSet {
            userDefaults.set(voiceOverlayTiming.successDuration, forKey: DefaultsKey.overlaySuccessDuration)
            userDefaults.set(voiceOverlayTiming.failureDuration, forKey: DefaultsKey.overlayFailureDuration)
            onChange?()
        }
    }
    @Published var showsVoiceOverlay: Bool {
        didSet {
            userDefaults.set(showsVoiceOverlay, forKey: DefaultsKey.showsVoiceOverlay)
            onChange?()
        }
    }
    @Published var showsLiveTranscript: Bool {
        didSet {
            userDefaults.set(showsLiveTranscript, forKey: DefaultsKey.showsLiveTranscript)
            onChange?()
        }
    }
    @Published private(set) var liveTranscriptPreview: String?
    @Published private(set) var localModelReadiness: LocalModelReadiness = .waiting
    @Published var selectedRecognitionLanguage: DictationRecognitionLanguage {
        didSet {
            userDefaults.set(selectedRecognitionLanguage.rawValue, forKey: DefaultsKey.recognitionLanguage)
            onChange?()
        }
    }
    @Published var selectedChineseScriptPreference: ChineseScriptPreference {
        didSet {
            userDefaults.set(selectedChineseScriptPreference.rawValue, forKey: DefaultsKey.chineseScriptPreference)
            onChange?()
        }
    }
    @Published var selectedTranscriptionEngine: TranscriptionEngineChoice {
        didSet {
            userDefaults.set(selectedTranscriptionEngine.rawValue, forKey: DefaultsKey.transcriptionEngine)
            onChange?()
        }
    }
    @Published var selectedSuccessStatusMode: DictationSuccessStatusMode {
        didSet {
            userDefaults.set(selectedSuccessStatusMode.rawValue, forKey: DefaultsKey.successStatusMode)
            onChange?()
        }
    }
    @Published var dictationShortcuts: [ShortcutBinding] {
        didSet {
            saveShortcuts(dictationShortcuts, key: DefaultsKey.dictationShortcuts)
            onChange?()
        }
    }
    @Published var recognitionModeShortcuts: [ShortcutBinding] {
        didSet {
            saveShortcuts(recognitionModeShortcuts, key: DefaultsKey.recognitionModeShortcuts)
            onChange?()
        }
    }
    var onChange: (() -> Void)?

    /// A developer switch with no menu item, off unless set from a terminal:
    /// `defaults write local.yichenlin.noType shadowsPauseDecoding -bool YES`. After each dictation
    /// its recording is decoded a second time to measure decoding at pauses (ADR-015). Read per
    /// dictation, so it applies without a restart.
    var shadowsPauseDecoding: Bool { userDefaults.bool(forKey: DefaultsKey.shadowsPauseDecoding) }

    init(userDefaults: UserDefaults = .standard) {
        self.userDefaults = userDefaults
        showsVoiceOverlay = userDefaults.object(forKey: DefaultsKey.showsVoiceOverlay) as? Bool ?? true
        showsLiveTranscript = userDefaults.object(forKey: DefaultsKey.showsLiveTranscript) as? Bool ?? true
        liveTranscriptPreview = nil
        voiceOverlayTiming = VoiceOverlayTiming(
            successDuration: userDefaults.object(forKey: DefaultsKey.overlaySuccessDuration) as? Double
                ?? VoiceOverlayTiming.defaultDuration,
            failureDuration: userDefaults.object(forKey: DefaultsKey.overlayFailureDuration) as? Double
                ?? VoiceOverlayTiming.defaultDuration
        )
        let savedValue = userDefaults.string(forKey: DefaultsKey.recognitionLanguage)
        selectedRecognitionLanguage = DictationRecognitionLanguage(rawValue: savedValue ?? "") ?? .mixed
        let savedChineseScriptPreference = userDefaults.string(forKey: DefaultsKey.chineseScriptPreference)
        selectedChineseScriptPreference = ChineseScriptPreference(rawValue: savedChineseScriptPreference ?? "") ?? .followModel
        selectedTranscriptionEngine = Self.loadTranscriptionEngine(from: userDefaults)
        let savedSuccessStatus = userDefaults.string(forKey: DefaultsKey.successStatusMode)
        selectedSuccessStatusMode = DictationSuccessStatusMode(rawValue: savedSuccessStatus ?? "") ?? .both
        dictationShortcuts = Self.loadShortcuts(from: userDefaults, key: DefaultsKey.dictationShortcuts)
            ?? [ShortcutBinding(modifier: .command, pressStyle: .double)]
        // Recognition mode shortcuts are optional. The old fixed shortcut is intentionally not
        // migrated because it is being removed from the client-facing configuration.
        recognitionModeShortcuts = Self.loadShortcuts(from: userDefaults, key: DefaultsKey.recognitionModeShortcuts) ?? []
    }

    func update(for state: DictationState) {
        dictationState = state
        if state != .recording { resetVoiceAudioLevels() }
        if state != .recording { liveTranscriptPreview = nil }
        voiceOverlayStatus = switch state {
        case .idle: .hidden
        case .recording: .recording
        case .transcribing: .transcribing
        case .inserting: selectedSuccessStatusMode == .transcriptCopied ? .copying : .inserting
        case let .error(error): .failure(error)
        }
        statusText = switch state {
        case .idle:
            "Idle"
        case .recording:
            "Recording..."
        case .transcribing:
            "Transcribing..."
        case .inserting:
            "Inserting text..."
        case let .error(error):
            error.userMessage
        }
        onChange?()
    }

    func setError(_ error: DictationError) {
        lastError = error
        update(for: .error(error))
    }

    func setVoiceOverlayStatus(_ status: VoiceOverlayStatus) {
        voiceOverlayStatus = status
    }

    func setVoiceOverlayDuration(_ seconds: Double, forFailure: Bool) {
        voiceOverlayTiming = VoiceOverlayTiming(
            successDuration: forFailure ? voiceOverlayTiming.successDuration : seconds,
            failureDuration: forFailure ? seconds : voiceOverlayTiming.failureDuration
        )
    }

    // Meter updates intentionally bypass onChange: rebuilding the entire menu at 20 Hz
    // would waste work and could disrupt an open menu.
    func appendVoiceAudioLevel(_ level: Double) {
        guard dictationState == .recording, showsVoiceOverlay else { return }
        let normalized = level.isFinite ? min(1, max(0, level)) : 0
        voiceAudioLevels = Array(voiceAudioLevels.dropFirst()) + [normalized]
    }

    func resetVoiceAudioLevels() {
        guard voiceAudioLevels.contains(where: { $0 != 0 }) else { return }
        voiceAudioLevels = Array(repeating: 0, count: 5)
    }

    func setTranscriptPreview(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        lastTranscriptPreview = trimmed.isEmpty ? nil : String(trimmed.prefix(120))
        onChange?()
    }

    func setLiveTranscript(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Keep the newest words: the overlay shows the end of what is being said.
        liveTranscriptPreview = trimmed.isEmpty ? nil : String(trimmed.suffix(240))
    }

    func setDebugMessage(_ message: String) {
        lastDebugMessage = message
        onChange?()
    }

    func setLocalModelReadiness(_ readiness: LocalModelReadiness) {
        guard localModelReadiness != readiness else { return }
        localModelReadiness = readiness
        onChange?()
    }

    func setRecognitionLanguage(_ language: DictationRecognitionLanguage) {
        guard selectedRecognitionLanguage != language else { return }
        selectedRecognitionLanguage = language
    }

    func setChineseScriptPreference(_ preference: ChineseScriptPreference) {
        guard selectedChineseScriptPreference != preference else { return }
        selectedChineseScriptPreference = preference
    }

    func setTranscriptionEngine(_ engine: TranscriptionEngineChoice) {
        guard selectedTranscriptionEngine != engine else { return }
        selectedTranscriptionEngine = engine
    }

    func setSuccessStatusMode(_ mode: DictationSuccessStatusMode) {
        guard selectedSuccessStatusMode != mode else { return }
        selectedSuccessStatusMode = mode
    }

    func addDictationShortcut(_ shortcut: ShortcutBinding) {
        guard dictationShortcuts.contains(where: { $0.conflicts(with: shortcut) }) == false else { return }
        dictationShortcuts.append(shortcut)
    }

    func removeDictationShortcut(at index: Int) {
        guard dictationShortcuts.indices.contains(index) else { return }
        dictationShortcuts.remove(at: index)
    }

    func disableDictationShortcuts() {
        dictationShortcuts = []
    }

    func addRecognitionModeShortcut(_ shortcut: ShortcutBinding) {
        guard recognitionModeShortcuts.contains(where: { $0.conflicts(with: shortcut) }) == false else { return }
        recognitionModeShortcuts.append(shortcut)
    }

    func removeRecognitionModeShortcut(at index: Int) {
        guard recognitionModeShortcuts.indices.contains(index) else { return }
        recognitionModeShortcuts.remove(at: index)
    }

    func disableRecognitionModeShortcuts() {
        recognitionModeShortcuts = []
    }

    var dictationShortcutMenuTitle: String {
        shortcutMenuTitle(for: dictationShortcuts)
    }

    var recognitionModeShortcutMenuTitle: String {
        shortcutMenuTitle(for: recognitionModeShortcuts)
    }

    /// A saved preference for macOS Speech is ignored on a Mac that cannot run it, so moving a
    /// settings file to an older system degrades to R2T2 instead of failing. Preferences for
    /// removed engines also load as R2T2, so existing installs keep a working local engine.
    private static func loadTranscriptionEngine(from userDefaults: UserDefaults) -> TranscriptionEngineChoice {
        guard let rawValue = userDefaults.string(forKey: DefaultsKey.transcriptionEngine),
              let saved = TranscriptionEngineChoice.savedChoice(rawValue: rawValue) else {
            return .defaultChoice
        }

        if saved == .appleSpeech, TranscriptionEngineChoice.isAppleSpeechAvailable == false {
            return .r2t2
        }
        return saved
    }

    private static func loadShortcuts(from userDefaults: UserDefaults, key: String) -> [ShortcutBinding]? {
        guard let data = userDefaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode([ShortcutBinding].self, from: data)
    }

    private func saveShortcuts(_ shortcuts: [ShortcutBinding], key: String) {
        guard let data = try? JSONEncoder().encode(shortcuts) else { return }
        userDefaults.set(data, forKey: key)
    }

    private func shortcutMenuTitle(for shortcuts: [ShortcutBinding]) -> String {
        switch shortcuts.count {
        case 0:
            "Off"
        case 1:
            shortcuts[0].menuTitle
        default:
            "\(shortcuts.count) Shortcuts"
        }
    }
}
