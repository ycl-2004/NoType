/// Presentation state is separate from dictation so feedback can outlive a completed session.
/// Inserting or copying the text takes a fraction of a second and shows as `transcribing`: a label
/// of its own only flashed.
enum VoiceOverlayStatus: CaseIterable, Equatable {
    case hidden, recording, transcribing
    case inserted, copied, cancelled, noSpeech, recordingFailed, transcriptionFailed, insertionFailed, copyFailed
    case permissionRequired

    var text: String {
        switch self {
        case .hidden: ""
        case .recording: "录音中…"
        case .transcribing: "转写中…"
        case .inserted: "已插入"
        case .copied: "已复制"
        case .cancelled: "已取消"
        case .noSpeech: "未听清"
        case .recordingFailed: "录音失败"
        case .transcriptionFailed: "转写失败"
        case .insertionFailed: "插入失败"
        case .copyFailed: "复制失败"
        case .permissionRequired: "请授权"
        }
    }

    var isFailure: Bool {
        switch self {
        case .recordingFailed, .transcriptionFailed, .insertionFailed, .copyFailed, .permissionRequired: true
        default: false
        }
    }

    var isTransient: Bool {
        switch self {
        case .hidden, .recording, .transcribing: false
        default: true
        }
    }

    static func failure(_ error: DictationError) -> Self {
        switch error {
        case .microphonePermissionRequired: .permissionRequired
        case .accessibilityPermissionRequired: .insertionFailed
        case .invalidAudioInput, .noRecordedAudio: .recordingFailed
        case .transcriptionFailed: .transcriptionFailed
        case .insertionFailed: .insertionFailed
        }
    }
}
