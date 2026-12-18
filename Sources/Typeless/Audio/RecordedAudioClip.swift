import Foundation

struct RecordedAudioClip: Equatable {
    /// Streaming capture delivers PCM to the engine and returns only the duration.
    let fileURL: URL?

    /// How much audio was actually captured. `nil` means the recorder could not report it, which
    /// callers must treat as "long enough" rather than guessing.
    let duration: TimeInterval?

    init(fileURL: URL?, duration: TimeInterval? = nil) {
        self.fileURL = fileURL
        self.duration = duration
    }

    func requireFileURL() throws -> URL {
        guard let fileURL else { throw AudioSessionError.missingOutputFile }
        return fileURL
    }

    /// Recordings are scratch data: once a transcript exists the audio has no further use, and
    /// keeping it would leave every dictation the user has ever spoken on disk.
    func deleteFile() {
        guard let fileURL else { return }
        do {
            try FileManager.default.removeItem(at: fileURL)
        } catch CocoaError.fileNoSuchFile {
            return
        } catch {
            AppLogger.log("RecordedAudioClip: could not delete \(fileURL.lastPathComponent): \(error.localizedDescription)")
        }
    }
}
