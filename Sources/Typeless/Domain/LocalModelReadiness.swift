enum LocalModelReadiness: Equatable {
    case waiting
    case preparing
    case ready
    case failed(String)

    var menuTitle: String {
        switch self {
        case .waiting:
            "Waiting"
        case .preparing:
            "Preparing…"
        case .ready:
            "Ready"
        case .failed:
            "Failed"
        }
    }

    var detailText: String? {
        switch self {
        case .waiting:
            "Loads when it is needed"
        case .preparing:
            "The first setup takes a few minutes"
        case .ready:
            nil
        case .failed:
            "Try again, or view the debug log"
        }
    }

    var failureReason: String? {
        guard case let .failed(reason) = self else { return nil }
        return reason
    }
}
