@preconcurrency import AVFoundation
import Foundation

/// Abstraction over live system fallback speech (`AVSpeechSynthesizer`) so `SynthesisCoordinator`
/// drives native `willSpeakRangeOfSpeechString` highlights in production while remaining 100%
/// unit-testable with a deterministic mock.
protocol FallbackSpeechDriver: Sendable {
    func speak(
        slice: TextChunkSlice,
        language: TextLanguage,
        rateMultiplier: Double,
        preferredVoiceID: String?,
        generationID: UInt64,
        onWordHighlight: @escaping @Sendable (Int, UInt64) -> Void,
        onComplete: @escaping @Sendable (UInt64, Bool) -> Void
    ) async

    func pause() async
    func resume() async
    func stop() async
}

/// Immediate `AVSpeechSynthesizer` fallback used when the required Core ML model is not yet
/// downloaded, still downloading, or fails to synthesize. Selects the best installed
/// Premium/Enhanced macOS voice matching `en-*` or `de-*` and drives word highlights natively
/// via `AVSpeechSynthesizerDelegate.speechSynthesizer(_:willSpeakRangeOfSpeechString:utterance:)`.
@MainActor
final class SystemFallbackEngine: NSObject, FallbackSpeechDriver {
    private let synthesizer = AVSpeechSynthesizer()

    private var activeGenerationID: UInt64 = 0
    private var activeSlice: TextChunkSlice?
    private var activeWordRangesInSpokenText: [(wordIndex: Int, range: NSRange)] = []
    private var onWordHighlight: (@Sendable (Int, UInt64) -> Void)?
    private var onComplete: (@Sendable (UInt64, Bool) -> Void)?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    // MARK: - Voice Discovery (EN & DE only)

    nonisolated static func availableVoices(for language: TextLanguage) -> [TTSVoice] {
        let prefix = language.localePrefix
        let matching = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.lowercased().hasPrefix(prefix) }
            .sorted { lhs, rhs in
                if lhs.quality.rawValue != rhs.quality.rawValue {
                    return lhs.quality.rawValue > rhs.quality.rawValue
                }
                return lhs.name.localizedCaseInsensitiveCompare(rhs.name) == .orderedAscending
            }

