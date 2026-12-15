/// How the voice overlay types out a new batch of live text.
///
/// R2T2 hands over its live text a batch at a time, seconds apart, and a batch can rewrite words an
/// earlier one got wrong. What is already on show changes at once; what the batch adds appears a
/// little at a time, so the line reads as flowing instead of jumping. However much a batch adds, all
/// of it is on show within `duration`.
struct LiveTranscriptReveal: Equatable {
    static let duration: Duration = .milliseconds(500)
    /// A few new characters would crawl if they shared out the whole duration.
    static let longestPause: Duration = .milliseconds(40)
    /// More steps than this would be shorter than a frame of a 60 Hz display.
    static let mostSteps = 30

    /// Characters to show at once: as many as were on show, or all of a text that got shorter.
    let start: Int
    /// Characters on show after each step. The last is all of them; empty when nothing was added.
    let counts: [Int]
    /// The wait before each step.
    let pause: Duration

    init(shown: Int, total: Int) {
        let start = min(shown, total)
        let added = total - start
        let steps = min(added, Self.mostSteps)
        self.start = start
        counts = steps == 0 ? [] : (1...steps).map { start + added * $0 / steps }
        pause = steps == 0 ? .zero : min(Self.longestPause, Self.duration / steps)
    }
}
