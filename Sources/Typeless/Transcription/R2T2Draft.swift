import llama

/// The text an earlier decode of the same recording gave, offered to the next decode as a guess.
///
/// Decoding normally takes one pass through the model per token. A live preview has usually written
/// most of the text before the user presses stop, so the next decode hands that text back a stretch
/// at a time and has the model check the whole stretch in one pass. The model still chooses every
/// token: the guess is dropped from the first one it disagrees with. See ADR-019.
struct R2T2Draft {
    /// Tokens checked in one pass. Longer stretches were no faster on the benchmark recordings.
    static let maximumGuess = 32

    /// How far from the expected place to look for the text again after the two differ, in tokens.
    private static let searchBehind = 8
    private static let searchAhead = 16

    private let tokens: [llama_token]
    /// The draft token expected to be chosen next.
    private var cursor = 0

    init(_ tokens: [llama_token] = []) {
        self.tokens = tokens
    }

    /// The draft's continuation after `chosen`, or nothing when the draft does not contain `chosen`
    /// near the expected place.
    mutating func guess(after chosen: llama_token, limit: Int) -> ArraySlice<llama_token> {
        guard let match = position(of: chosen) else {
            // One word was probably replaced by another. Expect the text to line up again after it.
            cursor = min(cursor + 1, tokens.count)
            return []
        }
        cursor = match + 1
        return tokens[cursor...].prefix(max(0, min(limit, Self.maximumGuess)))
    }

    /// The model chose the first `count` guessed tokens itself.
    mutating func confirm(_ count: Int) {
        cursor += count
    }

    private func position(of token: llama_token) -> Int? {
        if cursor < tokens.count, tokens[cursor] == token { return cursor }
        let nearby = max(0, cursor - Self.searchBehind)..<min(tokens.count, cursor + Self.searchAhead)
        return nearby.filter { tokens[$0] == token }.min { abs($0 - cursor) < abs($1 - cursor) }
    }
}
