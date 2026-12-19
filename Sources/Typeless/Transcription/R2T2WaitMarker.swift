/// R2T2 was trained for live captions, where it ends with `|` to say that the last sound could still
/// be the start of something longer and it wants more audio before it writes that word.
///
/// In a live preview more audio does follow, so the marker is only hidden. A finished recording has
/// nothing more to give it, and the word it held back would be lost: the recording is decoded again
/// with a short silence after it, which tells the model that the speaker has stopped. See ADR-021.
enum R2T2WaitMarker {
    private static let marker = "|"

    /// The silence added before decoding again. On the benchmark clips that ended with the marker,
    /// 0.2 s still left 5 of 19 waiting, 0.5 s left 2, and longer silences did no better.
    static let silence = [Float](repeating: 0, count: R2T2Paths.sampleRate / 2)

    static func isWaiting(_ text: String) -> Bool { text.hasSuffix(marker) }

    static func removed(from text: String) -> String {
        var text = text
        while isWaiting(text) {
            text.removeLast(marker.count)
            while text.last?.isWhitespace == true { text.removeLast() }
        }
        return text
    }
}
