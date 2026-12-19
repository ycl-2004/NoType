import Foundation

/// Splits a long recording into segments an utterance-level recognizer can actually decode.
///
/// Measured on R2T2 on 2026-12-20 with 63 minutes of natural conversation: a 16 s limit makes more
/// errors (10.15% against 9.62%), and 32 s and 40 s make no fewer, while they leave more audio to
/// decode after stop (known issue 12). The smaller model of the same family failed badly on
/// recordings much longer than that: at 63 s it lost 65% of the text (ADR-008).
enum AudioChunker {
    /// Recordings at or under this are decoded whole.
    static let singleDecodeLimit: TimeInterval = 24

    /// The longest segment handed to the recognizer once splitting starts.
    static let maximumChunkDuration: TimeInterval = 24

    /// A split is only looked for after this much of a chunk has been filled. Without a floor, the
    /// first pause in a sentence would end the chunk and produce many tiny segments.
    static let earliestSplitFraction = 0.6

    /// Where a chunk has no pause, the cut goes into its quietest stretch of this many frames: 0.3 s,
    /// the shortest gap that still leaves a whole quiet frame on each side of the cut.
    static let quietestStretchFrames = 3

    /// Sample ranges to decode, in order. A recording short enough to decode whole returns one range.
    ///
    /// `levels` holds each frame's level in decibels below full scale, as `RoomNoiseGate` reads them.
    ///
    /// Splits land in the middle of the longest pause available, so a cut falls between words rather
    /// than through one. A pause is told from speech by the chunk's own room noise: a fixed level
    /// that ordinary speech stays under takes the whole chunk for one pause and cuts mid-word. When
    /// there is no pause, or the room cannot be told from speech, the cut goes into the quietest
    /// moment there is. It is always made: not cutting loses everything past the model's usable range.
    static func chunkRanges(
        levels: [Int],
        totalSamples: Int,
        samplesPerFrame: Int,
        sampleRate: Int
    ) -> [Range<Int>] {
        guard samplesPerFrame > 0, sampleRate > 0, totalSamples > 0 else { return [] }

        let singleDecodeSamples = Int(singleDecodeLimit * Double(sampleRate))
        guard totalSamples > singleDecodeSamples else { return [0..<totalSamples] }

        let maximumChunkSamples = Int(maximumChunkDuration * Double(sampleRate))
        let earliestOffset = Int(Double(maximumChunkSamples) * earliestSplitFraction)

        var ranges: [Range<Int>] = []
        var start = 0

        while start < totalSamples {
            // A tail that already fits is kept whole rather than cut to make an even split.
            if totalSamples - start <= singleDecodeSamples {
                ranges.append(start..<totalSamples)
                break
            }

            let hardEnd = min(start + maximumChunkSamples, totalSamples)
            let end = quietestSplit(
                levels: levels,
                chunkStart: start,
                searchStart: start + earliestOffset,
                searchEnd: hardEnd,
                samplesPerFrame: samplesPerFrame
            ) ?? hardEnd

            // Guard against a split that fails to advance, which would loop forever.
            guard end > start else {
                ranges.append(start..<totalSamples)
                break
            }

            ranges.append(start..<end)
            start = end
        }

        return ranges
    }

    /// The midpoint of the longest pause inside the search window, or of its quietest stretch when
    /// it holds no pause. `nil` when the window is too short to hold a stretch.
    private static func quietestSplit(
        levels: [Int],
        chunkStart: Int,
        searchStart: Int,
        searchEnd: Int,
        samplesPerFrame: Int
    ) -> Int? {
        let firstFrame = max(0, searchStart / samplesPerFrame)
        let lastFrame = min(levels.count, searchEnd / samplesPerFrame)
        guard firstFrame < lastFrame else { return nil }

        var gate = RoomNoiseGate()
        for level in levels[(chunkStart / samplesPerFrame)..<lastFrame] { gate.hear(level) }

        let window = firstFrame..<lastFrame
        guard let stretch = longestPause(in: window, levels: levels, gate: gate)
            ?? quietestStretch(in: window, levels: levels) else { return nil }

        return (stretch.lowerBound + stretch.count / 2) * samplesPerFrame
    }

    private static func longestPause(in window: Range<Int>, levels: [Int], gate: RoomNoiseGate) -> Range<Int>? {
        var longest: Range<Int>?
        var start = window.lowerBound
        for frame in window {
            if gate.isSpeech(levels[frame]) {
                start = frame + 1
            } else if frame + 1 - start > (longest?.count ?? 0) {
                longest = start..<(frame + 1)
            }
        }
        return longest
    }

    /// Stretches are compared by their loudest frame, then by the sum of their levels. The latest
    /// of equals wins, which leaves the least audio for the next chunk.
    private static func quietestStretch(in window: Range<Int>, levels: [Int]) -> Range<Int>? {
        guard window.count >= quietestStretchFrames else { return nil }
        return (window.lowerBound...(window.upperBound - quietestStretchFrames))
            .reversed()
            .map { $0..<($0 + quietestStretchFrames) }
            .max { left, right in
                let (a, b) = (levels[left], levels[right])
                return (a.min() ?? 0, a.reduce(0, +)) < (b.min() ?? 0, b.reduce(0, +))
            }
    }
}
