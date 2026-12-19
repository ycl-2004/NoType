/// Voice activity for audio that is still arriving: the frames of the current buffer, judged
/// against the room noise of the whole recording.
///
/// Every frame is judged again whenever the noise floor moves, so an answer describes what is
/// known now rather than what was known when the frame arrived. Before the floor is known every
/// frame counts as speech.
struct StreamingVoiceActivity {
    private let meter = AudioFrameLevels()
    private var gate = RoomNoiseGate()
    /// Each frame of the buffer, in decibels below full scale.
    private var frames: [Int] = []

    /// Measures the frames `samples` has completed since the last call. `samples` is the whole
    /// buffer the frames index into; a trailing partial frame waits for the rest of its audio.
    mutating func update(with samples: [Float]) {
        let length = meter.frameLengthSamples
        while (frames.count + 1) * length <= samples.count {
            let decibels = decibels(ofFrame: frames.count, in: samples)
            frames.append(decibels)
            gate.hear(decibels)
        }
    }

    /// Complete frames were measured in update/reset. Include a trailing partial frame only
    /// once, even when finish checks again after waiting for an in-flight decode.
    mutating func flush(with samples: [Float]) {
        let length = meter.frameLengthSamples
        while frames.count * length < samples.count {
            frames.append(decibels(ofFrame: frames.count, in: samples))
        }
    }

    /// Starts over for a buffer whose front was removed. What was learned about the room is kept:
    /// it is the same room.
    mutating func reset(with samples: [Float]) {
        frames = (0..<samples.count / meter.frameLengthSamples).map { decibels(ofFrame: $0, in: samples) }
    }

    /// Whether silence can be told from speech yet.
    var knowsRoomNoise: Bool { gate.silenceFrom != nil }

    /// The sample just past the last frame with speech in it, or `nil` when the buffer has none.
    var speechEnd: Int? {
        frames.lastIndex(where: gate.isSpeech).map { ($0 + 1) * meter.frameLengthSamples }
    }

    /// Silence after the last speech, in samples. Zero when the buffer has no speech.
    var trailingSilence: Int {
        guard let lastSpeech = frames.lastIndex(where: gate.isSpeech) else { return 0 }
        return (frames.count - lastSpeech - 1) * meter.frameLengthSamples
    }

    /// Samples in frames with speech that start at or after `sample` and, when `end` is given,
    /// before it.
    func voicedSamples(from sample: Int, upTo end: Int? = nil) -> Int {
        let length = meter.frameLengthSamples
        let firstFrame = max(0, (sample + length - 1) / length)
        let frameLimit = min(frames.count, end.map { ($0 + length - 1) / length } ?? frames.count)
        guard firstFrame < frameLimit else { return 0 }
        return frames[firstFrame..<frameLimit].count(where: gate.isSpeech) * length
    }

    private func decibels(ofFrame frame: Int, in samples: [Float]) -> Int {
        let start = frame * meter.frameLengthSamples
        let end = min(start + meter.frameLengthSamples, samples.count)
        return RoomNoiseGate.decibelsBelowFullScale(meter.level(of: samples[start..<end]))
    }
}
