import Foundation

enum ChineseScriptPreference: String, MenuOption {
    case followModel
    case simplified
    case traditional

    var menuTitle: String {
        switch self {
        case .followModel:
            "As Recognized"
        case .simplified:
            "简体"
        case .traditional:
            "繁體"
        }
    }

    var menuDetail: String {
        switch self {
        case .followModel:
            "Whatever the model writes"
        case .simplified:
            "Always Simplified"
        case .traditional:
            "Always Traditional"
        }
    }

    var statusDescription: String {
        switch self {
        case .followModel:
            "Follow model"
        case .simplified:
            "Simplified Chinese"
        case .traditional:
            "Traditional Chinese"
        }
    }

    var menuBarMarker: String {
        switch self {
        case .followModel:
            ""
        case .simplified:
            "简"
        case .traditional:
            "繁"
        }
    }

    func shouldShowMenuBarMarker(for language: DictationRecognitionLanguage) -> Bool {
        guard self != .followModel else {
            return false
        }

        switch language {
        case .mixed, .chinese:
            return true
        case .english:
            return false
        }
    }
}
