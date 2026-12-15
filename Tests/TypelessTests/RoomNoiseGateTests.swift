import Testing
@testable import Typeless

/// Levels are decibels below full scale: 38 is ordinary speech on the built-in microphone, 62 a
/// quiet room, as logged on 2026-12-14 and 12-15 (ADR-015).
struct RoomNoiseGateTests {
    private static func gate(hearing levels: [Int]) -> RoomNoiseGate {
        var gate = RoomNoiseGate()
        for level in levels { gate.hear(level) }
        return gate
    }

    @Test
    func nothingIsSilenceUntilAQuietHalfSecondHasBeenHeard() {
        // Four quiet frames are not a half-second yet.
        let gate = Self.gate(hearing: [Int](repeating: 38, count: 20) + [Int](repeating: 62, count: 4))
        #expect(gate.silenceFrom == nil)
        #expect(gate.isSpeech(62))
    }

    @Test
    func aQuietHalfSecondAfterASecondOfSpeechIsTheRoom() {
        let gate = Self.gate(hearing: [Int](repeating: 38, count: 10) + [Int](repeating: 62, count: 5))
        #expect(gate.silenceFrom == 52)
        #expect(gate.isSpeech(62) == false)
        // The room is not steady, and a soft syllable is still well clear of it.
        #expect(gate.isSpeech(53) == false)
        #expect(gate.isSpeech(48))
    }

    @Test
    func theFloorIsTheLoudestFrameOfTheQuietestHalfSecond() {
        let gate = Self.gate(hearing: [Int](repeating: 38, count: 10) + [64, 66, 61, 65, 63])
        #expect(gate.silenceFrom == 51)
    }

    @Test
    func speechThatHasNotPausedYetHasNoFloor() {
        // The quietest half-second of continuous speech is 49, 11 dB under its loud frames.
        let speech = [38, 36, 40, 45, 37, 51, 49, 51, 49, 54, 38, 37, 41, 39, 36]
        #expect(Self.gate(hearing: speech + speech).silenceFrom == nil)
    }

    @Test
    func quietSpeechAfterALoudClickIsNotTheRoom() {
        // One frame 20 dB above everything else is the shortcut's key, not a second of speech.
        let gate = Self.gate(hearing: [20] + [Int](repeating: 40, count: 29))
        #expect(gate.silenceFrom == nil)
    }

    @Test
    func aLoudNoiseLaterDoesNotMoveTheThreshold() {
        var gate = Self.gate(hearing: [Int](repeating: 38, count: 10) + [Int](repeating: 62, count: 5))
        for _ in 0..<10 { gate.hear(17) }
        #expect(gate.silenceFrom == 52)
        #expect(gate.isSpeech(38))
    }

    @Test
    func theFloorOnlyMovesTowardsQuieter() {
        var gate = Self.gate(hearing: [Int](repeating: 38, count: 10) + [Int](repeating: 58, count: 5))
        #expect(gate.silenceFrom == 48)
        for _ in 0..<5 { gate.hear(66) }
        #expect(gate.silenceFrom == 56)
        for _ in 0..<5 { gate.hear(58) }
        #expect(gate.silenceFrom == 56)
    }

    @Test
    func levelsAreWholeDecibelsBelowFullScale() {
        #expect(RoomNoiseGate.decibelsBelowFullScale(1) == 0)
        #expect(RoomNoiseGate.decibelsBelowFullScale(0.1) == 20)
        #expect(RoomNoiseGate.decibelsBelowFullScale(0.01) == 40)
        #expect(RoomNoiseGate.decibelsBelowFullScale(0) == 99)
        #expect(RoomNoiseGate.decibelsBelowFullScale(0.000_001) == 99)
    }
}
