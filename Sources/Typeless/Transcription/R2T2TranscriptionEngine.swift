import Accelerate
import Foundation
@preconcurrency import llama

protocol R2T2Runtime: Sendable {
    /// `hotwords` is free text (usually a term list) the model treats as recognition context.
    func transcribe(
        samples: [Float],
        language: DictationRecognitionLanguage,
        hotwords: String
    ) async throws -> String
}

/// The prompt R2T2 was trained on: the Qwen3-ASR chat template, which carries context such as
/// hotwords in the system turn, puts only audio in the user turn, and forces a language by
/// pre-filling `language X<asr_text>` in the assistant turn. The template does not render user-turn
/// text, so an instruction there is text the model never saw in training.
/// https://huggingface.co/netease-youdao/Confucius4-R2T2 (chat_template.json)
enum R2T2Prompt {
    static func text(language: DictationRecognitionLanguage, hotwords: String) -> String {
        let system = hotwords.trimmingCharacters(in: .whitespacesAndNewlines)
        let forcedLanguage = switch language {
        case .mixed: ""
        case .chinese: "language Chinese<asr_text>"
        case .english: "language English<asr_text>"
        }
        return "<|im_start|>system\n\(system)<|im_end|>\n" +
            "<|im_start|>user\n<__media__><|im_end|>\n" +
            "<|im_start|>assistant\n\(forcedLanguage)"
    }
}

/// The R2T2 local engine.
///
/// llama.cpp currently gives NoType the Q4_K_M text model plus the Q8_0 audio projector, but does
/// not expose the R2T2/vLLM streaming-state API. While that native state API is pending, the engine
/// decodes bounded segments and reuses completed segments; only the current tail is previewed.
/// This keeps the product contract correct — no live insertion and one final output pipeline — and
/// leaves the runtime behind a small protocol so true stateful decoding can replace it later.
@MainActor
final class R2T2TranscriptionEngine: StreamingTranscriptionEngine, LocalModelReadinessReporting {
    nonisolated static let sampleRate = R2T2Paths.sampleRate
    nonisolated static let chunkDurationMilliseconds = R2T2Paths.chunkDurationMilliseconds
    nonisolated static let chunkSamples = sampleRate * chunkDurationMilliseconds / 1_000
    nonisolated static let executionProvider = "Metal"

    var onModelReadinessChange: ((LocalModelReadiness) -> Void)?

    private let modelInstaller: R2T2ModelInstalling
    private let makeRuntime: @Sendable (URL, URL) throws -> any R2T2Runtime
    private var runtime: (any R2T2Runtime)?
    private var loadingTask: Task<any R2T2Runtime, Error>?
    private var activeSession: R2T2AudioStream?
    /// The replay of the last dictation through pause decoding, while it runs.
    private var shadow: Task<Void, Never>?
    private let appState: AppState
    private let hotwordStore: HotwordStore

    var canStream: Bool { true }

    init(
        appState: AppState,
        modelInstaller: R2T2ModelInstalling = R2T2ModelInstaller(),
        makeRuntime: @escaping @Sendable (URL, URL) throws -> any R2T2Runtime = {
            try R2T2LlamaRuntime(modelURL: $0, projectorURL: $1)
        },
        hotwordStore: HotwordStore = .standard
    ) {
        self.appState = appState
        self.hotwordStore = hotwordStore
        self.modelInstaller = modelInstaller
        self.makeRuntime = makeRuntime
    }

    func transcribe(
        _ clip: RecordedAudioClip,
        language: DictationRecognitionLanguage,
        chineseScriptPreference: ChineseScriptPreference
    ) async throws -> TranscriptResult {
        let runtime = try await loadRuntime()
        let samples = try loadSamples(for: clip)
        guard samples.isEmpty == false else {
            return TranscriptResult(text: "", rawText: "")
        }

        let rawText = try await R2T2SegmentDecoder.transcribe(
            samples, runtime: runtime, language: language, hotwords: currentHotwords()
        )
        return Self.makeTranscriptResult(
            rawText,
            language: language,
            chineseScriptPreference: chineseScriptPreference
        )
    }

