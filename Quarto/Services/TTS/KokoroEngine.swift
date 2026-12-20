import FluidAudioTTS
import Foundation

/// Local neural English TTS adapter wrapping FluidAudio's `KokoroAneManager(version: .v3)`
/// (24 kHz mono Float32 PCM). Strictly English-only — German text is never routed here.
actor KokoroEngine: TTSEngine {
    nonisolated let kind: TTSEngineKind = .kokoro
    nonisolated let supportedLanguages: Set<TextLanguage> = [.english]

    private let modelManager: ModelManager
    private var manager: KokoroAneManager?
    private var isInitialized = false

    /// Available US & British English Kokoro-82M voices (filtered from `KokoroAneConstants.englishVoices`
    /// to expose only English presets in the UI).
    static let availableVoices: [TTSVoice] = {
        let englishPrefixes = ["af_", "am_", "bf_", "bm_"]
        return KokoroAneConstants.englishVoices
            .filter { id in englishPrefixes.contains { id.hasPrefix($0) } }
            .sorted()
            .map { id in
                TTSVoice(
                    id: id,
                    displayName: formattedVoiceName(for: id),
                    language: .english,
                    engine: .kokoro,
                    accentLabel: accentLabel(for: id)
                )
            }
    }()

    static let defaultVoiceID: String = KokoroAneConstants.defaultVoice

    init(modelManager: ModelManager) {
        self.modelManager = modelManager
    }

    func isReady() async -> Bool {
        await modelManager.isModelReadyOnDisk(.kokoroV3)
    }

    func synthesize(_ request: TTSSynthesisRequest) async throws -> SynthesizedAudio {
        guard request.language == .english else {
            throw TTSEngineError.unsupportedLanguage(request.language, engine: .kokoro)
        }

        let trimmed = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TTSEngineError.emptyText
        }

        guard await modelManager.isModelReadyOnDisk(.kokoroV3) else {
            throw TTSEngineError.modelNotDownloaded(.kokoro)
        }

        try Task.checkCancellation()

        let activeManager = try await ensureLoadedManager()
        try Task.checkCancellation()

        let voiceID = Self.sanitizedVoiceID(request.voiceID)
        do {
            let result = try await activeManager.synthesizeDetailed(
                text: trimmed,
                voice: voiceID,
                speed: KokoroAneConstants.defaultSpeed
            )
            try Task.checkCancellation()
            guard !result.samples.isEmpty else {
                throw TTSEngineError.synthesisFailed("Kokoro returned empty audio.")
            }
            return SynthesizedAudio(
                samples: result.samples,
                sampleRate: Double(result.sampleRate),
                duration: result.durationSeconds,
                engineKind: .kokoro
            )
        } catch is CancellationError {
            throw CancellationError()
        } catch let engineError as TTSEngineError {
            throw engineError
        } catch {
            throw TTSEngineError.synthesisFailed(error.localizedDescription)
        }
    }

    func unload() async {
        if let manager {
            await manager.cleanup()
        }
        manager = nil
        isInitialized = false
    }

    // MARK: - Private Helpers

    private func ensureLoadedManager() async throws -> KokoroAneManager {
        if let manager, isInitialized {
            return manager
        }
        let modelsRoot = modelManager.modelsRootDirectory
        let created = KokoroAneManager(
            variant: .english,
            defaultVoice: Self.defaultVoiceID,
            directory: modelsRoot,
            computeUnits: .default,
            version: .v3,
            vocoderPrecision: .automatic,
            foldedGenerator: true
        )
        try await created.initialize()
        self.manager = created
        self.isInitialized = true
        return created
    }

    private static func sanitizedVoiceID(_ candidate: String) -> String {
        if availableVoices.contains(where: { $0.id == candidate }) {
            return candidate
        }
        return defaultVoiceID
    }

    private static func formattedVoiceName(for id: String) -> String {
        let parts = id.split(separator: "_", maxSplits: 1)
        guard parts.count == 2 else { return id }
        let name = parts[1].prefix(1).uppercased() + parts[1].dropFirst()
        let gender = parts[0].hasSuffix("f") ? "Female" : "Male"
        return "\(name) (\(gender))"
    }

    private static func accentLabel(for id: String) -> String {
        if id.hasPrefix("a") { return "US" }
        if id.hasPrefix("b") { return "UK" }
        return "EN"
    }
}
