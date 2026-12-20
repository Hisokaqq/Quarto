import Foundation

/// Identifies which synthesis engine produced a buffer or is configured for a language.
enum TTSEngineKind: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case kokoro
    case supertonic3
    case systemFallback

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .kokoro: "Kokoro-82M"
        case .supertonic3: "Supertonic-3"
        case .systemFallback: "System Fallback"
        }
    }

    var shortBadgeName: String {
        switch self {
        case .kokoro: "Kokoro"
        case .supertonic3: "Supertonic-3"
        case .systemFallback: "System Fallback"
        }
    }
}

/// Standardized voice descriptor exposed in pickers (English & German only).
struct TTSVoice: Sendable, Equatable, Hashable, Identifiable, Codable {
    let id: String
    let displayName: String
    let language: TextLanguage
    let engine: TTSEngineKind
    let accentLabel: String?

    init(
        id: String,
        displayName: String,
        language: TextLanguage,
        engine: TTSEngineKind,
        accentLabel: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.language = language
        self.engine = engine
        self.accentLabel = accentLabel
    }
}

/// Request passed to any `TTSEngine` implementation.
struct TTSSynthesisRequest: Sendable, Equatable {
    let text: String
    let language: TextLanguage
    let voiceID: String
    let chunkIndex: Int

    init(
        text: String,
        language: TextLanguage,
        voiceID: String,
        chunkIndex: Int = 0
    ) {
        self.text = text
        self.language = language
        self.voiceID = voiceID
        self.chunkIndex = chunkIndex
    }
}

/// Standardized mono Float32 PCM audio returned by all `TTSEngine` implementations.
struct SynthesizedAudio: Sendable, Equatable {
    /// Mono Float32 PCM samples in [-1, 1].
    let samples: [Float]
    /// Sample rate in Hz (e.g., 24_000 for Kokoro-82M, 44_100 for Supertonic-3).
    let sampleRate: Double
    /// Duration in seconds.
    let duration: TimeInterval
    /// Engine that generated these samples.
    let engineKind: TTSEngineKind

    init(
        samples: [Float],
        sampleRate: Double,
        duration: TimeInterval? = nil,
        engineKind: TTSEngineKind
    ) {
        self.samples = samples
        self.sampleRate = sampleRate
        if let duration {
            self.duration = duration
        } else if sampleRate > 0 {
            self.duration = Double(samples.count) / sampleRate
        } else {
            self.duration = 0
        }
        self.engineKind = engineKind
    }
}

enum TTSEngineError: Error, LocalizedError, Sendable, Equatable {
    case modelNotDownloaded(TTSEngineKind)
    case unsupportedLanguage(TextLanguage, engine: TTSEngineKind)
    case emptyText
    case synthesisFailed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .modelNotDownloaded(let engine):
            return "\(engine.displayName) model weights are not downloaded yet."
        case .unsupportedLanguage(let language, let engine):
            return "\(engine.displayName) does not support \(language.displayName)."
        case .emptyText:
            return "Cannot synthesize empty text."
        case .synthesisFailed(let reason):
            return "Speech synthesis failed: \(reason)"
        case .cancelled:
            return "Speech synthesis was cancelled."
        }
    }
}

/// Model-agnostic synthesis contract allowing `SynthesisCoordinator` to schedule Kokoro-82M,
/// Supertonic-3, or test mocks behind one `Sendable` interface.
protocol TTSEngine: Sendable {
    var kind: TTSEngineKind { get }
    var supportedLanguages: Set<TextLanguage> { get }

    func isReady() async -> Bool
    func synthesize(_ request: TTSSynthesisRequest) async throws -> SynthesizedAudio
    func unload() async
}
