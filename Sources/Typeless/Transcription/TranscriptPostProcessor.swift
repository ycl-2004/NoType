import Foundation

enum TranscriptPostProcessor {
    static func clean(
        _ text: String,
        preferredLanguage: DictationRecognitionLanguage,
        chineseScriptPreference: ChineseScriptPreference = .followModel
    ) -> String {
        let original = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard original.isEmpty == false else {
            return ""
        }

        var cleaned = original
        cleaned = removeChineseFillers(from: cleaned, preferredLanguage: preferredLanguage)
        cleaned = removeEnglishFillers(from: cleaned, preferredLanguage: preferredLanguage)
        cleaned = collapseWhitespace(in: cleaned)
        cleaned = normalizeChineseSpacing(in: cleaned)
        cleaned = collapseRedundantChinesePunctuation(in: cleaned)
        cleaned = removeLeadingMarks(from: cleaned)
        // "嗯。" on its own is an answer, not a pause before one.
        if cleaned.contains(where: { $0.isLetter || $0.isNumber }) == false { cleaned = original }
        cleaned = normalizeChineseScript(in: cleaned, preference: chineseScriptPreference)
        return cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A filler that opens a clause takes its comma with it: "嗯，好的" is "好的", not "，好的".
    private static func removeOpening(_ fillers: String, from text: String) -> String {
        text.replacingOccurrences(
            of: #"(?i)(?<=^|[,，。.!?！？])\s*(?:"# + fillers + #")\s*[,，、]"#, with: " ", options: .regularExpression
        )
    }

    /// What is left of "嗯。好的" without its filler. A full stop only counts before a space, so
    /// ".env" keeps its name.
    private static func removeLeadingMarks(from text: String) -> String {
        text.replacingOccurrences(of: #"^(?:[\s,，、。]|\.(?=\s))+"#, with: "", options: .regularExpression)
    }

    private static func removeChineseFillers(
        from text: String,
        preferredLanguage _: DictationRecognitionLanguage
    ) -> String {
        let patterns = [
            #"(?<=^|[\s,，。.!?])(?:嗯|呃|额|啊)(?=$|[\s,，。.!?])"#,
            #"(?<=^|[\s,，。.!?])(?:就是|然后|那个)(?=[\s,，。.!?])"#
        ]

        return patterns.reduce(removeOpening("嗯|呃|额|啊|就是|然后|那个", from: text)) { partialResult, pattern in
            partialResult.replacingOccurrences(
                of: pattern,
                with: " ",
                options: .regularExpression
            )
        }
    }

    private static func removeEnglishFillers(
        from text: String,
        preferredLanguage _: DictationRecognitionLanguage
    ) -> String {
        // Sounds with no lexical meaning are always safe to drop.
        let disfluencyPattern = #"(?i)(?<=^|[\s,，。.!?])(?:um|uh|erm|ah)(?=$|[\s,，。.!?])"#

        // "like", "you know" and "i mean" are ordinary words first and fillers second: dropping
        // them on sight turns "I like it" into "I it". Only a pause on both sides marks them as
        // filler, so everything else is left alone — keeping a stray filler costs far less than
        // deleting a real word.
        let pausedFillerPattern = #"(?i)[,，]\s*(?:like|you know|i mean)\s*(?=[,，])"#

        // Trailing "you know" / "i mean" have no object left to attach to, so they read as filler.
        // "like" is deliberately excluded here — "what's it like" ends a perfectly ordinary
        // sentence.
        let trailingFillerPattern = #"(?i)[\s,，]+(?:you know|i mean)[\s.,!?。，！？]*$"#

        return removeOpening("um|uh|erm|ah", from: text)
            .replacingOccurrences(of: disfluencyPattern, with: " ", options: .regularExpression)
            .replacingOccurrences(of: pausedFillerPattern, with: "", options: .regularExpression)
            .replacingOccurrences(of: trailingFillerPattern, with: "", options: .regularExpression)
    }

    private static func collapseWhitespace(in text: String) -> String {
        text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    }

    /// Dropping a filler between two marks ("很多，然后。") or joining two segments can leave a
    /// comma beside a stronger mark. The comma adds nothing there, so the stronger mark is kept.
    private static func collapseRedundantChinesePunctuation(in text: String) -> String {
        text
            .replacingOccurrences(of: #"[，、]+(?=[。！？；：])"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"(?<=[。！？；：])[，、]+"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"([，、])[，、]+"#, with: "$1", options: .regularExpression)
    }

    private static func normalizeChineseScript(
        in text: String,
        preference: ChineseScriptPreference
    ) -> String {
        switch preference {
        case .followModel:
            return text
        case .simplified:
            return text.applyingTransform(StringTransform("Traditional-Simplified"), reverse: false) ?? text
        case .traditional:
            return text.applyingTransform(StringTransform("Simplified-Traditional"), reverse: false) ?? text
        }
    }

    private static func normalizeChineseSpacing(in text: String) -> String {
        var normalized = text
        normalized = normalized.replacingOccurrences(of: #"\s+([，。！？：；、,.!?:;])"#, with: "$1", options: .regularExpression)
        // Full-width punctuation already carries its own spacing, so a space after it was never
        // spoken. Chunk joins used to leave one before the next clause ("使用。 或者是").
        normalized = normalized.replacingOccurrences(of: #"(?<=[，。！？：；、])[ \t]+"#, with: "", options: .regularExpression)
        normalized = normalized.replacingOccurrences(of: #"([（\(\[]) "#, with: "$1", options: .regularExpression)
        normalized = normalized.replacingOccurrences(of: #" ([）\)\]])"#, with: "$1", options: .regularExpression)

        // Written Chinese has no word spacing, so a space with a Han character on both sides was
        // never spoken — it is an artifact of where the decoder split the audio. Measured on a
        // 154s clip: chunked decoding introduced seven of these, unchunked decoding none.
        //
        // Both sides have to be Han. A space next to Latin text is doing real work in the mixed
        // sentences this app exists for ("用 GitHub Action 跑一遍"), and collapsing those would be
        // a worse defect than the one being fixed.
        normalized = normalized.replacingOccurrences(
            of: #"(?<=\p{Han})[ \t]+(?=\p{Han})"#,
            with: "",
            options: .regularExpression
        )
        return normalized
    }
}
