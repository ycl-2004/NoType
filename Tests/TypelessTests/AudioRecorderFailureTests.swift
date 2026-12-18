import Foundation
import Testing
@testable import Typeless

struct AudioRecorderFailureTests {
    @Test
    func failedStreamingCaptureLeavesNoFileAndCanStartAgain() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = AudioRecorder(recordingDirectory: directory, makeStreamingCapture: { _ in
            FailingStreamingCapture()
        })
        for _ in 0..<2 {
            try await recorder.startRecording(onAudioChunk: { _ in })
            #expect(!FileManager.default.fileExists(atPath: directory.path))
            await #expect(throws: AudioSessionError.captureFailed("disk full")) {
                try await recorder.stopRecording()
            }
            #expect(!FileManager.default.fileExists(atPath: directory.path))
        }
    }

    @Test
    func streamingKeepsDurationWithoutRequiringFileStorage() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let recorder = AudioRecorder(recordingDirectory: directory, makeStreamingCapture: { _ in
            SuccessfulStreamingCapture()
        })
        try await recorder.startRecording(onAudioChunk: { _ in })
        await #expect(throws: AudioSessionError.alreadyRecording) { try await recorder.startRecording() }
        let clip = try await recorder.stopRecording()
        #expect(clip.duration == 1.75)
        #expect(clip.fileURL == nil)
        #expect(throws: AudioSessionError.missingOutputFile) { try AudioSamplesLoader.loadSamples(for: clip) }
        clip.deleteFile()
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }
}

private struct SuccessfulStreamingCapture: StreamingAudioCapturing {
    var currentLevel: Double { 0 }
    func start() throws {}
    func stop() throws -> TimeInterval? { 1.75 }
}

private struct FailingStreamingCapture: StreamingAudioCapturing {
    var currentLevel: Double { 0 }
    func start() throws {}
    func stop() throws -> TimeInterval? { throw AudioSessionError.captureFailed("disk full") }
}
