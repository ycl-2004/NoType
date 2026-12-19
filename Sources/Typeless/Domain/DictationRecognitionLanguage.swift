import Foundation

enum DictationRecognitionLanguage: String, MenuOption {
    case mixed
    case english
    case chinese

    /// The mode until one is chosen, from the Mac's preferred languages in order.
    ///
    /// 中文优先 makes fewer errors on Chinese with English words, but it can translate whole English
    /// sentences into Chinese, so it is only the start for someone who reads Chinese first (ADR-024).
    static func initial(preferredLanguages: [String]) -> DictationRecognitionLanguage {
        let first = preferredLanguages.first.map { Locale(identifier: $0).language.languageCode }
        return first == .chinese ? .chinese : .mixed
    }

    var menuTitle: String {
        switch self {
        case .mixed:
            "Auto (中英混说)"
        case .english:
            "English"
        case .chinese:
            "中文优先"
        }
    }

    var menuDetail: String {
        switch self {
        case .mixed:
            "Detects the language as you speak"
        case .english:
            "For speech mostly in English"
        case .chinese:
            "Chinese with English words, not sentences"
        }
    }

    var statusDescription: String {
        switch self {
        case .mixed:
            "Auto mixed"
        case .english:
            "English-first"
        case .chinese:
            "Chinese-first"
        }
    }

    var menuBarMarker: String {
        switch self {
        case .mixed:
            "A"
        case .english:
            "EN"
        case .chinese:
            "中"
        }
    }

    var nextCycleValue: DictationRecognitionLanguage {
        switch self {
        case .mixed:
            .chinese
        case .chinese:
            .english
        case .english:
            .mixed
        }
    }
}
