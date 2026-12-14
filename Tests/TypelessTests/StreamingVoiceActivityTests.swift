import Testing
@testable import Typeless

struct StreamingVoiceActivityTests {
    private static let frame = AudioEnergyVAD().frameLengthSamples
    private static func speech(frames: Int) -> [Float] { [Float](repeating: 0.1, count: frames * frame) }
    private static func silence(frames: Int) -> [Float] { [Float](repeating: 0, count: frames * frame) }

    @Test
    func nothingIsHeardBeforeAnySpeech() {
        var voice = StreamingVoiceActivity()
        voice.update(with: Self.silence(frames: 8))
        #expect(voice.speechEnd == nil)
        #expect(voice.trailingSilence == 0)
        #expect(voice.voicedSamples(from: 0) == 0)
    }

    @Test
    func growingAudioMatchesAScanOfTheWholeBuffer() {
        var buffer: [Float] = []
        var voice = StreamingVoiceActivity()
        // Chunks that do not line up with frames, as microphone callbacks do not.
        let audio = Self.speech(frames: 3) + Self.silence(frames: 5) + Self.speech(frames: 2) + Self.silence(frames: 4)
        for start in stride(from: 0, to: audio.count, by: 700) {
            buffer.append(contentsOf: audio[start..<min(start + 700, audio.count)])
            voice.update(with: buffer)
        }
        #expect(voice.speechEnd == 10 * Self.frame)
        #expect(voice.trailingSilence == 4 * Self.frame)
        #expect(voice.voicedSamples(from: 0) == 5 * Self.frame)
        #expect(voice.voicedSamples(from: 3 * Self.frame) == 2 * Self.frame)
    }

    @Test
    func aPartialFrameIsOnlyJudgedWhenFlushed() {
        var voice = StreamingVoiceActivity()
        let audio = Self.silence(frames: 2) + [Float](repeating: 0.1, count: Self.frame / 2)
        voice.update(with: audio)
        #expect(voice.speechEnd == nil)
        voice.flush(with: audio)
        #expect(voice.speechEnd == 3 * Self.frame)
    }

    @Test
    func resetDescribesTheBufferThatIsLeft() {
        var voice = StreamingVoiceActivity()
        let audio = Self.speech(frames: 4) + Self.silence(frames: 6)
        voice.update(with: audio)
        voice.reset(with: Array(audio.dropFirst(5 * Self.frame)))
        #expect(voice.speechEnd == nil)
    }
}
