import Foundation

enum R2T2DecodeError: Error {
    case limitReached
}

/// Each committed segment is decoded once. Over-limit segments are retried in smaller pieces;
/// a failed retry fails the whole dictation instead of inserting a silently incomplete result.
enum R2T2SegmentDecoder {
    static let maximumSamples = Int(AudioChunker.maximumChunkDuration) * R2T2Paths.sampleRate

    static func ranges(for samples: [Float]) -> [Range<Int>] {
        let vad = AudioEnergyVAD()
        return AudioChunker.chunkRanges(
            levels: vad.decibelsBelowFullScale(in: samples), totalSamples: samples.count,
            samplesPerFrame: vad.frameLengthSamples, sampleRate: R2T2Paths.sampleRate
        )
    }

    /// What the model can tell from a recording that is still going on. The text may end with the
    /// `R2T2WaitMarker`. `samples` must fit in a single decode.
    static func preview(
        _ samples: [Float], runtime: any R2T2Runtime, language: DictationRecognitionLanguage,
        hotwords: String
    ) async throws -> String {
        func text(in language: DictationRecognitionLanguage) async throws -> String {
            R2T2TranscriptionEngine.normalizeRawText(
                try await runtime.transcribe(samples: samples, language: language, hotwords: hotwords)
            )
        }
        let detected = try await text(in: language)
        guard language == .mixed, detected.isEmpty else { return detected }
        // Left to find the language itself, R2T2 sometimes ends before the first word. Told the
        // language it writes the words, English ones too, and still nothing for silence (ADR-023).
        return try await text(in: .chinese)
    }

    /// The whole text of audio that nothing follows.
    static func transcribe(
        _ samples: [Float], runtime: any R2T2Runtime, language: DictationRecognitionLanguage,
        hotwords: String
    ) async throws -> String {
        guard !samples.isEmpty else { return "" }
        // Under the single-decode limit there is no split to find. Pass through the same storage.
        if samples.count <= Int(AudioChunker.singleDecodeLimit * Double(R2T2Paths.sampleRate)) {
            return try await decode(samples, runtime: runtime, language: language, hotwords: hotwords)
        }
        var parts: [String] = []
        for range in ranges(for: samples) {
            parts.append(try await decode(Array(samples[range]), runtime: runtime, language: language, hotwords: hotwords))
        }
        return join(parts)
    }

    private static func decode(
        _ samples: [Float], runtime: any R2T2Runtime, language: DictationRecognitionLanguage,
        hotwords: String
    ) async throws -> String {
        try Task.checkCancellation()
        do {
            let text = try await preview(samples, runtime: runtime, language: language, hotwords: hotwords)
            guard R2T2WaitMarker.isWaiting(text) else { return text }
            let completed = R2T2WaitMarker.removed(from: try await preview(
                samples + R2T2WaitMarker.silence, runtime: runtime, language: language, hotwords: hotwords
            ))
            let kept = R2T2WaitMarker.removed(from: text)
            AppLogger.log("R2T2: decoded again after a wait marker, length=\(kept.count) now=\(completed.count)")
            return completed.isEmpty ? kept : completed
        } catch R2T2DecodeError.limitReached {
            guard samples.count > R2T2Paths.sampleRate else {
                throw TranscriptionError.failed("R2T2 reached its decoding limit. No incomplete text was inserted. Please retry a shorter recording.")
            }
            let middle = samples.count / 2
            let left = try await decode(Array(samples[..<middle]), runtime: runtime, language: language, hotwords: hotwords)
            let right = try await decode(Array(samples[middle...]), runtime: runtime, language: language, hotwords: hotwords)
            return join([left, right])
        }
    }

    static func join(_ parts: [String]) -> String {
        TranscriptSegmentJoiner.join(parts)
    }
}

/// A single consumer preserves microphone order and drains every accepted chunk before finalizing.
/// No per-callback Tasks can overtake the stop event.
/// https://developer.apple.com/documentation/swift/asyncstream/continuation
final class R2T2AudioStream: Sendable {
    let id: UUID
    let session: R2T2StreamSession
    private let continuation: AsyncStream<[Float]>.Continuation
    private let consumer: Task<Void, Never>

