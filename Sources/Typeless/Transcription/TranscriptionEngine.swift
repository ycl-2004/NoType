@MainActor
protocol TranscriptionEngine {
    func transcribe(
        _ clip: RecordedAudioClip,
        language: DictationRecognitionLanguage,
        chineseScriptPreference: ChineseScriptPreference
    ) async throws -> TranscriptResult

    /// Loads whatever the first transcription with these settings would otherwise have to load. Best
    /// effort: failures are absorbed here so the real attempt can surface them with proper error
    /// handling.
    func prewarm(language: DictationRecognitionLanguage, chineseScriptPreference: ChineseScriptPreference) async

    /// Frees loaded models before the process exits. llama.cpp aborts in its exit-time Metal
    /// teardown while a model is still loaded, so quitting with R2T2 resident crashed NoType.
    func releaseResources()
}

@MainActor
protocol LocalModelReadinessReporting: AnyObject {
    var onModelReadinessChange: ((LocalModelReadiness) -> Void)? { get set }
}

/// An engine that can consume PCM while the microphone is still recording.
///
/// The sink is deliberately returned by `beginStreaming` instead of exposing an `append` method.
/// Audio callbacks arrive on AVAudioEngine's realtime thread, while the engine itself is owned by
/// the main actor. The returned sendable closure is the isolation boundary between those worlds.
@MainActor
protocol StreamingTranscriptionEngine: TranscriptionEngine {
    var canStream: Bool { get }

    func beginStreaming(
        language: DictationRecognitionLanguage,
        chineseScriptPreference: ChineseScriptPreference
    ) async throws -> @Sendable ([Float]) -> Void

    /// The recorder may still deliver the end of the last word after the overlay stops updating.
    func stopPreviews() async
    func finishStreaming() async throws -> TranscriptResult
    func cancelStreaming()
}

extension TranscriptionEngine {
    func prewarm(language: DictationRecognitionLanguage, chineseScriptPreference: ChineseScriptPreference) async {}
    func releaseResources() {}
}
