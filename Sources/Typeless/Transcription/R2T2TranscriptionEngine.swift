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

    func prewarm(language: DictationRecognitionLanguage, chineseScriptPreference: ChineseScriptPreference) async {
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
            return try AudioSamplesLoader.loadSamples(for: clip)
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
    /// What `context` still holds of the last prompt, for the next decode to continue from.
    private var evaluated = Evaluated()
    /// The last transcript, and how its recording began: later decodes of the same recording start
    /// with the same samples.
    private var previous: (opening: [Float], tokens: [llama_token]) = ([], [])
    private static let openingSamples = R2T2TranscriptionEngine.chunkSamples

    private struct Evaluated {
        /// The text before the audio. It only changes with the hotword list: a forced language
        /// comes after the audio (see `R2T2Prompt`).
        var prefix: [llama_token] = []
        var audio = R2T2AudioBlocks()
        /// The position after each audio block.
        var blockEnds: [llama_pos] = []
    }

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
            evaluated = Evaluated()
        }

        let position = try evaluate(chunks, of: samples)
        let opening = Array(samples.prefix(Self.openingSamples))
        let tokens = try generate(
            from: position,
            draft: R2T2Draft(previous.opening == opening ? previous.tokens : [])
        )
        previous = (opening, tokens)
        // Decode bytes only after the full sequence: a UTF-8 character can span tokens.
        return try detokenize(tokens)
    }

    /// Runs the prompt through the model and returns the position after it. What the last decode
    /// evaluated is kept up to the first difference: the text before the audio, then every audio
    /// block that has not changed since. Everything after that is dropped.
    private func evaluate(_ chunks: OpaquePointer, of samples: [Float]) throws -> llama_pos {
        let memory = llama_get_memory(context)
        let prefix = Self.textTokens(mtmd_input_chunks_get(chunks, 0))
        let audio = R2T2AudioBlocks(samples)
        var kept = Evaluated()
        var first = 0
        if prefix.isEmpty == false, prefix == evaluated.prefix {
            kept.prefix = prefix
            kept.blockEnds = Array(evaluated.blockEnds.prefix(audio.shared(with: evaluated.audio)))
            first = 1 + kept.blockEnds.count
        }
        var position = kept.blockEnds.last ?? llama_pos(kept.prefix.count)
        // Until the whole prompt has been evaluated, an error leaves nothing to continue from.
        evaluated = Evaluated()
        if first == 0 || llama_memory_seq_rm(memory, 0, position, -1) == false {
            // llama.h: clearing metadata invalidates every KV position without zero-filling the
            // entire backing buffer.
            llama_memory_clear(memory, false)
            kept = Evaluated()
            position = 0
            first = 0
        }

        let count = mtmd_input_chunks_size(chunks)
        for index in first..<count {
            let chunk = mtmd_input_chunks_get(chunks, index)
            let result = mtmd_helper_eval_chunk_single(
                projector, context, chunk, position, 0,
                Int32(llama_n_batch(context)), index == count - 1, &position
            )
            guard result == 0 else {
                throw TranscriptionError.failed("llama.cpp could not evaluate R2T2 audio (error \(result)).")
            }
            if mtmd_input_chunk_get_type(chunk) == MTMD_INPUT_CHUNK_TYPE_AUDIO { kept.blockEnds.append(position) }
        }
        kept.prefix = prefix
        kept.audio = audio
        evaluated = kept
        return position
    }

    private static func textTokens(_ chunk: OpaquePointer?) -> [llama_token] {
        guard let chunk, mtmd_input_chunk_get_type(chunk) == MTMD_INPUT_CHUNK_TYPE_TEXT else { return [] }
        var count = 0
        return Array(UnsafeBufferPointer(start: mtmd_input_chunk_get_tokens_text(chunk, &count), count: count))
    }

    /// Greedy decoding from the evaluated prompt to the end of the transcript.
    private func generate(from start: llama_pos, draft: R2T2Draft) throws -> [llama_token] {
        let memory = llama_get_memory(context)
        var batch = llama_batch_init(Int32(1 + R2T2Draft.maximumGuess), 0, 1)
        defer { llama_batch_free(batch) }

        func decode(_ tokens: [llama_token], at position: llama_pos) throws {
            batch.n_tokens = Int32(tokens.count)
            for (offset, token) in tokens.enumerated() {
                batch.token[offset] = token
                batch.pos[offset] = position + llama_pos(offset)
                batch.n_seq_id[offset] = 1
                batch.seq_id[offset]![0] = 0
                batch.logits[offset] = 1
            }
            guard llama_decode(context, batch) == 0 else {
                evaluated = Evaluated()
                throw TranscriptionError.failed("llama.cpp failed while decoding R2T2 text.")
            }
        }

        var draft = draft
        var tokens: [llama_token] = []
        var position = start
        var next = try choice(at: -1)
        while tokens.count < R2T2DecodeBudget.outputTokens {
            try Task.checkCancellation()
            if llama_vocab_is_eog(vocabulary, next.token) { return tokens }
            tokens.append(next.token)

            let guess = Array(draft.guess(after: next.token, limit: R2T2DecodeBudget.outputTokens - tokens.count))
            try decode([next.token] + guess, at: position)
            position += 1
            next = try choice(at: 0)
            var confirmed = 0
            while confirmed < guess.count, next.isClear, next.token == guess[confirmed] {
                tokens.append(next.token)
                confirmed += 1
                next = try choice(at: Int32(confirmed))
            }
            draft.confirm(confirmed)
            position += llama_pos(confirmed)

            if guess.isEmpty == false, next.isClear == false {
                // Too close to call from a shared pass. Decide it the way it is without a draft.
                llama_memory_seq_rm(memory, 0, position - 1, -1)
                try decode([tokens[tokens.count - 1]], at: position - 1)
                next = try choice(at: 0)
            } else if confirmed < guess.count {
                llama_memory_seq_rm(memory, 0, position, -1)
            }
        }
        // Never return an apparently successful but truncated transcript.
        throw R2T2DecodeError.limitReached
    }

    /// The model's first choice after one token of the last batch.
    private struct Choice {
        /// Metal rounds differently when it evaluates several tokens in one pass. Over the benchmark
        /// recordings that moved the lead by at most 0.17, so a larger lead cannot change hands.
        static let clearLead: Float = 0.5

        let token: llama_token
        /// How far its score is ahead of the second choice.
        let lead: Float
        var isClear: Bool { lead >= Self.clearLead }
    }

    private func choice(at index: Int32) throws -> Choice {
        guard let logits = llama_get_logits_ith(context, index) else {
            throw TranscriptionError.failed("llama.cpp returned no R2T2 logits.")
        }
        // Greedy decoding only needs the first maximum. Accelerate reads llama's logits directly,
        // avoiding a temporary candidate array for every generated token.
        let count = vDSP_Length(llama_vocab_n_tokens(vocabulary))
        var best: Float = 0
        var position: vDSP_Length = 0
        vDSP_maxvi(logits, 1, &best, &position, count)
        logits[Int(position)] = -.infinity
        var second: Float = 0
        vDSP_maxv(logits, 1, &second, count)
        logits[Int(position)] = best
        return Choice(token: llama_token(position), lead: best - second)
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