    init(id: UUID = UUID(), session: R2T2StreamSession) {
        self.id = id
        self.session = session
        let (stream, continuation) = AsyncStream<[Float]>.makeStream()
        self.continuation = continuation
        consumer = Task {
            for await samples in stream {
                await session.append(samples)
            }
        }
    }

    func append(_ samples: [Float]) { continuation.yield(samples) }

    func finish() async throws -> String {
        continuation.finish()
        await consumer.value
        return try await session.finish()
    }

    func cancel() {
        continuation.finish()
        consumer.cancel()
        Task { await session.cancel() }
    }
}

/// When a streaming session decodes while the user is still talking.
///
/// The wait after stop is the decode still owed at that moment. A pause is the one point where
/// that decode can be done early without guessing what comes next: the audio up to the pause is
/// complete. If speech continues, the decoded pause becomes a finished segment and stop owes only
/// what came after it; if nothing follows, the decoded pause is the final text.
///
/// All of that rests on finding the pause. A pause that is really quiet speech discards whatever
/// was said after it, so dictation does not decode at pauses until `StreamingVoiceActivity` has
/// been shown to find them in real dictations. See ADR-015.
struct R2T2StreamPolicy: Sendable {
    /// Silence after speech that starts a decode of the audio so far. The decode covers the speech
    /// plus this much silence, which is the padding `TrailingSilenceTrimmer` keeps for a trailing
    /// consonant below the energy threshold. `nil` decodes only at the segment limit and at stop.
    var pauseDuration: TimeInterval?

    /// A decoded pause shorter than this is not committed, so short stretches keep being decoded
    /// together with what follows. Short segments are where the recognizer is least accurate.
    var minimumSegmentDuration: TimeInterval

    /// Speech heard after a decoded pause before that pause is committed. A shorter sound, such as
    /// the key click of the stop shortcut, commits nothing and is decoded with everything before it.
    var resumedSpeechDuration: TimeInterval

    /// Decoding at pauses, as measured in ADR-015. The replay measurement, the tests and
    /// `R2T2PauseDecodingShadow` use it; dictation does not.
    static let decodingAtPauses = R2T2StreamPolicy(
        pauseDuration: TrailingSilenceTrimmer.keptPadding,
        minimumSegmentDuration: 6,
        resumedSpeechDuration: 0.3
    )

    /// What dictation uses: decode at the segment limit and at stop, and never drop audio on the
    /// detector's word.
    static let standard: R2T2StreamPolicy = {
        var policy = decodingAtPauses
        policy.pauseDuration = nil
        return policy
    }()
}

