import Accelerate
import Foundation

/// How llama.cpp feeds a recording to R2T2: in blocks of eight seconds, each encoded without seeing
/// the others. A finished block is the same in a later decode of the same recording, so the decode
/// at stop does not have to repeat what a live preview already worked out. See ADR-022.
///
/// One thing reaches across blocks: the loudest point of the whole recording sets how quiet a sound
/// may be before it counts as silence. When something louder comes later, every block changes.
/// https://github.com/ggml-org/llama.cpp/blob/b11102/tools/mtmd/mtmd-audio.cpp
/// (`mtmd_audio_preprocessor_qwen3a`)
struct R2T2AudioBlocks {
    static let length = 8 * R2T2Paths.sampleRate

    /// The last spectrum frame of a block reaches this far into the audio after it.
    private static let lookahead = Spectrum.frame / 2

    /// A change in loudness too small to matter, in powers of ten. Above rounding error only.
    private static let sameLoudness: Float = 0.001

    private let samples: [Float]
    private let loudest: Float

    init(_ samples: [Float] = []) {
        self.samples = samples
        // Without a finished block there is nothing to share.
        loudest = samples.count >= Self.samplesNeeded(for: 1) ? Spectrum.loudest(in: samples) : 0
    }

    /// How many samples a recording needs before its first `count` blocks are finished.
    static func samplesNeeded(for count: Int) -> Int { count * length + lookahead }

    /// How long the recording has to get before it has one more finished block than at `count`.
    static func nextFinish(after count: Int) -> Int {
        samplesNeeded(for: max(0, count - lookahead) / length + 1)
    }

    /// The number of leading blocks that are the same in both recordings. The same recording
    /// decoded again, in another language for example, shares every block, the unfinished one too.
    func shared(with other: R2T2AudioBlocks) -> Int {
        if samples == other.samples { return .max }
        let count = max(0, min(samples.count, other.samples.count) - Self.lookahead) / Self.length
        guard count > 0, abs(loudest - other.loudest) < Self.sameLoudness else { return 0 }
        let needed = Self.samplesNeeded(for: count)
        return samples[..<needed] == other.samples[..<needed] ? count : 0
    }
}

/// The loudest point of the log-mel spectrum, computed the way llama.cpp does. Its own spectrum is
/// not available through its interface.
private enum Spectrum {
    static let frame = 400
    private static let hop = 160
    private static let bins = frame / 2 + 1
    private static let bands = 128
    /// Frames transformed in one matrix product.
    private static let batch = 100

    static func loudest(in samples: [Float]) -> Float {
        let reach = frame / 2
        let padded = samples[1...reach].reversed() + samples + samples.suffix(reach + 1).dropLast().reversed()
        let frames = (padded.count - frame) / hop + 1
        var loudest: Float = 0
        var windowed = [Float](repeating: 0, count: batch * frame)
        var real = [Float](repeating: 0, count: batch * bins)
        var imaginary = real
        var mel = [Float](repeating: 0, count: batch * bands)
        for first in stride(from: 0, to: frames, by: batch) {
            let count = min(batch, frames - first)
            padded.withUnsafeBufferPointer { padded in
                windowed.withUnsafeMutableBufferPointer { windowed in
                    for row in 0..<count {
                        vDSP_vmul(padded.baseAddress! + (first + row) * hop, 1, window, 1,
                                  windowed.baseAddress! + row * frame, 1, vDSP_Length(frame))
                    }
                }
            }
            // Accelerate has no transform of 400 points.
            vDSP_mmul(windowed, 1, cosines, 1, &real, 1, vDSP_Length(count), vDSP_Length(bins), vDSP_Length(frame))
            vDSP_mmul(windowed, 1, sines, 1, &imaginary, 1, vDSP_Length(count), vDSP_Length(bins), vDSP_Length(frame))
            let power = vDSP.add(multiplication: (real, real), multiplication: (imaginary, imaginary))
            vDSP_mmul(power, 1, filters, 1, &mel, 1, vDSP_Length(count), vDSP_Length(bands), vDSP_Length(bins))
            loudest = max(loudest, vDSP.maximum(mel[..<(count * bands)]))
        }
        return log10(max(loudest, 1e-10))
    }

    private static let window = (0..<frame).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(frame))) }
    private static let cosines = transform(cos)
    private static let sines = transform(sin)

    private static func transform(_ wave: (Double) -> Double) -> [Float] {
        (0..<frame).flatMap { sample in
            (0..<bins).map { Float(wave(2 * Double.pi * Double(sample * $0 % frame) / Double(frame))) }
        }
    }

    /// The Slaney mel filters Whisper uses, one row per frequency bin.
    private static let filters: [Float] = {
        let perBand = 200.0 / 3, knee = 1_000.0, kneeBand = knee / perBand, step = log(6.4) / 27
        func band(_ hertz: Double) -> Double { hertz < knee ? hertz / perBand : kneeBand + log(hertz / knee) / step }
        func hertz(_ band: Double) -> Double { band < kneeBand ? band * perBand : knee * exp(step * (band - kneeBand)) }
        let nyquist = Double(R2T2Paths.sampleRate) / 2
        let edges = (0...(bands + 1)).map { hertz(band(nyquist) * Double($0) / Double(bands + 1)) }
        return (0..<bins).flatMap { bin in
            let frequency = nyquist * Double(bin) / Double(bins - 1)
            return (0..<bands).map { index in
                let (low, center, high) = (edges[index], edges[index + 1], edges[index + 2])
                let height = min((frequency - low) / (center - low), (high - frequency) / (high - center))
                return Float(max(0, height) * 2 / (high - low))
            }
        }
    }()
}
