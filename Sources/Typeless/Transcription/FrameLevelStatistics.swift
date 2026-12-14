import Foundation

/// How loud a whole dictation was, one `AudioEnergyVAD` frame at a time, for the debug log.
///
/// `AudioEnergyVAD` compares every frame with one fixed threshold. Whether that threshold lies
/// between room noise and speech depends on the microphone and its input volume, and these numbers
/// show where it lies in a real dictation. With the level of every frame, any other way of finding
/// pauses can be tried against real dictations without keeping their audio. The numbers describe
/// loudness only, never what was said.
struct FrameLevelStatistics {
    /// Frames at each end reported on their own: 0.3 s, where the key clicks of the start and stop
    /// shortcuts land.
    private static let edgeFrames = 3

    private let vad = AudioEnergyVAD()
    private var levels: [Float] = []
    private var incompleteFrame: [Float] = []

    mutating func append(_ samples: [Float]) {
        incompleteFrame.append(contentsOf: samples)
        let length = vad.frameLengthSamples
        var start = 0
        while start + length <= incompleteFrame.count {
            levels.append(vad.level(of: incompleteFrame[start..<start + length]))
            start += length
        }
        incompleteFrame.removeFirst(start)
    }

    /// One log line, or `nil` before the first complete frame. `voiced` is the share of frames
    /// over the threshold.
    var summary: String? {
        guard levels.isEmpty == false else { return nil }
        let sorted = levels.sorted()
        func percentile(_ fraction: Double) -> Float {
            sorted[Int((Double(sorted.count - 1) * fraction).rounded())]
        }
        func text(_ level: Float) -> String { String(format: "%.4f", Double(level)) }
        let voiced = levels.count(where: { $0 > vad.energyThreshold }) * 100 / levels.count
        return "frames=\(levels.count) min=\(text(sorted[0])) p10=\(text(percentile(0.1))) " +
            "p25=\(text(percentile(0.25))) p50=\(text(percentile(0.5))) p75=\(text(percentile(0.75))) " +
            "p90=\(text(percentile(0.9))) max=\(text(sorted[sorted.count - 1])) voiced=\(voiced)% " +
            "head=\(text(levels.prefix(Self.edgeFrames).max() ?? 0)) " +
            "tail=\(text(levels.suffix(Self.edgeFrames).max() ?? 0))"
    }

    /// Every frame's level in order, two digits a frame: how many dB it is below full scale, with
    /// 99 for anything quieter. `nil` before the first complete frame.
    var envelope: String? {
        guard levels.isEmpty == false else { return nil }
        return levels.map { level in
            let attenuation = level > 0 ? (-20 * log10(Double(level))).rounded() : 99
            return String(format: "%02d", Int(min(99, max(0, attenuation))))
        }.joined()
    }
}