actor R2T2StreamSession {
    /// The text there was once the recording had been decoded up to `samples`.
    struct Progress: Equatable, Sendable {
        let samples: Int
        let characters: Int
    }

    /// One decode of the first `count` samples of the uncommitted audio.
    private struct Work {
        enum Kind {
            /// The audio outgrew the segment limit; the result is committed.
            case segment
            /// The speaker paused; the result is reused at stop or committed when speech resumes.
            case pause
            /// Display only, for the live transcript.
            case preview
        }

        let count: Int
        let kind: Kind
        /// `generation` when the decode started. A commit moves the front of `samples`, so an
        /// older decode describes offsets that no longer exist.
        let generation: Int
    }

    let language: DictationRecognitionLanguage
    let chineseScriptPreference: ChineseScriptPreference
    let hotwords: String
    private let runtime: any R2T2Runtime
    private let policy: R2T2StreamPolicy
    private var previewsEnabled: Bool
    private let logsDiagnostics: Bool
    private let onPreview: @Sendable (String) -> Void
    private var samples: [Float] = []
    /// Shadow mode saves only audio about to leave the live buffer. At finish the remaining
    /// tail is handed over directly if no cut was made.
    private var recording: [Float]?
    private var voice = StreamingVoiceActivity()
    private var levels = FrameLevelStatistics()
    /// How far into the recording each decode reached and how much text there was by then, for
    /// the debug log: where in a dictation its words are, without the words.
    private(set) var progress: [Progress] = []
    /// Where the recording was cut into segments, in samples from its start.
    private(set) var cuts: [Int] = []
    /// How stop went, as the `R2T2: stop` log line words it. `nil` before `finish` returns.
    private(set) var stopSummary: String?
    private var committedSamples = 0
    private var completed: [String] = []
    /// The newest decode of the uncommitted audio's first `count` samples. A preview can end with
    /// the `R2T2WaitMarker`, and then it is not the final text even if it covers all the audio.
    private var cached: (count: Int, text: String, atPause: Bool)?
    private var lastPreviewCount = 0
    /// The pause already handed to the decoder, so one pause is decoded once.
    private var decodedPauseCount: Int?
    private var processingTask: Task<Void, Never>?
    private var processing: Work?
    private var generation = 0
    private var isFinishing = false
    private var isCancelled = false
    private var partialFailed = false
    private var decodeCount = 0
    private var decodeTime: Duration = .zero

    init(
        runtime: any R2T2Runtime,
        language: DictationRecognitionLanguage,
        chineseScriptPreference: ChineseScriptPreference,
        hotwords: String = "",
        policy: R2T2StreamPolicy = .standard,
        previewsEnabled: Bool = true,
        logsDiagnostics: Bool = true,
        keepsRecording: Bool = false,
        onPreview: @escaping @Sendable (String) -> Void = { _ in }
    ) {
        self.runtime = runtime
        self.language = language
        self.chineseScriptPreference = chineseScriptPreference
        self.hotwords = hotwords
        self.policy = policy
        self.previewsEnabled = previewsEnabled
        self.logsDiagnostics = logsDiagnostics
        self.onPreview = onPreview
        recording = keepsRecording ? [] : nil
    }

    func append(_ newSamples: [Float]) {
        guard !isCancelled, !isFinishing, !newSamples.isEmpty else { return }
        samples.append(contentsOf: newSamples)
        if logsDiagnostics { levels.append(newSamples) }
        voice.update(with: samples)
        commitPauseIfSpeechResumed()
        scheduleIfNeeded()
    }

    /// Keep accepting audio and committing segments while the microphone captures the ending.
    /// An in-flight preview can still be the final result until another buffer arrives.
    func stopPreviews() {
        previewsEnabled = false
        if let processing, processing.kind == .preview, processing.count < samples.count {
            processingTask?.cancel()
        }
    }

    /// Waits for every decode the audio so far has asked for, so a finished recording can be
    /// replayed faster than it was spoken and still be decoded at each of its pauses.
    func settle() async {
        while let processingTask { await processingTask.value }
    }

    /// After finish, hand the whole recording over once if the session was asked to keep it.
    func takeRecording() -> [Float] {
        guard stopSummary != nil else { return [] }
        defer { recording = nil }
        return recording ?? []
    }

    func finish() async throws -> String {
        guard !isCancelled else { throw CancellationError() }
        isFinishing = true
        let clock = ContinuousClock()
        let started = clock.now
        voice.flush(with: samples)
        var path = "decoded"
        if let processingTask, let processing {
            // A decode that started before stop is kept only when its result is still usable: a
            // segment commit always is, and so is one that covers all the speech there is. Any
            // other would be decoded only to be thrown away, so cancel it and start the final
            // decode now.
            if processing.generation == generation, processing.kind == .segment || covers(processing.count) {
                path = "awaited"
            } else {
                processingTask.cancel()
            }
            await processingTask.value
        }
        guard !isCancelled else { throw CancellationError() }
        defer {
            samples.removeAll(keepingCapacity: false)
            cached = nil
            completed.removeAll()
        }
        // A segment committed while waiting moved the front of the buffer.
        voice.flush(with: samples)
        let tailSamples = samples.count
        // `n/a` when the detector could not tell silence from speech, or heard no speech at all.
        let quiet = voice.knowsRoomNoise && voice.speechEnd != nil ? Self.seconds(voice.trailingSilence) : "n/a"
        var blocked = ""
        let tail: String
        if let cached, covers(cached.count), !R2T2WaitMarker.isWaiting(cached.text) {
            tail = cached.text
            if path != "awaited" { path = "reused" }
        } else {
            if let cached, cached.atPause {
                blocked = " voicedAfterCache=\(Self.seconds(voice.voicedSamples(from: cached.count)))s"
            }
            path = "decoded"
            let decodeStarted = clock.now
            tail = try await R2T2SegmentDecoder.transcribe(samples, runtime: runtime, language: language, hotwords: hotwords)
            decodeCount += 1
            decodeTime += clock.now - decodeStarted
        }
        guard !isCancelled else { throw CancellationError() }
        let summary = "path=\(path) tail=\(Self.seconds(tailSamples))s segments=\(completed.count) " +
            "finish=\((clock.now - started).wholeMilliseconds)ms quiet=\(quiet)s\(blocked) " +
            "decodes=\(decodeCount) decodeTime=\(decodeTime.wholeMilliseconds)ms"
        stopSummary = summary
        let result = R2T2SegmentDecoder.join(completed + [tail])
        if recording?.isEmpty == true {
            recording = samples
        } else {
            recording?.append(contentsOf: samples)
        }
        record(samples: committedSamples + tailSamples, characters: result.count)
        guard logsDiagnostics else { return result }
        AppLogger.log("R2T2: stop \(summary)")
        if let summary = levels.summary, let envelope = levels.envelope {
            AppLogger.log("R2T2: levels \(summary)")
            AppLogger.log("R2T2: envelope \(envelope)")
        }
        AppLogger.log("R2T2: progress " + progress.map { "\(Self.seconds($0.samples))s=\($0.characters)" }.joined(separator: " "))
        return result
    }

    func cancel() {
        isCancelled = true
        processingTask?.cancel()
        recording = nil
        samples.removeAll(keepingCapacity: false)
        cached = nil
        completed.removeAll()
    }

    /// Whether text decoded from the first `count` samples still stands for all the uncommitted
    /// audio: nothing arrived after it, or all that arrived is silence beyond the padding kept
    /// after speech. Audio the detector hears nothing in at all is never treated as covered.
    private func covers(_ count: Int) -> Bool {
        if count == samples.count { return true }
        guard let pause = policy.pauseDuration, let speechEnd = voice.speechEnd else { return false }
        return count >= speechEnd + Self.sampleCount(pause)
    }

    /// The end of a pause that is ready to decode and has not been decoded yet.
    private func pendingPauseCount() -> Int? {
        guard let pause = policy.pauseDuration, let speechEnd = voice.speechEnd else { return nil }
        let pauseSamples = Self.sampleCount(pause)
        guard voice.trailingSilence >= pauseSamples else { return nil }
        let count = speechEnd + pauseSamples
        return count == decodedPauseCount ? nil : count
    }

    /// Once the speaker continues past a decoded pause, that decode is final for its audio: the
    /// recognizer never sees later audio when decoding a segment, so nothing said afterwards could
    /// have changed it. An empty decode is not committed, because a segment that silently drops out
    /// of the middle of a dictation is worse than decoding that audio again with what follows.
    ///
    /// The noise floor may have moved since the pause was decoded, and what was within reach of a
    /// louder floor can be speech by a quieter one. The cut is made only where there is still a
    /// pause.
    private func commitPauseIfSpeechResumed() {
        guard let cached, cached.atPause, cached.text.isEmpty == false,
              cached.count >= Self.sampleCount(policy.minimumSegmentDuration),
              let pause = policy.pauseDuration,
              voice.voicedSamples(from: cached.count - Self.sampleCount(pause), upTo: cached.count) == 0,
              voice.voicedSamples(from: cached.count) >= Self.sampleCount(policy.resumedSpeechDuration)
        else { return }
        commit(cached.text, count: cached.count)
    }

    private func commit(_ text: String, count: Int) {
        completed.append(text)
        committedSamples += count
        cuts.append(committedSamples)
        recording?.append(contentsOf: samples.prefix(count))
        samples.removeFirst(count)
        voice.reset(with: samples)
        cached = nil
        lastPreviewCount = 0
        decodedPauseCount = nil
        generation += 1
    }

    private func scheduleIfNeeded() {
        guard !isFinishing, !isCancelled, !partialFailed else { return }
        let pause = pendingPauseCount()
        if let processing {
            // A stale display-only decode must not hold up final audio or a segment commit.
            if processing.kind == .preview,
               pause != nil || !previewsEnabled || samples.count > R2T2SegmentDecoder.maximumSamples {
                processingTask?.cancel()
            }
            return
        }
        let maximum = R2T2SegmentDecoder.maximumSamples
        let work: Work
        if samples.count > maximum {
            // Inspect at most one window, even if inference has fallen behind the microphone.
            let window = Array(samples.prefix(maximum + 1))
            work = Work(count: R2T2SegmentDecoder.ranges(for: window)[0].count, kind: .segment, generation: generation)
        } else if let pause {
            work = Work(count: pause, kind: .pause, generation: generation)
            decodedPauseCount = pause
            lastPreviewCount = pause
        } else {
            guard previewsEnabled, samples.count >= Self.nextPreview(after: lastPreviewCount) else { return }
            if policy.pauseDuration != nil {
                // Silence since the last decode would only be decoded to show the same text again.
                // And once the speaker may be pausing, a preview started now would still be running
                // when the pause decode is due, and its audio encoding cannot be cancelled part-way;
                // measured on an 8 s clip, that delayed the pause decode by about 0.5 s. Both lean
                // on the detector, so neither applies without pause decoding: a detector that took
                // speech for silence would freeze the live transcript.
                guard voice.voicedSamples(from: lastPreviewCount) > 0, voice.trailingSilence == 0 else { return }
            }
            work = Work(count: samples.count, kind: .preview, generation: generation)
            lastPreviewCount = samples.count
        }
        let snapshot = Array(samples.prefix(work.count))
        processing = work
        processingTask = Task { [runtime, language, hotwords] in
            let clock = ContinuousClock()
            let started = clock.now
            do {
                let decode = work.kind == .preview ? R2T2SegmentDecoder.preview : R2T2SegmentDecoder.transcribe
                let text = try await decode(snapshot, runtime, language, hotwords)
                self.decoded(text, work: work, took: clock.now - started)
            } catch {
                self.failed(error)
            }
        }
    }

    /// Replaying an ever longer prefix costs more on every preview. Keep the first 320 ms preview
    /// and give the overlay another update after at most about seven seconds of new audio when
    /// decoding keeps up.
    ///
    /// A preview taken once an audio block is finished saves the decode at stop that block, so one
    /// that would come up to a second too early, or after it, is moved there.
    private static func nextPreview(after last: Int) -> Int {
        guard last > 0 else { return R2T2TranscriptionEngine.chunkSamples }
        let rate = R2T2Paths.sampleRate
        let next = last + min(6 * rate, max(2 * rate, last * 2 / 3))
        let finish = R2T2AudioBlocks.nextFinish(after: last)
        return next < finish - rate ? next : max(finish, last + 2 * rate)
    }

    private func decoded(_ text: String, work: Work, took: Duration) {
        processingTask = nil
        processing = nil
        decodeCount += 1
        decodeTime += took
        guard !isCancelled else { return }
        if work.generation == generation {
            switch work.kind {
            case .segment:
                commit(text, count: work.count)
            case .pause, .preview:
                cached = (work.count, text, work.kind == .pause)
                commitPauseIfSpeechResumed()
            }
            let text = R2T2SegmentDecoder.join(completed + (cached.map { [R2T2WaitMarker.removed(from: $0.text)] } ?? []))
            record(samples: committedSamples + (cached?.count ?? 0), characters: text.count)
            if !isFinishing { onPreview(text) }
        }
        if !isFinishing { scheduleIfNeeded() }
    }

    private func record(samples: Int, characters: Int) {
        // Stop can reuse a decode that already reached the end of the recording.
        guard progress.last?.samples != samples else { return }
        progress.append(Progress(samples: samples, characters: characters))
    }

    private func failed(_ error: Error) {
        processingTask = nil
        processing = nil
        if error is CancellationError {
            // Cancelled by stop, by cancel(), or to let a pause decode go first. None is a failure.
            if !isFinishing, !isCancelled { scheduleIfNeeded() }
            return
        }
        partialFailed = true
        if !isCancelled {
            AppLogger.log("R2T2: preview failed; finalization will retry the pending audio: \(error)")
        }
    }

    private static func sampleCount(_ duration: TimeInterval) -> Int {
        Int(duration * Double(R2T2Paths.sampleRate))
    }

    private static func seconds(_ sampleCount: Int) -> String {
        String(format: "%.2f", Double(sampleCount) / Double(R2T2Paths.sampleRate))
    }
}
