import AVFoundation
import Foundation

protocol AudioRecording: Sendable {
    func startRecording() async throws
    /// Keeps recording for a moment after the user asked to stop, until the last word is in. Call it
    /// before `stopRecording` when the recording will be transcribed. A recording still shorter than
    /// `minimumDuration` is left as it is: waiting would make a mistrigger long enough to transcribe.
    func captureRestOfSpeech(minimumDuration: TimeInterval) async
    /// Ends the recording at once.
    func stopRecording() async throws -> RecordedAudioClip
    func recordingLevel(meteringEnabled: Bool) async -> Double
}

protocol StreamingAudioRecording: AudioRecording {
    func startRecording(onAudioChunk: @escaping @Sendable ([Float]) -> Void) async throws
}

extension AudioRecording {
    func captureRestOfSpeech(minimumDuration: TimeInterval) async {}
    func recordingLevel(meteringEnabled: Bool) async -> Double { 0 }
}

protocol StreamingAudioCapturing: Sendable {
    func start() throws
    func stop() throws -> TimeInterval?
    var currentLevel: Double { get }
}

// Recording and metering share one executor so stopping cannot race a meter read.
actor AudioRecorder: StreamingAudioRecording {
    typealias MakeStreamingCapture = @Sendable (@escaping @Sendable ([Float]) -> Void) throws -> any StreamingAudioCapturing

    /// The process-wide temporary directory is shared with every other app, so recordings live in
    /// a folder of our own. That makes leftover-clip cleanup safe to do by wiping the directory.
    static let clipDirectory: URL = FileManager.default.temporaryDirectory
        .appendingPathComponent("NoType", isDirectory: true)

    /// The longest a recording goes on after stop: the buffer that was being filled, plus the rest
    /// of one syllable.
    static let longestTail: Duration = .milliseconds(300)

    private var audioRecorder: AVAudioRecorder?
    private let recordingDirectory: URL
    private let makeStreamingCapture: MakeStreamingCapture
    private let longestTail: Duration
    private var streamingCapture: (any StreamingAudioCapturing)?
    private var tail: RecordingTail?
    private var isRecording: Bool { streamingCapture != nil || audioRecorder != nil }

    init(
        recordingDirectory: URL = AudioRecorder.clipDirectory,
        longestTail: Duration = AudioRecorder.longestTail,
        makeStreamingCapture: @escaping MakeStreamingCapture = {
            try StreamingAudioCapture(onAudioChunk: $0)
        }
    ) {
        self.recordingDirectory = recordingDirectory
        self.longestTail = longestTail
        self.makeStreamingCapture = makeStreamingCapture
    }

    func recordingLevel(meteringEnabled: Bool) -> Double {
        if let streamingCapture {
            return meteringEnabled ? streamingCapture.currentLevel : 0
        }

        guard let audioRecorder else { return 0 }
        if audioRecorder.isMeteringEnabled != meteringEnabled {
            audioRecorder.isMeteringEnabled = meteringEnabled
        }
        guard meteringEnabled else { return 0 }
        // Apple requires refreshing the meters before reading dBFS.
        // https://developer.apple.com/documentation/avfaudio/avaudiorecorder/updatemeters()
        audioRecorder.updateMeters()
        return Self.normalizedLevel(decibels: audioRecorder.averagePower(forChannel: 0))
    }

    /// The levels, in dBFS, that the waveform's lowest and highest bars stand for. Speech is nowhere
    /// near full scale: at the built-in microphone it is around -40, so a range that ran to 0 left
    /// the bars almost still. Room noise stays below the range. See ADR-009.
    static let waveformRange: ClosedRange<Double> = -55 ... -20

    static func normalizedLevel(decibels: Float) -> Double {
        guard decibels.isFinite else { return 0 }
        let range = waveformRange
        return min(1, max(0, (Double(decibels) - range.lowerBound) / (range.upperBound - range.lowerBound)))
    }

    /// Clears clips a previous run failed to delete, e.g. after a crash during transcription.
    static func removeOrphanedClips() {
        let fileManager = FileManager.default
        guard let leftovers = try? fileManager.contentsOfDirectory(
            at: clipDirectory,
            includingPropertiesForKeys: nil
        ) else {
            return
        }

        let clips = leftovers.filter { $0.pathExtension.lowercased() == "wav" }
        guard !clips.isEmpty else { return }

        for clip in clips {
            try? fileManager.removeItem(at: clip)
        }
        AppLogger.log("AudioRecorder: removed \(clips.count) orphaned clip(s) from \(clipDirectory.path)")
    }

    func startRecording() async throws {
        guard !isRecording else {
            AppLogger.log("AudioRecorder.startRecording: already recording")
            throw AudioSessionError.alreadyRecording
        }

        try FileManager.default.createDirectory(
            at: recordingDirectory,
            withIntermediateDirectories: true
        )
        let tempFileURL = recordingDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension("wav")

        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: 16_000,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false,
        ]

        let recorder = try AVAudioRecorder(url: tempFileURL, settings: settings)
        recorder.prepareToRecord()
        recorder.isMeteringEnabled = false

        guard recorder.record() else {
            AppLogger.log("AudioRecorder.startRecording: recorder.record() returned false")
            throw AudioSessionError.failedToPrepareRecorder
        }

        audioRecorder = recorder
        AppLogger.log("AudioRecorder.startRecording: recording to \(tempFileURL.path)")
    }

    func startRecording(onAudioChunk: @escaping @Sendable ([Float]) -> Void) async throws {
        guard !isRecording else {
            AppLogger.log("AudioRecorder.startRecording(streaming): already recording")
            throw AudioSessionError.alreadyRecording
        }

        let tail = RecordingTail()
        let capture = try makeStreamingCapture { samples in
            tail.hear(samples)
            onAudioChunk(samples)
        }
        try capture.start()
        streamingCapture = capture
        self.tail = tail
        AppLogger.log("AudioRecorder.startRecording(streaming): recording in memory")
    }

    func captureRestOfSpeech(minimumDuration: TimeInterval) async {
        guard let tail, tail.duration >= minimumDuration else { return }
        let clock = ContinuousClock()
        let requested = clock.now
        tail.stopRequested()
        while tail.isOver == false, clock.now - requested < longestTail {
            // Reaching the recording time limit stops from a task that is already cancelled.
            do { try await Task.sleep(for: .milliseconds(10)) } catch { break }
        }
        AppLogger.log(
            "AudioRecorder: kept recording \((clock.now - requested).wholeMilliseconds)ms after stop, " +
            "ended=\(tail.isOver ? "quiet" : "limit")"
        )
    }

    func stopRecording() async throws -> RecordedAudioClip {
        defer {
            tail = nil
            streamingCapture = nil
            audioRecorder = nil
        }
        let clip: RecordedAudioClip
        if let streamingCapture {
            clip = RecordedAudioClip(fileURL: nil, duration: try streamingCapture.stop())
        } else if let audioRecorder {
            // currentTime resets once the recorder stops, so read it while it is still running.
            clip = RecordedAudioClip(fileURL: audioRecorder.url, duration: audioRecorder.currentTime)
            audioRecorder.stop()
        } else {
            throw AudioSessionError.missingOutputFile
        }
        let duration = clip.duration.map { String(format: "%.2fs", $0) } ?? "unknown"
        AppLogger.log("AudioRecorder.stopRecording: finished recording, duration=\(duration)")
        return clip
    }
}

