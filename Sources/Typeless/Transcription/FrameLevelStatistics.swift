import Foundation

/// How loud a whole dictation was, one frame at a time, for the debug log.
///
/// With the level of every frame, any way of finding pauses can be tried against real dictations
/// without keeping their audio: `RoomNoiseGate` reads the same whole decibels the envelope holds.
/// The numbers describe loudness only, never what was said.
struct FrameLevelStatistics {
    /// Frames at each end reported on their own: 0.3 s, where the key clicks of the start and stop
    /// shortcuts land.
    private static let edgeFrames = 3

    /// Only for comparing recordings with each other. Ordinary speech on the built-in microphone can
    /// stay under it, so nothing decides from it what is speech.
    private static let loud: Float = 0.02

    private var meter = AudioFrameMeter()
    private var levels: [Float] = []

    mutating func append(_ samples: [Float]) {
        meter.append(samples) { levels.append($0) }
    }

    /// One log line, or `nil` before the first complete frame. `voiced` is the share of frames
    /// over `loud`.
    var summary: String? {
        guard levels.isEmpty == false else { return nil }
        let sorted = levels.sorted()
        func percentile(_ fraction: Double) -> Float {
            sorted[Int((Double(sorted.count - 1) * fraction).rounded())]
        }
        func text(_ level: Float) -> String { String(format: "%.4f", Double(level)) }
        let voiced = levels.count(where: { $0 > Self.loud }) * 100 / levels.count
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
        return levels.map { String(format: "%02d", RoomNoiseGate.decibelsBelowFullScale($0)) }.joined()
    }
}
