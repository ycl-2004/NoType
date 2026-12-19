import AVFoundation
import Foundation

/// Loads NoType's 16 kHz mono recordings without depending on a transcription backend.
enum AudioSamplesLoader {
    static let sampleRate = 16_000

    /// The whole recording, silent tail included: a tail that sounds silent can be quiet speech.
    static func loadSamples(for clip: RecordedAudioClip) throws -> [Float] {
        let audioFile = try AVAudioFile(
            forReading: clip.requireFileURL(),
            commonFormat: .pcmFormatFloat32,
            interleaved: false
        )

        guard Int(audioFile.processingFormat.sampleRate.rounded()) == sampleRate else {
            throw TranscriptionError.failed(
                "Expected a \(sampleRate) Hz recording, got \(Int(audioFile.processingFormat.sampleRate.rounded())) Hz."
            )
        }
        guard audioFile.processingFormat.channelCount == 1 else {
            throw TranscriptionError.failed("Expected a mono recording.")
        }

        let frameCapacity = AVAudioFrameCount(max(0, audioFile.length))
        guard frameCapacity > 0 else { return [] }
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: audioFile.processingFormat,
            frameCapacity: frameCapacity
        ) else {
            throw TranscriptionError.failed("Could not allocate an audio buffer.")
        }

        try audioFile.read(into: buffer)
        guard let channelData = buffer.floatChannelData else {
            throw TranscriptionError.failed("Could not read floating-point audio samples.")
        }

        return Array(UnsafeBufferPointer(
            start: channelData[0],
            count: Int(buffer.frameLength)
        ))
    }
}

/// How loud audio is, one 100 ms frame at a time. `RoomNoiseGate` decides from these levels which
/// frames are speech.
struct AudioFrameLevels {
    let frameLengthSamples = 1_600

    /// Each frame's level on the scale `RoomNoiseGate` and the debug log use.
    func decibelsBelowFullScale(in waveform: [Float]) -> [Int] {
        frames(of: waveform).map { RoomNoiseGate.decibelsBelowFullScale(level(of: $0)) }
    }

    /// The waveform frame by frame. The last frame may be shorter.
    private func frames(of waveform: [Float]) -> [ArraySlice<Float>] {
        stride(from: 0, to: waveform.count, by: frameLengthSamples).map {
            waveform[$0..<min($0 + frameLengthSamples, waveform.count)]
        }
    }

    /// The root mean square of the frame's samples.
    func level(of frame: ArraySlice<Float>) -> Float {
        guard frame.isEmpty == false else { return 0 }

        let meanSquare = frame.reduce(Float.zero) { partial, sample in
            partial + (sample * sample)
        } / Float(frame.count)
        return meanSquare.squareRoot()
    }
}

/// Emits the same complete frames to the recording tail and the diagnostic envelope, regardless
/// of where a microphone buffer happens to end.
struct AudioFrameMeter {
    let frames = AudioFrameLevels()
    private var partialFrame: [Float] = []

    mutating func append(_ samples: [Float], report: (Float) -> Void) {
        let length = frames.frameLengthSamples
        // Measure aligned frames in place. Only a frame spanning two taps needs a copy.
        var remaining = samples[...]
        if !partialFrame.isEmpty {
            let needed = min(length - partialFrame.count, remaining.count)
            partialFrame.append(contentsOf: remaining.prefix(needed))
            remaining = remaining.dropFirst(needed)
            guard partialFrame.count == length else { return }
            report(frames.level(of: partialFrame[...]))
            partialFrame.removeAll(keepingCapacity: true)
        }
        while remaining.count >= length {
            report(frames.level(of: remaining.prefix(length)))
            remaining = remaining.dropFirst(length)
        }
        partialFrame.append(contentsOf: remaining)
    }
}
