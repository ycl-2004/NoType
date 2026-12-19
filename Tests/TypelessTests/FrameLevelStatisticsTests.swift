import Testing
@testable import Typeless

struct FrameLevelStatisticsTests {
    private static let frame = AudioFrameLevels().frameLengthSamples

    @Test
    func unevenBuffersMeasureEachWholeFrameOnce() {
        let signal = (0..<(9 * Self.frame + 17)).map { Float($0 % 97) / 100 }
        let frames = AudioFrameLevels()
        let reference = (0..<9).map { frames.level(of: signal[$0 * Self.frame..<($0 + 1) * Self.frame]) }
        for strideLength in [317, 1_600, 3_427, signal.count] {
            var meter = AudioFrameMeter()
            var measured: [Float] = []
            for start in stride(from: 0, to: signal.count, by: strideLength) {
                meter.append(Array(signal[start...].prefix(strideLength))) { measured.append($0) }
            }
            #expect(measured == reference)
        }
    }

    @Test
    func thereIsNothingToReportBeforeACompleteFrame() {
        var levels = FrameLevelStatistics()
        levels.append([Float](repeating: 0.1, count: Self.frame - 1))
        #expect(levels.summary == nil)
        #expect(levels.envelope == nil)
    }

    @Test
    func framesAreMeasuredAcrossChunkBoundaries() {
        // Three loud frames, four quiet ones and three silent ones, fed as 20 ms chunks the way
        // the microphone delivers them. The half frame at the end is not a frame yet.
        let audio = [Float](repeating: 0.1, count: 3 * Self.frame)
            + [Float](repeating: 0.01, count: 4 * Self.frame)
            + [Float](repeating: 0, count: 3 * Self.frame + Self.frame / 2)
        var levels = FrameLevelStatistics()
        for start in stride(from: 0, to: audio.count, by: 320) {
            levels.append(Array(audio[start..<min(start + 320, audio.count)]))
        }
        #expect(levels.summary == "frames=10 min=0.0000 p10=0.0000 p25=0.0000 p50=0.0100 p75=0.1000 "
            + "p90=0.1000 max=0.1000 voiced=30% head=0.1000 tail=0.0000")
        // 0.1 is 20 dB below full scale and 0.01 is 40 dB below; silence is off the scale.
        #expect(levels.envelope == "202020" + "40404040" + "999999")
    }

    @Test
    func theEnvelopeStaysTwoDigitsAFrameAtBothEndsOfTheScale() {
        var levels = FrameLevelStatistics()
        levels.append([Float](repeating: 1, count: Self.frame))
        levels.append([Float](repeating: 0.000_001, count: Self.frame))
        #expect(levels.envelope == "0099")
    }
}