    func beginStreaming(
        language: DictationRecognitionLanguage,
        chineseScriptPreference: ChineseScriptPreference
    ) async throws -> @Sendable ([Float]) -> Void {
        guard activeSession == nil else {
            throw TranscriptionError.failed("R2T2 streaming session is already active")
        }

        // The dictation that is starting needs the model more than a measurement of the last one.
        shadow?.cancel()
        shadow = nil

        let runtime = try await loadRuntime()
        let sessionID = UUID()
        let session = R2T2StreamSession(
            runtime: runtime,
            language: language,
            chineseScriptPreference: chineseScriptPreference,
            hotwords: currentHotwords(),
            previewsEnabled: appState.showsVoiceOverlay && appState.showsLiveTranscript,
            keepsRecording: appState.shadowsPauseDecoding,
            onPreview: { [weak self] text in
                Task { @MainActor [weak self] in
                    guard let self, self.activeSession?.id == sessionID else { return }
                    self.liveTranscriptDidChange(text)
                }
            }
        )
        let stream = R2T2AudioStream(id: sessionID, session: session)
        activeSession = stream
        return { samples in stream.append(samples) }
    }

    func stopPreviews() async {
        await activeSession?.session.stopPreviews()
    }

    func finishStreaming() async throws -> TranscriptResult {
        guard let stream = activeSession else {
            throw TranscriptionError.failed("R2T2 streaming session is missing")
        }
        defer { activeSession = nil }
        let rawText = try await stream.finish()
        startShadow(of: stream.session, dictation: rawText)
        let result = Self.makeTranscriptResult(
            rawText,
            language: stream.session.language,
            chineseScriptPreference: stream.session.chineseScriptPreference
        )
        liveTranscriptDidChange(result.text)
        return result
    }

    func cancelStreaming() {
        activeSession?.cancel()
        activeSession = nil
    }

    /// Replays the dictation that just finished through pause decoding and logs how the two texts
    /// compare. Does nothing unless the session kept its recording.
    private func startShadow(of session: R2T2StreamSession, dictation: String) {
        guard let runtime else { return }
        // At the default priority: the sooner it is done, the less likely it is still holding the
        // model when the next dictation starts.
        shadow = Task.detached {
            let recording = await session.takeRecording()
            guard recording.isEmpty == false else { return }
            do {
                let report = try await R2T2PauseDecodingShadow.replay(
                    recording, dictation: dictation, runtime: runtime,
                    language: session.language, hotwords: session.hotwords
                )
                AppLogger.log("R2T2: shadow \(report.logLine)")
            } catch is CancellationError {
                AppLogger.log("R2T2: shadow cancelled by the next dictation")
            } catch {
                AppLogger.log("R2T2: shadow failed: \(error)")
            }
        }
    }

    func prewarm() async {
        do {
            _ = try await loadRuntime()
        } catch {
            AppLogger.log("R2T2: prewarm failed, model will load on first dictation instead: \(error)")
        }
    }

    private func loadRuntime() async throws -> any R2T2Runtime {
        if let runtime {
            onModelReadinessChange?(.ready)
            return runtime
        }

        if let loadingTask {
            onModelReadinessChange?(.preparing)
            do {
                let loaded = try await loadingTask.value
                runtime = loaded
                onModelReadinessChange?(.ready)
                return loaded
            } catch {
                let message = Self.readinessFailureMessage(for: error)
                onModelReadinessChange?(.failed(message))
                throw error
            }
        }

        onModelReadinessChange?(.preparing)
        let makeRuntime = self.makeRuntime
        // Deduplicate the entire preparation, including downloads and integrity verification.
        let task = Task { @MainActor [modelInstaller] in
            guard try await modelInstaller.installIfNeeded(progress: { message in
                AppLogger.log("R2T2: \(message)")
            }) != nil else {
                throw TranscriptionError.modelUnavailable("R2T2 is not installed. Retry model preparation.")
            }
            if let error = R2T2Paths.validationError() {
                throw TranscriptionError.modelUnavailable(error)
            }
            return try await Task.detached(priority: .userInitiated) {
                try makeRuntime(R2T2Paths.modelURL, R2T2Paths.projectorURL)
            }.value
        }
        loadingTask = task
        defer { loadingTask = nil }
        do {
            let loaded = try await task.value
            runtime = loaded
            onModelReadinessChange?(.ready)
            AppLogger.log("R2T2: verified model and projector loaded with Metal")
            return loaded
        } catch {
            onModelReadinessChange?(.failed(Self.readinessFailureMessage(for: error)))
            throw error
        }
    }

