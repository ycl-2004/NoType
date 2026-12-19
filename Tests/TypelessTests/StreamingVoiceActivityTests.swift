import Testing
@testable import Typeless

struct StreamingVoiceActivityTests {
    private static let frame = AudioFrameLevels().frameLengthSamples
    private static func speech(frames: Int) -> [Float] { [Float](repeating: 0.1, count: frames * frame) }
    private static func silence(frames: Int) -> [Float] { [Float](repeating: 0, count: frames * frame) }

    @Test
    func nothingIsCalledSilenceBeforeTheRoomIsKnown() {
        var voice = StreamingVoiceActivity()
        voice.update(with: Self.silence(frames: 8))
        #expect(voice.knowsRoomNoise == false)
        #expect(voice.speechEnd == 8 * Self.frame)
        #expect(voice.trailingSilence == 0)
    }

    @Test
    func growingAudioMatchesAScanOfTheWholeBuffer() {
        var buffer: [Float] = []
        var voice = StreamingVoiceActivity()
        // Chunks that do not line up with frames, as microphone callbacks do not.
        let audio = Self.speech(frames: 12) + Self.silence(frames: 5) + Self.speech(frames: 2) + Self.silence(frames: 4)
        for start in stride(from: 0, to: audio.count, by: 700) {
            buffer.append(contentsOf: audio[start..<min(start + 700, audio.count)])
            voice.update(with: buffer)
        }
        #expect(voice.knowsRoomNoise)
        #expect(voice.speechEnd == 19 * Self.frame)
        #expect(voice.trailingSilence == 4 * Self.frame)
        #expect(voice.voicedSamples(from: 0) == 14 * Self.frame)
        #expect(voice.voicedSamples(from: 12 * Self.frame) == 2 * Self.frame)
        #expect(voice.voicedSamples(from: 12 * Self.frame, upTo: 17 * Self.frame) == 0)
    }

    @Test
    func framesHeardBeforeTheRoomWasKnownAreJudgedAgain() {
        var voice = StreamingVoiceActivity()
        var audio = Self.speech(frames: 12) + Self.silence(frames: 4)
        voice.update(with: audio)
        // Four quiet frames are not yet a pause anyone can be sure of.
        #expect(voice.trailingSilence == 0)
        audio += Self.silence(frames: 1)
        voice.update(with: audio)
        #expect(voice.speechEnd == 12 * Self.frame)
        #expect(voice.trailingSilence == 5 * Self.frame)
    }

    @Test
    func quietSpeechAfterALoudClickIsSpeech() {
        var voice = StreamingVoiceActivity()
        voice.update(with: Self.speech(frames: 1) + [Float](repeating: 0.01, count: 29 * Self.frame))
        #expect(voice.knowsRoomNoise == false)
        #expect(voice.trailingSilence == 0)
        #expect(voice.voicedSamples(from: 0) == 30 * Self.frame)
    }

    @Test
    func quietSpeechIsToldFromALouderRoom() {
        var voice = StreamingVoiceActivity()
        // Speech, a room 60 dB below full scale, speech 20 dB softer than before, the room again.
        let room = [Float](repeating: 0.001, count: 5 * Self.frame)
        voice.update(with: Self.speech(frames: 10) + room + [Float](repeating: 0.01, count: 3 * Self.frame) + room)
        #expect(voice.speechEnd == 18 * Self.frame)
        #expect(voice.trailingSilence == 5 * Self.frame)
        #expect(voice.voicedSamples(from: 10 * Self.frame) == 3 * Self.frame)
    }

    @Test
    func aPartialFrameIsOnlyJudgedWhenFlushed() {
        var voice = StreamingVoiceActivity()
        let audio = Self.speech(frames: 10) + Self.silence(frames: 5) + [Float](repeating: 0.1, count: Self.frame / 2)
        voice.update(with: audio)
        #expect(voice.speechEnd == 10 * Self.frame)
        voice.flush(with: audio)
        #expect(voice.speechEnd == 16 * Self.frame)
    }

    @Test
    func resetDescribesTheBufferThatIsLeftAndKeepsWhatIsKnownOfTheRoom() {
        var voice = StreamingVoiceActivity()
        let audio = Self.speech(frames: 10) + Self.silence(frames: 6)
        voice.update(with: audio)
        voice.reset(with: Array(audio.dropFirst(11 * Self.frame)))
        #expect(voice.knowsRoomNoise)
        #expect(voice.speechEnd == nil)
        #expect(voice.trailingSilence == 0)
    }
}
