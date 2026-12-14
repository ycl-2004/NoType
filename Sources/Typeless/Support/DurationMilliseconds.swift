extension Duration {
    /// Rounded to whole milliseconds, for timing lines in the debug log.
    var wholeMilliseconds: Int {
        Int((self / .milliseconds(1)).rounded())
    }
}
