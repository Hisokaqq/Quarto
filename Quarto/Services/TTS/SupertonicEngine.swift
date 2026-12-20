import CoreML
import FluidAudioTTS
import Foundation

/// Local neural German & English TTS adapter wrapping FluidAudio's `Supertonic3Manager`
/// using the `v2` edge-padded Core ML bundles (`.aneBucketed(.int6)`, 44.1 kHz mono Float32 PCM)
/// and the 10 built-in voice presets (`F1`–`F5`, `M1`–`M5`).
actor SupertonicEngine: TTSEngine {
    nonisolated let kind: TTSEngineKind = .supertonic3
    nonisolated let supportedLanguages: Set<TextLanguage> = [.english, .german]

    private let modelManager: ModelManager
    private var manager: Supertonic3Manager?
    private var cachedVoiceStyles: [Supertonic3Voice: Supertonic3VoiceStyle] = [:]

    static func availableVoices(for language: TextLanguage) -> [TTSVoice] {
        Supertonic3Voice.allCases.map { voice in
            let isFemale = voice.rawValue.hasPrefix("F")
            let number = voice.rawValue.dropFirst()
            let label = isFemale ? "Female \(number) (\(voice.rawValue))" : "Male \(number) (\(voice.rawValue))"
            return TTSVoice(
                id: voice.rawValue,
                displayName: label,
                language: language,
                engine: .supertonic3,
                accentLabel: language.badgeText
            )
        }
    }

    static let defaultEnglishVoiceID: String = Supertonic3Voice.f1.rawValue
    static let defaultGermanVoiceID: String = Supertonic3Voice.m1.rawValue

    init(modelManager: ModelManager) {
        self.modelManager = modelManager
    }

    func isReady() async -> Bool {
        await modelManager.isModelReadyOnDisk(.supertonic3V2)
    }

    func synthesize(_ request: TTSSynthesisRequest) async throws -> SynthesizedAudio {
        guard supportedLanguages.contains(request.language) else {
            throw TTSEngineError.unsupportedLanguage(request.language, engine: .supertonic3)
        }

        let trimmed = request.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TTSEngineError.emptyText
        }

        guard await modelManager.isModelReadyOnDisk(.supertonic3V2) else {
            throw TTSEngineError.modelNotDownloaded(.supertonic3)
        }

        try Task.checkCancellation()

        let activeManager = try await ensureLoadedManager()
        let voice = Supertonic3Voice(name: request.voiceID) ?? .default
        let style = try await loadVoiceStyle(voice)

        try Task.checkCancellation()

        do {
            let output = try await activeManager.synthesize(
                text: trimmed,
                language: request.language.rawValue,
                style: style,
                totalSteps: Supertonic3Constants.defaultTotalSteps,
                speed: 1.0,
                silenceDuration: Supertonic3Constants.defaultSilenceDuration
            )
            try Task.checkCancellation()
            guard !output.samples.isEmpty else {
                throw TTSEngineError.synthesisFailed("Supertonic-3 returned empty audio.")
            }
            return SynthesizedAudio(
                samples: output.samples,
                sampleRate: Double(Supertonic3Constants.sampleRate),
                duration: TimeInterval(output.duration),
                engineKind: .supertonic3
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
        cachedVoiceStyles.removeAll()
    }

    // MARK: - Private Helpers

    private func ensureLoadedManager() async throws -> Supertonic3Manager {
        if let manager, await manager.isAvailable {
            return manager
        }
        let created = Supertonic3Manager(
            directory: modelManager.modelsRootDirectory,
            computeUnits: .cpuAndNeuralEngine,
            vectorEstimator: .default
        )
        try await created.initialize()
        self.manager = created
        return created
    }

    private func loadVoiceStyle(_ voice: Supertonic3Voice) async throws -> Supertonic3VoiceStyle {
        if let cached = cachedVoiceStyles[voice] {
            return cached
        }
        let style = try await Supertonic3ResourceDownloader.loadVoiceStyle(
            voice,
            directory: modelManager.modelsRootDirectory
        )
        cachedVoiceStyles[voice] = style
        return style
    }
}
