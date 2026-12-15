import Foundation

/// Tells silence from speech by the recording's own levels instead of a fixed one.
///
/// The noise floor is the loudest frame of the quietest half-second heard so far: a stretch that
/// long with nothing loud in it is the room. It is believed only once a second's worth of frames
/// have been well above it, so the quietest half-second of someone who has not paused yet is not
/// taken for the room, and neither is quiet speech that follows one loud click. Until then nothing
/// is called silence: a detector that cannot tell must never be the reason audio is dropped.
///
/// Levels are whole decibels below full scale, exactly as `R2T2: envelope` logs them, so a logged
/// dictation replays to the same decisions the app made. See ADR-015 for the measurements.
struct RoomNoiseGate {
    /// Anything quieter is reported as this.
    static let quietest = 99

    /// Frames in the stretch the floor is read from: 0.5 s, the shortest pause that is decoded.
    static let stretchFrames = 5

    /// A frame this far above the floor is evidence of speech, and this many of them make the
    /// floor believable.
    static let speechHeadroom = 20
    static let speechFrames = 10

    /// Room noise is not steady. A frame this close to the floor is still the room.
    static let silenceMargin = 10

    /// Frames heard at each level, indexed by decibels below full scale.
    private var heard = [Int](repeating: 0, count: quietest + 1)
    private var latest: [Int] = []
    private var floor: Int?

    /// Frames at least this far below full scale are silence. `nil` while the floor is unknown.
    /// Once set it only moves towards quieter levels, so a frame it calls speech stays speech.
    private(set) var silenceFrom: Int?

    static func decibelsBelowFullScale(_ level: Float) -> Int {
        guard level > 0 else { return quietest }
        return Int(min(Double(quietest), max(0, (-20 * log10(Double(level))).rounded())))
    }

    mutating func hear(_ decibels: Int) {
        heard[decibels] += 1
        latest.append(decibels)
        if latest.count > Self.stretchFrames { latest.removeFirst() }
        guard latest.count == Self.stretchFrames, let loudest = latest.min() else { return }
        let floor = max(self.floor ?? loudest, loudest)
        self.floor = floor
        let speech = floor >= Self.speechHeadroom ? heard[...(floor - Self.speechHeadroom)].reduce(0, +) : 0
        silenceFrom = speech >= Self.speechFrames ? floor - Self.silenceMargin : nil
    }

    func isSpeech(_ decibels: Int) -> Bool {
        silenceFrom.map { decibels < $0 } ?? true
    }
}
