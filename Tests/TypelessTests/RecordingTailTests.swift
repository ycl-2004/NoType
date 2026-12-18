import Foundation
import Testing
@testable import Typeless

struct RecordingTailTests {
    private static let frame = AudioEnergyVAD().frameLengthSamples
    private static let speech: Float = 0.05
    private static let room: Float = 0.0005

    private static func audio(_ level: Float, frames: Double = 1) -> [Float] {
        [Float](repeating: level, count: Int(frames * Double(frame)))
    }

    /// Half a second of room noise and a second of speech: enough to tell one from the other.
    private static func tailThatKnowsTheRoom() -> RecordingTail {
        let tail = RecordingTail()
        tail.hear(audio(room, frames: 5))
        tail.hear(audio(speech, frames: 10))
        return tail
    }

    @Test
    func audioHeardBeforeStopNeverEndsTheRecording() {
        let tail = Self.tailThatKnowsTheRoom()
        tail.hear(Self.audio(Self.room, frames: 3))
        #expect(tail.isOver == false)
        // The buffer being filled at stop has not arrived yet.
        tail.stopRequested()
        #expect(tail.isOver == false)
        tail.hear(Self.audio(Self.room))
        #expect(tail.isOver)
    }

    @Test
    func speechAfterStopKeepsTheRecordingGoingUntilItIsQuiet() {
        let tail = Self.tailThatKnowsTheRoom()
        tail.stopRequested()
        tail.hear(Self.audio(Self.speech))
        #expect(tail.isOver == false)
        tail.hear(Self.audio(Self.room))
        #expect(tail.isOver)
    }

    /// A short phrase without a pause in it gives no room noise to compare with.
    @Test
    func aRecordingWithoutAKnownRoomIsNeverCalledOver() {
        let tail = RecordingTail()
        tail.hear(Self.audio(Self.speech, frames: 8))
        tail.stopRequested()
        tail.hear(Self.audio(Self.room, frames: 2))
        #expect(tail.isOver == false)
    }

    /// The newest whole frame here is the room; the speech is in the part after it.
    @Test
    func theNewestAudioIsJudgedEvenWhenItIsNotAWholeFrame() {
        let tail = Self.tailThatKnowsTheRoom()
        tail.stopRequested()
        tail.hear(Self.audio(Self.room))
        tail.hear(Self.audio(Self.speech, frames: 0.9))
        #expect(tail.isOver == false)
    }

    @Test(.timeLimit(.minutes(1)))
    func stoppingRecordsWhatArrivesUntilTheSpeechIsOver() async throws {
        // Only quiet can end this wait: the limit is far beyond the test's own time limit.
        let (recorder, capture, received) = Self.recorder(longestTail: .seconds(600))
        try await recorder.startRecording(onAudioChunk: { received.append($0) })
        capture.deliver(Self.audio(Self.room, frames: 5))
        capture.deliver(Self.audio(Self.speech, frames: 10))
        let before = received.count

        let microphone = Task {
            while Task.isCancelled == false {
                capture.deliver(Self.audio(Self.room))
                try? await Task.sleep(for: .milliseconds(5))
            }
        }
        await recorder.captureRestOfSpeech(minimumDuration: 0.3)
        microphone.cancel()

        #expect(received.count > before)
        #expect(capture.isStopped == false)
        _ = try await recorder.stopRecording()
        #expect(capture.isStopped)
    }

    /// Also what happens when the microphone stops delivering audio.
    @Test
    func theWaitEndsAtItsLimit() async throws {
        let (recorder, capture, received) = Self.recorder(longestTail: .milliseconds(50))
        try await recorder.startRecording(onAudioChunk: { received.append($0) })
        capture.deliver(Self.audio(Self.speech, frames: 10))

        let clock = ContinuousClock()
        let started = clock.now
        await recorder.captureRestOfSpeech(minimumDuration: 0.3)
        #expect(clock.now - started >= .milliseconds(50))
        _ = try await recorder.stopRecording()
    }

    @Test(.timeLimit(.minutes(1)))
    func aMistriggerAndACancelledStopDoNotWait() async throws {
        let (recorder, capture, received) = Self.recorder(longestTail: .seconds(600))
        try await recorder.startRecording(onAudioChunk: { received.append($0) })
        capture.deliver(Self.audio(Self.speech, frames: 2))
        await recorder.captureRestOfSpeech(minimumDuration: 0.3)

        capture.deliver(Self.audio(Self.speech, frames: 8))
        let stop = Task { await recorder.captureRestOfSpeech(minimumDuration: 0.3) }
        stop.cancel()
        await stop.value
        _ = try await recorder.stopRecording()
    }

    private static func recorder(longestTail: Duration) -> (AudioRecorder, ScriptedCapture, ReceivedSamples) {
        let capture = ScriptedCapture()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("notype-test-\(UUID().uuidString)")
        let recorder = AudioRecorder(
            recordingDirectory: directory, longestTail: longestTail,
            makeStreamingCapture: { _, onAudioChunk in
                // Nothing is written there.
                try? FileManager.default.removeItem(at: directory)
                capture.onAudioChunk = onAudioChunk
                return capture
            }
        )
        return (recorder, capture, ReceivedSamples())
    }
}

/// A microphone that delivers what the test tells it to.
private final class ScriptedCapture: StreamingAudioCapturing, @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false
    var onAudioChunk: @Sendable ([Float]) -> Void = { _ in }

    var currentLevel: Double { 0 }
    var isStopped: Bool { lock.withLock { stopped } }
    func deliver(_ samples: [Float]) { onAudioChunk(samples) }
    func start() throws {}
    func stop() throws -> TimeInterval? {
        lock.withLock { stopped = true }
        return nil
    }
}

private final class ReceivedSamples: @unchecked Sendable {
    private let lock = NSLock()
    private var samples = 0
    var count: Int { lock.withLock { samples } }
    func append(_ new: [Float]) { lock.withLock { samples += new.count } }
}