/// R2T2 receives the converted PCM directly. Only the offline recorder needs a WAV file.
private final class StreamingAudioCapture: StreamingAudioCapturing, @unchecked Sendable {
    private let engine = AVAudioEngine()
    private let inputNode: AVAudioInputNode
    private let converter: AVAudioConverter
    private let outputFormat: AVAudioFormat
    private let onAudioChunk: @Sendable ([Float]) -> Void
    private let lock = NSLock()
    private var stopped = false
    private var frameCount: AVAudioFramePosition = 0
    private var latestLevel = 0.0
    private var captureError: Error?

    init(onAudioChunk: @escaping @Sendable ([Float]) -> Void) throws {
        inputNode = engine.inputNode
        guard let outputFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: Double(AudioSamplesLoader.sampleRate),
            channels: 1,
            interleaved: false
        ) else {
            throw AudioSessionError.invalidInputFormat
        }
        self.outputFormat = outputFormat
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.channelCount > 0,
              let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw AudioSessionError.invalidInputFormat
        }
        self.converter = converter
        self.onAudioChunk = onAudioChunk
    }

    func start() throws {
        let inputFormat = inputNode.outputFormat(forBus: 0)
        let bufferSize = AVAudioFrameCount(max(256, Int(Double(inputFormat.sampleRate) * 0.02)))
        inputNode.installTap(onBus: 0, bufferSize: bufferSize, format: inputFormat) { [weak self] buffer, _ in
            self?.consume(buffer)
        }

        engine.prepare()
        do {
            try engine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            throw error
        }
    }

    func stop() throws -> TimeInterval? {
        lock.lock()
        guard !stopped else {
            let duration = durationLocked
            let error = captureError
            lock.unlock()
            if let error { throw AudioSessionError.captureFailed(error.localizedDescription) }
            return duration
        }
        stopped = true
        let duration = durationLocked
        let error = captureError
        lock.unlock()

        engine.stop()
        inputNode.removeTap(onBus: 0)
        if let error { throw AudioSessionError.captureFailed(error.localizedDescription) }
        return duration
    }

    var currentLevel: Double {
        lock.lock()
        defer { lock.unlock() }
        return latestLevel
    }

    private func consume(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped, captureError == nil else { return }

        let outputCapacity = AVAudioFrameCount(
            ceil(Double(buffer.frameLength) * outputFormat.sampleRate / buffer.format.sampleRate) + 1
        )
        guard let converted = AVAudioPCMBuffer(
            pcmFormat: outputFormat,
            frameCapacity: max(outputCapacity, 1)
        ) else {
            captureError = AudioSessionError.invalidInputFormat
            return
        }

        var consumed = false
        var conversionError: NSError?
        let status = converter.convert(to: converted, error: &conversionError) { _, inputStatus in
            guard !consumed else {
                inputStatus.pointee = .noDataNow
                return nil
            }
            consumed = true
            inputStatus.pointee = .haveData
            return buffer
        }

        guard status != .error, conversionError == nil else {
            captureError = conversionError ?? AudioSessionError.invalidInputFormat
            return
        }
        // A converter may buffer input without producing frames yet; this is not a failure.
        guard converted.frameLength > 0 else { return }
        guard let channelData = converted.floatChannelData else {
            captureError = AudioSessionError.invalidInputFormat
            return
        }

        let samples = Array(UnsafeBufferPointer(
            start: channelData[0],
            count: Int(converted.frameLength)
        ))
        frameCount += AVAudioFramePosition(converted.frameLength)
        let meanSquare = samples.reduce(Float.zero) { $0 + ($1 * $1) } / Float(samples.count)
        latestLevel = AudioRecorder.normalizedLevel(decibels: 20 * log10(max(meanSquare.squareRoot(), 0.00001)))
        // Publish under the same lock as stop(): once stop returns, every accepted chunk is queued.
        onAudioChunk(samples)
    }

    private var durationLocked: TimeInterval? {
        guard frameCount > 0 else { return nil }
        return Double(frameCount) / outputFormat.sampleRate
    }
}
