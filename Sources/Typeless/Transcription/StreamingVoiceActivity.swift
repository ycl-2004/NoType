import Foundation

/// Voice activity for audio that is still arriving: one `AudioEnergyVAD` decision per complete
/// frame, kept as the buffer grows so a streaming session can find pauses without rescanning it
/// on every chunk.
struct StreamingVoiceActivity {
    private let vad = AudioEnergyVAD()
    private var frames: [Bool] = []

    /// Classifies the frames `samples` has completed since the last call. `samples` is the whole
    /// buffer the frames index into; a trailing partial frame waits for the rest of its audio.
    mutating func update(with samples: [Float]) {
        let length = vad.frameLengthSamples
        while (frames.count + 1) * length <= samples.count {
            let start = frames.count * length
            frames.append(vad.isVoiced(samples[start..<start + length]))
        }
    }

    /// Classifies everything, including a trailing partial frame. Only for a buffer that will not
    /// grow again: the partial frame is judged on the audio it has.
    mutating func flush(with samples: [Float]) {
        frames = vad.voiceActivity(in: samples)
    }

    /// Starts over for a buffer whose front was removed.
    mutating func reset(with samples: [Float]) {
        frames.removeAll(keepingCapacity: true)
        update(with: samples)
    }

    /// The sample just past the last frame with speech in it, or `nil` before any speech.
    var speechEnd: Int? {
        frames.lastIndex(of: true).map { ($0 + 1) * vad.frameLengthSamples }
    }

    /// Classified silence after the last speech, in samples. Zero before any speech.
    var trailingSilence: Int {
        guard let lastSpeech = frames.lastIndex(of: true) else { return 0 }
        return (frames.count - lastSpeech - 1) * vad.frameLengthSamples
    }

    /// Samples in frames with speech that start at or after `sample`.
    func voicedSamples(from sample: Int) -> Int {
        let length = vad.frameLengthSamples
        let firstFrame = (sample + length - 1) / length
        guard firstFrame < frames.count else { return 0 }
        return frames[firstFrame...].count(where: { $0 }) * length
    }
}
