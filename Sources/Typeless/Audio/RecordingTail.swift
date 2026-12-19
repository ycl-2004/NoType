import Foundation

/// Follows a recording as it arrives, so stopping can wait for the end of the last word.
///
/// The microphone tap hands over audio in buffers of about 0.1 s, so when the user presses stop the
/// newest buffer is still being filled. Ending the recording there loses it, and after a short
/// phrase it holds the last syllable. The recording is over once audio has arrived since stop and
/// the newest tenth of a second is the room rather than speech. `RoomNoiseGate` decides which, so
/// while it cannot tell, everything is speech and the caller's limit ends the wait. See ADR-016.
final class RecordingTail: @unchecked Sendable {
    private let lock = NSLock()
    private var gate = RoomNoiseGate()
    private var meter = AudioFrameMeter()
    /// The newest frame's worth of audio. Buffers do not line up with the gate's frames, so the
    /// newest whole frame can end most of a frame before the newest audio does.
    private var newest: [Float] = []
    private var sampleCount = 0
    private var sampleCountAtStop: Int?

    var duration: TimeInterval {
        lock.withLock { Double(sampleCount) / Double(AudioSamplesLoader.sampleRate) }
    }

    func hear(_ samples: [Float]) {
        lock.withLock {
            let length = meter.frames.frameLengthSamples
            sampleCount += samples.count
            if samples.count >= length {
                newest = samples.count == length ? samples : Array(samples.suffix(length))
            } else {
                newest.removeFirst(max(0, newest.count + samples.count - length))
                newest.append(contentsOf: samples)
            }

            meter.append(samples) { level in
                gate.hear(RoomNoiseGate.decibelsBelowFullScale(level))
            }
        }
    }

    /// Marks this moment as the one the user asked to stop at.
    func stopRequested() {
        lock.withLock { sampleCountAtStop = sampleCount }
    }

    var isOver: Bool {
        lock.withLock {
            guard let sampleCountAtStop, sampleCount > sampleCountAtStop else { return false }
            let level = meter.frames.level(of: newest[...])
            return !gate.isSpeech(RoomNoiseGate.decibelsBelowFullScale(level))
        }
    }
}
