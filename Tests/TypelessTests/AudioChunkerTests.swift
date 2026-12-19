import Testing
@testable import Typeless

struct AudioChunkerTests {
    private let sampleRate = 16_000
    private let samplesPerFrame = 1_600

    /// Decibels below full scale, as logged dictations on the built-in microphone have them. The
    /// speech is quieter than `AudioEnergyVAD`'s fixed threshold, which is 34 on this scale.
    private let speech = 45
    private let room = 65

    /// Frames of 100ms each, built from a compact description of speech and silence in seconds.
    private func levels(_ pattern: [(speech: Bool, seconds: Double)]) -> [Int] {
        pattern.flatMap { segment in
            [Int](repeating: segment.speech ? speech : room, count: Int(segment.seconds * 10))
        }
    }

    private func samples(seconds: Double) -> Int {
        Int(seconds * Double(sampleRate))
    }

    private func ranges(_ levels: [Int], seconds: Double) -> [Range<Int>] {
        AudioChunker.chunkRanges(
            levels: levels,
            totalSamples: samples(seconds: seconds),
            samplesPerFrame: samplesPerFrame,
            sampleRate: sampleRate
        )
    }

    @Test
    func aRecordingShortEnoughToDecodeWholeIsNotSplit() {
        // The common case. Splitting here would cost a second decode for no reason.
        let levels = levels([(true, 10)])
        let result = ranges(levels, seconds: 10)

        #expect(result.count == 1)
        #expect(result.first == 0..<samples(seconds: 10))
    }

    @Test
    func aRecordingAtTheSingleDecodeLimitIsStillNotSplit() {
        let limit = AudioChunker.singleDecodeLimit
        let levels = levels([(true, limit)])

        #expect(ranges(levels, seconds: limit).count == 1)
    }

    @Test
    func aLongRecordingIsSplitAtItsPause() {
        // Speech, a clear pause, then more speech. The cut belongs inside the pause.
        let levels = levels([(true, 20), (false, 4), (true, 20)])
        let result = ranges(levels, seconds: 44)

        #expect(result.count == 2)

        let cut = result[0].upperBound
        #expect(cut > samples(seconds: 20))
        #expect(cut < samples(seconds: 24))
        // No audio is dropped or decoded twice.
        #expect(result[0].lowerBound == 0)
        #expect(result[1].lowerBound == cut)
        #expect(result[1].upperBound == samples(seconds: 44))
    }

    @Test
    func theLongestPauseIsFoundWhereverItLies() {
        // Two pauses in reach of the cut. The window's own midpoint, 19.2 s, is speech.
        let levels = levels([(true, 15.5), (false, 0.4), (true, 5.1), (false, 0.8), (true, 10)])
        let result = ranges(levels, seconds: 31.8)

        #expect(result.map(\.upperBound) == [samples(seconds: 21.4), samples(seconds: 31.8)])
    }

    @Test
    func withoutAPauseTheCutGoesIntoTheQuietestMoment() {
        // Too little contrast to tell the room from speech, as in a noisy place: only a 0.3 s dip.
        var levels = levels([(true, 40)])
        levels.replaceSubrange(170..<173, with: [52, 54, 52])
        // A single quieter frame, such as the closure before a consonant, is not a gap.
        levels[200] = 58

        #expect(ranges(levels, seconds: 40).first?.upperBound == samples(seconds: 17.1))
    }

    @Test
    func everySegmentStaysInsideTheModelsUsableRange() {
        // Five minutes, the app's recording cap, with pauses scattered through it.
        let pattern = (0..<10).flatMap { _ in [(true, 25.0), (false, 5.0)] }
        let levels = levels(pattern)
        let result = ranges(levels, seconds: 300)

        #expect(result.count > 1)
        for range in result {
            let seconds = Double(range.count) / Double(sampleRate)
            #expect(seconds <= AudioChunker.maximumChunkDuration + 0.001)
        }
    }

    @Test
    func continuousSpeechWithNoPauseIsStillCutRatherThanTruncated() {
        // Nothing to split on. A hard cut loses a word boundary; not cutting loses the whole tail.
        let levels = levels([(true, 90)])
        let result = ranges(levels, seconds: 90)

        #expect(result.count > 1)
        #expect(result.first?.lowerBound == 0)
        #expect(result.last?.upperBound == samples(seconds: 90))
    }

    @Test
    func chunksCoverTheRecordingExactlyWithoutGapsOrOverlap() {
        let levels = levels([(true, 30), (false, 3), (true, 30), (false, 2), (true, 25)])
        let result = ranges(levels, seconds: 90)

        #expect(result.first?.lowerBound == 0)
        #expect(result.last?.upperBound == samples(seconds: 90))
        for (earlier, later) in zip(result, result.dropFirst()) {
            #expect(earlier.upperBound == later.lowerBound)
        }
    }

    @Test
    func aTailThatAlreadyFitsIsKeptWholeInsteadOfBeingCutAgain() {
        let levels = levels([(true, 20), (false, 4), (true, 6)])
        let result = ranges(levels, seconds: 30)

        #expect(result.count == 2)
        let tailSeconds = Double(result[1].count) / Double(sampleRate)
        #expect(tailSeconds <= AudioChunker.singleDecodeLimit)
    }

    @Test
    func degenerateInputReturnsNoWorkRatherThanCrashing() {
        #expect(AudioChunker.chunkRanges(
            levels: [], totalSamples: 0, samplesPerFrame: samplesPerFrame, sampleRate: sampleRate
        ).isEmpty)
        #expect(AudioChunker.chunkRanges(
            levels: [speech], totalSamples: 100, samplesPerFrame: 0, sampleRate: sampleRate
        ).isEmpty)
    }
}
