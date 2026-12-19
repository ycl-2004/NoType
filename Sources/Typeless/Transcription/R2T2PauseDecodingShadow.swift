import Foundation

/// What decoding at pauses would have inserted for a dictation that has just finished, next to
/// what was inserted (ADR-015).
///
/// The recording is replayed through `R2T2StreamPolicy.decodingAtPauses` after the text is already
/// on its way to the cursor, so nothing the user receives depends on it. Each pause is decoded
/// before the audio after it is fed, as if decoding took no time: that makes every cut the policy
/// could make, which is the harder case for the text and the kinder one for the wait.
///
/// The report holds counts and timings only, never text.
enum R2T2PauseDecodingShadow {
    struct Report: Equatable, Sendable {
        enum Match: String, Sendable {
            /// Character for character.
            case same
            /// The same letters and digits; punctuation, spacing or case differ.
            case punctuation
            case different
        }

        let match: Match
        let audioSamples: Int
        /// Characters in what dictation inserted and in what the replay produced.
        let dictationCharacters: Int
        let shadowCharacters: Int
        /// Letters and digits of the dictation that the replay lacks, and ones it has in addition.
        let missing: Int
        let extra: Int
        /// How many of the dictation's last letters and digits the replay lacks, counted back
        /// from the end without a gap. This is what a pause that was not a pause costs.
        let lostEnding: Int
        /// Where the replay cut the recording into segments, in samples.
        let cuts: [Int]
        /// The replay's own stop, worded as `R2T2: stop` words it.
        let stop: String

        var logLine: String {
            let rate = Double(R2T2Paths.sampleRate)
            func seconds(_ samples: Int) -> String { String(format: "%.2f", Double(samples) / rate) }
            return "match=\(match.rawValue) audio=\(seconds(audioSamples))s dictation=\(dictationCharacters) " +
                "shadow=\(shadowCharacters) missing=\(missing) extra=\(extra) lostEnding=\(lostEnding) " +
                "cuts=\(cuts.isEmpty ? "none" : cuts.map(seconds).joined(separator: ",")) \(stop)"
        }
    }

    static func replay(
        _ recording: [Float], dictation: String, runtime: any R2T2Runtime,
        language: DictationRecognitionLanguage, hotwords: String
    ) async throws -> Report {
        let session = R2T2StreamSession(
            runtime: runtime, language: language, chineseScriptPreference: .followModel, hotwords: hotwords,
            policy: .decodingAtPauses, previewsEnabled: false, logsDiagnostics: false
        )
        // A decode in flight belongs to the session, not to this task, so it is told separately.
        return try await withTaskCancellationHandler {
            let frame = AudioFrameLevels().frameLengthSamples
            for start in stride(from: 0, to: recording.count, by: frame) {
                try Task.checkCancellation()
                await session.append(Array(recording[start..<min(start + frame, recording.count)]))
                await session.settle()
            }
            let shadow = try await session.finish()
            let difference = compare(dictation: dictation, shadow: shadow)
            return Report(
                match: difference.match, audioSamples: recording.count,
                dictationCharacters: dictation.count, shadowCharacters: shadow.count,
                missing: difference.missing, extra: difference.extra, lostEnding: difference.lostEnding,
                cuts: await session.cuts, stop: await session.stopSummary ?? ""
            )
        } onCancel: {
            Task { await session.cancel() }
        }
    }

    static func compare(dictation: String, shadow: String) -> (match: Report.Match, missing: Int, extra: Int, lostEnding: Int) {
        if dictation == shadow { return (.same, 0, 0, 0) }
        let said = lettersAndDigits(dictation)
        let replayed = lettersAndDigits(shadow)
        if said == replayed { return (.punctuation, 0, 0, 0) }

        let difference = replayed.difference(from: said)
        let missing = Set(difference.removals.compactMap { change -> Int? in
            if case let .remove(offset, _, _) = change { return offset }
            return nil
        })
        var lostEnding = 0
        while lostEnding < said.count, missing.contains(said.count - 1 - lostEnding) { lostEnding += 1 }
        return (.different, missing.count, difference.insertions.count, lostEnding)
    }

    private static func lettersAndDigits(_ text: String) -> [Character] {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }
}
