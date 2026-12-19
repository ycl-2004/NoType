import AVFoundation
import Foundation
import Speech
import Testing
@testable import Typeless

struct AppleSpeechCancellationTests {
    /// Opt-in: set NOTYPE_APPLE_SPEECH_CLIP to a recording of a minute or more, in a language whose
    /// macOS Speech model is installed. Reads only that file. A cancelled recognition that does not
    /// return would leave NoType ignoring its shortcut until it is restarted.
    @Test(.timeLimit(.minutes(2)))
    func cancellingReturnsAtOnce() async throws {
        guard #available(macOS 26.0, *), let path = ProcessInfo.processInfo.environment["NOTYPE_APPLE_SPEECH_CLIP"],
              let locale = await SpeechTranscriber.installedLocales.first else { return }
        for delay in [0, 10, 50, 100, 300, 1_000, 2_000] {
            let task = Task {
                try await AppleSpeechTranscriptionEngine.recognize(AVAudioFile(forReading: URL(fileURLWithPath: path)), locale: locale)
            }
            try await Task.sleep(for: .milliseconds(delay))
            let cancelled = ContinuousClock.now
            task.cancel()
            _ = await task.result
            #expect(ContinuousClock.now - cancelled < .seconds(3), "cancelled after \(delay) ms")
        }
    }
}
