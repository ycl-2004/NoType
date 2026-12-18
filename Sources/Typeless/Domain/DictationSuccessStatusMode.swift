import Foundation

/// Where a finished transcript goes.
enum DictationSuccessStatusMode: String, MenuOption {
    case both
    case transcriptInserted
    case transcriptCopied

    var menuTitle: String {
        switch self {
        case .both:
            "Insert + Copy"
        case .transcriptInserted:
            "Insert Only"
        case .transcriptCopied:
            "Copy Only"
        }
    }

    var menuDetail: String {
        switch self {
        case .both:
            "At the cursor, and on the clipboard"
        case .transcriptInserted:
            "Uses the clipboard only if it has to"
        case .transcriptCopied:
            "You paste it yourself"
        }
    }

    var statusText: String {
        switch self {
        case .both:
            "Inserted and copied"
        case .transcriptInserted:
            "Inserted"
        case .transcriptCopied:
            "Copied"
        }
    }
}
