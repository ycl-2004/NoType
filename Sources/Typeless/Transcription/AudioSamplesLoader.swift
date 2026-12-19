import AVFoundation
import Foundation

/// Loads NoType's 16 kHz mono recordings without depending on a transcription backend.
enum AudioSamplesLoader {
    static let sampleRate = 16_000

    static func loadSamplesTrimmingTrailingSilence(for clip: RecordedAudioClip) throws -> [Float] {
        let samples = try loadSamples(for: clip)
        guard samples.isEmpty == false else { return samples }

        let vad = AudioEnergyVAD()
        guard let keptCount = TrailingSilenceTrimmer.trimmedSampleCount(
            voiceActivity: vad.voiceActivity(in: samples),
            totalSamples: samples.count,
            samplesPerFrame: vad.frameLengthSamples,
            sampleRate: sampleRate
        ) else {
            return samples
        }

        let removedSeconds = Double(samples.count - keptCount) / Double(sampleRate)
        AppLogger.log(
            "AudioSamplesLoader: trimmed \(String(format: "%.2f", removedSeconds))s of trailing silence, " +
                "transcribing \(String(format: "%.2f", Double(keptCount) / Double(sampleRate)))s"
        )
        return Array(samples.prefix(keptCount))
    }

    /// The whole recording, silent tail included.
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

/// Small energy VAD that trims a silent tail. The threshold and 100 ms frame match the previous
/// local implementation's behavior. The threshold is above ordinary speech on the built-in
/// microphone at a low input volume (known issue 2). Pauses while streaming and split points are
/// found by `RoomNoiseGate`, which shares the frame and the level but not the threshold.
struct AudioEnergyVAD {
    let frameLengthSamples = 1_600
    let energyThreshold: Float = 0.02

    func voiceActivity(in waveform: [Float]) -> [Bool] {
        frames(of: waveform).map(isVoiced)
    }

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

    /// The decision for one frame, so audio that is still arriving is judged by the same rule.
    func isVoiced(_ frame: ArraySlice<Float>) -> Bool {
        level(of: frame) > energyThreshold
    }

    /// What the threshold is compared with: the root mean square of the frame's samples.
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
    let vad = AudioEnergyVAD()
    private var partialFrame: [Float] = []

    mutating func append(_ samples: [Float], report: (Float) -> Void) {
        let length = vad.frameLengthSamples
        // Measure aligned frames in place. Only a frame spanning two taps needs a copy.
        var remaining = samples[...]
        if !partialFrame.isEmpty {
            let needed = min(length - partialFrame.count, remaining.count)
            partialFrame.append(contentsOf: remaining.prefix(needed))
            remaining = remaining.dropFirst(needed)
            guard partialFrame.count == length else { return }
            report(vad.level(of: partialFrame[...]))
            partialFrame.removeAll(keepingCapacity: true)
        }
        while remaining.count >= length {
            report(vad.level(of: remaining.prefix(length)))
            remaining = remaining.dropFirst(length)
        }
        partialFrame.append(contentsOf: remaining)
    }
}
