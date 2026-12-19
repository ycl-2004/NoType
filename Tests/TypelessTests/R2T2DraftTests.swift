import Foundation
import llama
import Testing
@testable import Typeless

struct R2T2DraftTests {
    @Test
    func offersTheRestOfTheTextAfterAMatch() {
        var draft = R2T2Draft([1, 2, 3, 4])
        #expect(Array(draft.guess(after: 1, limit: 100)) == [2, 3, 4])
        draft.confirm(2)
        #expect(Array(draft.guess(after: 4, limit: 100)).isEmpty)
    }

    @Test
    func aGuessIsBoundedByTheBatchAndByTheOutputBudget() {
        let text = (1...100).map { llama_token($0) }
        var draft = R2T2Draft(text)
        #expect(draft.guess(after: 1, limit: 1_000).count == R2T2Draft.maximumGuess)
        draft = R2T2Draft(text)
        #expect(draft.guess(after: 1, limit: 3).count == 3)
        draft = R2T2Draft(text)
        #expect(draft.guess(after: 1, limit: 0).isEmpty)
    }

    @Test
    func offersNothingWithoutADraftOrForAnUnknownToken() {
        var empty = R2T2Draft()
        #expect(empty.guess(after: 1, limit: 10).isEmpty)
        var draft = R2T2Draft([1, 2])
        for _ in 0..<5 { #expect(draft.guess(after: 9, limit: 10).isEmpty) }
    }

    /// Whatever the draft says, the model's own text comes out. A changed word costs a few passes,
    /// not the rest of the draft.
    @Test(arguments: [
        (name: "same text", draft: Array(1...60), passes: 2),
        (name: "ends early", draft: Array(1...40), passes: 22),
        (name: "one word differs", draft: Array(1...20) + [99] + Array(22...60), passes: 4),
        (name: "one word missing", draft: Array(1...20) + Array(22...60), passes: 4),
        (name: "one word too many", draft: Array(1...20) + [99] + Array(21...60), passes: 4),
        (name: "another text", draft: Array(101...160), passes: 60),
        (name: "no draft", draft: [], passes: 60),
    ] as [(name: String, draft: [Int], passes: Int)])
    func theModelsTextIsKeptAndTheDraftLinesUpAgain(name: String, draft: [Int], passes: Int) {
        let text = (1...60).map { llama_token($0) }
        let result = Self.decode(text, draft: draft.map { llama_token($0) })
        #expect(result.tokens == text, "\(name)")
        #expect(result.passes <= passes, "\(name): \(result.passes) passes")
    }

    /// The generation loop with a model that always writes `text`.
    private static func decode(_ text: [llama_token], draft: [llama_token]) -> (tokens: [llama_token], passes: Int) {
        var draft = R2T2Draft(draft)
        var written: [llama_token] = []
        var passes = 0
        while written.count < text.count {
            let next = text[written.count]
            written.append(next)
            let guess = draft.guess(after: next, limit: text.count - written.count)
            passes += 1
            let confirmed = zip(guess, text[written.count...]).prefix { $0 == $1 }.count
            written += guess.prefix(confirmed)
            draft.confirm(confirmed)
        }
        return (written, passes)
    }

    /// Opt-in, with the real model: the text after live previews must equal the text without them.
    ///
    /// - `NOTYPE_R2T2_DRAFT_DIR`: a directory of at least two 16 kHz mono WAV files.
    ///
    /// Prints how long both take. The transcripts are printed only where they differ.
    @Test
    func previewsDoNotChangeTheFinalText() async throws {
        guard let directory = ProcessInfo.processInfo.environment["NOTYPE_R2T2_DRAFT_DIR"] else { return }
        let recordings = try FileManager.default
            .contentsOfDirectory(at: URL(fileURLWithPath: directory), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension.lowercased() == "wav" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .map { try AudioSamplesLoader.loadSamples(for: RecordedAudioClip(fileURL: $0)) }
        try #require(recordings.count > 1)
        let runtime = try R2T2LlamaRuntime(modelURL: R2T2Paths.modelURL, projectorURL: R2T2Paths.projectorURL)
        let hotwords = HotwordStore.standard.promptContext()
        let clock = ContinuousClock()

        for language in [DictationRecognitionLanguage.chinese, .mixed, .english] {
            for (index, recording) in recordings.enumerated() {
                // Another recording in between, so the first decode has nothing to go by.
                _ = try await runtime.transcribe(
                    samples: recordings[(index + 1) % recordings.count], language: language, hotwords: hotwords
                )
                var started = clock.now
                let alone = try await runtime.transcribe(samples: recording, language: language, hotwords: hotwords)
                let aloneTime = clock.now - started

                _ = try await runtime.transcribe(
                    samples: recordings[(index + 1) % recordings.count], language: language, hotwords: hotwords
                )
                for seconds in [0.4, 2.4, 4.4, 8.1, 13.5, 16.1, 22.1] {
                    let count = Int(seconds * Double(R2T2Paths.sampleRate))
                    guard count < recording.count else { break }
                    _ = try await runtime.transcribe(
                        samples: Array(recording[..<count]), language: language, hotwords: hotwords
                    )
                }
                started = clock.now
                let previewed = try await runtime.transcribe(samples: recording, language: language, hotwords: hotwords)
                let previewedTime = clock.now - started

                #expect(previewed == alone)
                print("R2T2 draft: \(language.rawValue) clip \(index + 1) alone=\(aloneTime.wholeMilliseconds)ms " +
                    "afterPreviews=\(previewedTime.wholeMilliseconds)ms same=\(previewed == alone)")
            }
        }
    }
}