        return matching.map { voice in
            let qualityTag: String
            switch voice.quality {
            case .premium: qualityTag = "Premium"
            case .enhanced: qualityTag = "Enhanced"
            default: qualityTag = "Compact"
            }
            return TTSVoice(
                id: voice.identifier,
                displayName: "\(voice.name) (\(qualityTag))",
                language: language,
                engine: .systemFallback,
                accentLabel: voice.language
            )
        }
    }

    nonisolated static func bestSystemVoice(
        for language: TextLanguage,
        preferredVoiceID: String? = nil
    ) -> AVSpeechSynthesisVoice? {
        if let preferredVoiceID,
           !preferredVoiceID.isEmpty,
           let preferred = AVSpeechSynthesisVoice(identifier: preferredVoiceID),
           preferred.language.lowercased().hasPrefix(language.localePrefix) {
            return preferred
        }

        let prefix = language.localePrefix
        let preferredLocales: [String] = language == .german
            ? ["de-de", "de-at", "de-ch"]
            : ["en-us", "en-gb", "en-au"]

        let candidates = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.lowercased().hasPrefix(prefix) }
            .sorted { lhs, rhs in
                if lhs.quality.rawValue != rhs.quality.rawValue {
                    return lhs.quality.rawValue > rhs.quality.rawValue
                }
                let lhsLocaleRank = preferredLocales.firstIndex(of: lhs.language.lowercased()) ?? Int.max
                let rhsLocaleRank = preferredLocales.firstIndex(of: rhs.language.lowercased()) ?? Int.max
                if lhsLocaleRank != rhsLocaleRank {
                    return lhsLocaleRank < rhsLocaleRank
                }
                return lhs.name < rhs.name
            }

        return candidates.first ?? AVSpeechSynthesisVoice(language: language == .german ? "de-DE" : "en-US")
    }

    // MARK: - FallbackSpeechDriver

    @MainActor
    func speak(
        slice: TextChunkSlice,
        language: TextLanguage,
        rateMultiplier: Double,
        preferredVoiceID: String?,
        generationID: UInt64,
        onWordHighlight: @escaping @Sendable (Int, UInt64) -> Void,
        onComplete: @escaping @Sendable (UInt64, Bool) -> Void
    ) async {
        stopImmediately()

        self.activeGenerationID = generationID
        self.activeSlice = slice
        self.activeWordRangesInSpokenText = Self.computeWordRanges(for: slice)
        self.onWordHighlight = onWordHighlight
        self.onComplete = onComplete

        let utterance = AVSpeechUtterance(string: slice.spokenText)
        utterance.voice = Self.bestSystemVoice(for: language, preferredVoiceID: preferredVoiceID)
        utterance.rate = Self.avSpeechRate(for: rateMultiplier)
        utterance.preUtteranceDelay = 0
        utterance.postUtteranceDelay = 0

        synthesizer.speak(utterance)
    }

    @MainActor
    func pause() async {
        if synthesizer.isSpeaking && !synthesizer.isPaused {
            synthesizer.pauseSpeaking(at: .immediate)
        }
    }

    @MainActor
    func resume() async {
        if synthesizer.isPaused {
            synthesizer.continueSpeaking()
        }
    }

    @MainActor
    func stop() async {
        stopImmediately()
    }

    private func stopImmediately() {
        activeGenerationID &+= 1
        activeSlice = nil
        activeWordRangesInSpokenText.removeAll()
        onWordHighlight = nil
        onComplete = nil
        if synthesizer.isSpeaking || synthesizer.isPaused {
            synthesizer.stopSpeaking(at: .immediate)
        }
    }

    // MARK: - Rate & Range Mapping

    nonisolated static func avSpeechRate(for speedMultiplier: Double) -> Float {
        let clamped = max(0.5, min(3.0, speedMultiplier))
        let defaultRate = Double(AVSpeechUtteranceDefaultSpeechRate)
        let minRate = Double(AVSpeechUtteranceMinimumSpeechRate)
        let maxRate = Double(AVSpeechUtteranceMaximumSpeechRate)

        let mapped: Double
        if clamped <= 1.0 {
            let t = (clamped - 0.5) / 0.5
            mapped = minRate + t * (defaultRate - minRate)
        } else {
            let t = (clamped - 1.0) / 2.0
            mapped = defaultRate + t * (maxRate - defaultRate)
        }
        return Float(max(minRate, min(maxRate, mapped)))
    }

    private nonisolated static func computeWordRanges(for slice: TextChunkSlice) -> [(wordIndex: Int, range: NSRange)] {
        guard let firstWordStart = slice.words.first?.rangeInChunk.location else {
            return []
        }
        let spokenLength = (slice.spokenText as NSString).length
        return slice.words.compactMap { word in
            let offset = word.rangeInChunk.location - firstWordStart
            guard offset >= 0, offset < spokenLength else { return nil }
            let clampedLength = min(word.rangeInChunk.length, spokenLength - offset)
            guard clampedLength > 0 else { return nil }
            return (word.wordIndex, NSRange(location: offset, length: clampedLength))
        }
    }

    private func mapCharacterRangeToWordIndex(_ characterRange: NSRange) -> Int? {
        guard !activeWordRangesInSpokenText.isEmpty else { return nil }
        let targetLocation = characterRange.location

        for entry in activeWordRangesInSpokenText {
            if NSLocationInRange(targetLocation, entry.range) {
                return entry.wordIndex
            }
            if NSIntersectionRange(characterRange, entry.range).length > 0 {
                return entry.wordIndex
            }
        }

        // Fall back to nearest word starting at or before `targetLocation`.
        var best: Int?
        for entry in activeWordRangesInSpokenText {
            if entry.range.location <= targetLocation {
                best = entry.wordIndex
            } else {
                break
            }
        }
        return best ?? activeWordRangesInSpokenText.first?.wordIndex
    }
}

extension SystemFallbackEngine: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        willSpeakRangeOfSpeechString characterRange: NSRange,
        utterance: AVSpeechUtterance
    ) {
        Task { @MainActor in
            guard let wordIndex = self.mapCharacterRangeToWordIndex(characterRange),
                  let callback = self.onWordHighlight
            else { return }
            callback(wordIndex, self.activeGenerationID)
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        Task { @MainActor in
            let gen = self.activeGenerationID
            let callback = self.onComplete
            self.onComplete = nil
            self.onWordHighlight = nil
            callback?(gen, true)
        }
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didCancel utterance: AVSpeechUtterance
    ) {
        Task { @MainActor in
            let gen = self.activeGenerationID
            let callback = self.onComplete
            self.onComplete = nil
            self.onWordHighlight = nil
            callback?(gen, false)
        }
    }
}
