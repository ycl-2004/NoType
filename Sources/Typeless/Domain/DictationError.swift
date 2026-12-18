import Foundation

enum DictationError: Error, Equatable {
    case microphonePermissionRequired
    case accessibilityPermissionRequired
    case noRecordedAudio
    case invalidAudioInput
    case transcriptionFailed(String)
    case insertionFailed(String)
}

extension DictationError {
    /// What the menu's status line says. `userMessage` can carry a reason of any length, and the
    /// menu is as wide as its longest line.
    var statusText: String {
        switch self {
        case .microphonePermissionRequired:
            "Needs microphone"
        case .accessibilityPermissionRequired:
            "Needs accessibility"
        case .noRecordedAudio:
            "No audio captured"
        case .invalidAudioInput:
            "No audio input"
        case .transcriptionFailed:
            "Transcription failed"
        case .insertionFailed:
            "Insertion failed"
        }
    }

    var userMessage: String {
        switch self {
        case .microphonePermissionRequired:
            "Microphone permission required"
        case .accessibilityPermissionRequired:
            "Accessibility permission required"
        case .noRecordedAudio:
            "No audio captured"
        case .invalidAudioInput:
            "Audio input unavailable"
        case let .transcriptionFailed(message):
            "Transcription failed: \(message)"
        case let .insertionFailed(message):
            "Insertion failed: \(message)"
        }
    }
}