    private func loadSamples(for clip: RecordedAudioClip) throws -> [Float] {
        do {
            return try AudioSamplesLoader.loadSamplesTrimmingTrailingSilence(for: clip)
        } catch let error as TranscriptionError {
            throw error
        } catch {
            throw TranscriptionError.failed(
                "Could not load audio for R2T2: \(error.localizedDescription)"
            )
        }
    }

    /// Read per dictation, so edits to the hotword file apply without a restart.
    private func currentHotwords() -> String {
        let context = hotwordStore.promptContext()
        if context.isEmpty == false {
            AppLogger.log("R2T2: using \(context.split(separator: "\n").count - 1) hotwords")
        }
        return context
    }

    private func liveTranscriptDidChange(_ text: String) {
        AppLogger.log("R2T2: stable transcript length=\(text.count)")
        // The preview is display-only. DictationCoordinator remains the only place allowed to
        // touch the captured target or the clipboard.
        appState.setLiveTranscript(text)
    }

    private static func makeTranscriptResult(
        _ rawText: String,
        language: DictationRecognitionLanguage,
        chineseScriptPreference: ChineseScriptPreference
    ) -> TranscriptResult {
        let normalized = normalizeRawText(rawText)
        guard normalized.isEmpty == false else {
            return TranscriptResult(text: "", rawText: "")
        }
        let cleaned = TranscriptPostProcessor.clean(
            normalized,
            preferredLanguage: language,
            chineseScriptPreference: chineseScriptPreference
        )
        return TranscriptResult(text: cleaned, rawText: normalized)
    }

