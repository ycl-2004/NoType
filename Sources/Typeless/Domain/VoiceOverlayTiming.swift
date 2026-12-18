import Foundation

struct VoiceOverlayTiming: Equatable {
    static let defaultDuration = 1.5
    static let maximumDuration = 5.0
    let successDuration: Double
    let failureDuration: Double

    init(successDuration: Double = defaultDuration, failureDuration: Double = defaultDuration) {
        self.successDuration = Self.clamp(successDuration)
        self.failureDuration = Self.clamp(failureDuration)
    }

    func duration(for status: VoiceOverlayStatus) -> Double? {
        guard status.isTransient else { return nil }
        return status.isFailure ? failureDuration : successDuration
    }

    /// The durations the menu offers, with `current` among them when it was saved as something else.
    static func choices(including current: Double) -> [Double] {
        let offered = [0, 0.5, 1, 1.5, 2, 3, maximumDuration]
        return offered.contains(current) ? offered : (offered + [current]).sorted()
    }

    static func label(for seconds: Double) -> String {
        if seconds == 0 { return "Hidden" }
        let number = String(format: "%g", locale: Locale(identifier: "en_US_POSIX"), seconds)
        return seconds == 1 ? "\(number) second" : "\(number) seconds"
    }

    private static func clamp(_ value: Double) -> Double {
        value.isFinite ? min(maximumDuration, max(0, value)) : defaultDuration
    }
}