    nonisolated static func normalizeRawText(_ text: String) -> String {
        var normalized = text
            .replacingOccurrences(of: "<|im_end|>", with: "")
            .replacingOccurrences(of: "<|endoftext|>", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let marker = normalized.range(of: "<asr_text>", options: [.caseInsensitive]) {
            normalized = String(normalized[marker.upperBound...])
        } else if let languagePrefix = normalized.range(
            of: #"^language\s+[^<]+"#,
            options: [.regularExpression, .caseInsensitive]
        ) {
            normalized.removeSubrange(languagePrefix)
        }

        return normalized.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private nonisolated static func readinessFailureMessage(for error: Error) -> String {
        if case let TranscriptionError.modelUnavailable(message) = error {
            return message
        }
        return error.localizedDescription
    }
}

/// Reserve the full generation budget even for unusually long hotword lists. Count the tokenized
/// prompt including audio, since a limit on characters is not a limit on tokens.
enum R2T2DecodeBudget {
    static let outputTokens = 1_024
    static let initialContext = 2_048
    private static let maximumContext = 8_192

    static func contextSize(promptTokens: Int) throws -> Int {
        guard promptTokens < maximumContext - outputTokens else { throw R2T2DecodeError.limitReached }
        var size = initialContext
        while promptTokens + outputTokens >= size { size *= 2 }
        return size
    }
}

/// Not private, so the opt-in replay measurement can drive stream sessions with the real model.
final class R2T2LlamaRuntime: R2T2Runtime, @unchecked Sendable {
    private static let backendInitialized: Void = {
        llama_backend_init()
    }()

    private let model: OpaquePointer
    private var context: OpaquePointer
    private let projector: OpaquePointer
    private let vocabulary: OpaquePointer
    private let lock = NSLock()

    private static func makeContext(model: OpaquePointer, size: Int) -> OpaquePointer? {
        var params = llama_context_default_params()
        params.n_ctx = UInt32(size)
        params.n_batch = 2_048
        params.n_ubatch = 256
        params.n_threads = max(1, Int32(ProcessInfo.processInfo.activeProcessorCount / 2))
        params.n_threads_batch = params.n_threads
        return llama_init_from_model(model, params)
    }

    init(modelURL: URL, projectorURL: URL) throws {
        _ = Self.backendInitialized

        var modelParams = llama_model_default_params()
        modelParams.n_gpu_layers = -1 // Metal on Apple Silicon.
        guard let model = modelURL.path.withCString({ llama_model_load_from_file($0, modelParams) }) else {
            throw TranscriptionError.modelUnavailable("llama.cpp could not load the R2T2 GGUF model.")
        }
        self.model = model

        guard let context = Self.makeContext(model: model, size: R2T2DecodeBudget.initialContext) else {
            llama_model_free(model)
            throw TranscriptionError.modelUnavailable("llama.cpp could not create the R2T2 context.")
        }
        self.context = context

        var projectorParams = mtmd_context_params_default()
        projectorParams.use_gpu = true
        projectorParams.n_threads = llama_n_threads(context)
        guard let projector = projectorURL.path.withCString({
            mtmd_init_from_file($0, model, projectorParams)
        }) else {
            llama_free(context)
            llama_model_free(model)
            throw TranscriptionError.modelUnavailable("llama.cpp could not load the R2T2 Q8_0 audio projector.")
        }
        guard mtmd_support_audio(projector) else {
            mtmd_free(projector)
            llama_free(context)
            llama_model_free(model)
            throw TranscriptionError.modelUnavailable("The R2T2 projector does not advertise audio input support.")
        }

        guard let vocabulary = llama_model_get_vocab(model), llama_vocab_n_tokens(vocabulary) > 0 else {
            mtmd_free(projector)
            llama_free(context)
            llama_model_free(model)
            throw TranscriptionError.modelUnavailable("llama.cpp could not initialize the R2T2 decoder.")
        }
        self.projector = projector
        self.vocabulary = vocabulary
    }

    deinit {
        mtmd_free(projector)
        llama_free(context)
        llama_model_free(model)
    }

    func transcribe(
        samples: [Float],
        language: DictationRecognitionLanguage,
        hotwords: String
    ) async throws -> String {
        try transcribeSynchronously(samples: samples, language: language, hotwords: hotwords)
    }

    private func transcribeSynchronously(
        samples: [Float],
        language: DictationRecognitionLanguage,
        hotwords: String
    ) throws -> String {
        lock.lock()
        defer { lock.unlock() }
        guard samples.isEmpty == false else { return "" }

        try Task.checkCancellation()

        let prompt = R2T2Prompt.text(language: language, hotwords: hotwords)

        let bitmap = samples.withUnsafeBufferPointer { buffer in
            mtmd_bitmap_init_from_audio(buffer.count, buffer.baseAddress)
        }
        guard let bitmap else {
            throw TranscriptionError.failed("llama.cpp could not create an audio bitmap.")
        }
        defer { mtmd_bitmap_free(bitmap) }

        guard let chunks = mtmd_input_chunks_init() else {
            throw TranscriptionError.failed("llama.cpp could not tokenize the R2T2 prompt.")
        }
        defer { mtmd_input_chunks_free(chunks) }

        let tokenizeResult: Int32 = prompt.withCString { promptCString in
            var text = mtmd_input_text(
                text: promptCString,
                text_len: prompt.utf8.count,
                add_special: false,
                parse_special: true
            )
            let bitmaps: [OpaquePointer?] = [bitmap]
            return withUnsafePointer(to: &text) { textPointer in
                bitmaps.withUnsafeBufferPointer { bitmapBuffer in
                    mtmd_tokenize(
                        projector,
                        chunks,
                        textPointer,
                        bitmapBuffer.baseAddress,
                        bitmapBuffer.count
                    )
                }
            }
        }
        guard tokenizeResult == 0 else {
            throw TranscriptionError.failed("llama.cpp could not tokenize R2T2 audio (error \(tokenizeResult)).")
        }

        try Task.checkCancellation()
        let size = try R2T2DecodeBudget.contextSize(promptTokens: mtmd_helper_get_n_tokens(chunks))
        if size > llama_n_ctx(context) {
            // Grow under the decode lock. Keep the old context usable if allocation fails.
            guard let expanded = Self.makeContext(model: model, size: size) else {
                throw TranscriptionError.failed("llama.cpp could not expand the R2T2 context.")
            }
            llama_free(context)
            context = expanded
        }
        // llama.h: clearing metadata invalidates every KV position without zero-filling the
        // entire backing buffer on each preview. Every independent prompt starts at position 0.
        llama_memory_clear(llama_get_memory(context), false)
        var nPast: Int32 = 0
        let evalResult = mtmd_helper_eval_chunks(
            projector,
            context,
            chunks,
            nPast,
            0,
            Int32(llama_n_batch(context)),
            true,
            &nPast
        )
        guard evalResult == 0 else {
            throw TranscriptionError.failed("llama.cpp could not evaluate R2T2 audio (error \(evalResult)).")
        }

        // Decode bytes only after the full sequence: a UTF-8 character can span tokens.
        var tokens: [llama_token] = []
        let vocabularySize = vDSP_Length(llama_vocab_n_tokens(vocabulary))
        for _ in 0..<R2T2DecodeBudget.outputTokens {
            try Task.checkCancellation()
            // Greedy decoding only needs the first maximum. Accelerate reads llama's logits
            // directly, avoiding a temporary candidate array for every generated token.
            guard let logits = llama_get_logits_ith(context, -1) else {
                throw TranscriptionError.failed("llama.cpp returned no R2T2 logits.")
            }
            var value: Float = 0
            var index: vDSP_Length = 0
            vDSP_maxvi(logits, 1, &value, &index, vocabularySize)
            let token = llama_token(index)
            if llama_vocab_is_eog(vocabulary, token) {
                return try detokenize(tokens)
            }
            tokens.append(token)
            var mutableToken = token
            let result = withUnsafeMutablePointer(to: &mutableToken) {
                llama_decode(context, llama_batch_get_one($0, 1))
            }
            guard result == 0 else {
                throw TranscriptionError.failed("llama.cpp failed while decoding R2T2 text.")
            }
        }
        // Never return an apparently successful but truncated transcript.
        throw R2T2DecodeError.limitReached
    }

    private func detokenize(_ tokens: [llama_token]) throws -> String {
        guard !tokens.isEmpty else { return "" }
        // llama_detokenize returns the negative required byte count for an undersized buffer.
        // https://github.com/ggml-org/llama.cpp/blob/b11102/include/llama.h
        let required = tokens.withUnsafeBufferPointer {
            llama_detokenize(vocabulary, $0.baseAddress, Int32($0.count), nil, 0, true, false)
        }
        guard required < 0 else { return "" }
        var bytes = [CChar](repeating: 0, count: Int(-required))
        let count = tokens.withUnsafeBufferPointer { tokens in
            bytes.withUnsafeMutableBufferPointer { buffer in
                llama_detokenize(vocabulary, tokens.baseAddress, Int32(tokens.count),
                                 buffer.baseAddress, Int32(buffer.count), true, false)
            }
        }
        guard count >= 0 else {
            throw TranscriptionError.failed("R2T2 could not decode the transcript bytes.")
        }
        return String(decoding: bytes.prefix(Int(count)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
    }
}
