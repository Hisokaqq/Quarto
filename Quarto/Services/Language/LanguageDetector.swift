import Foundation
import NaturalLanguage

/// Detects English vs. German using Apple's `NaturalLanguage` framework, defaulting
/// short or ambiguous snippets to English.
enum LanguageDetector {
    /// Minimum number of alphabetic characters before trusting a low-margin German hypothesis.
    private static let shortSnippetLetterThreshold = 20

    private static let germanDiacritics: Set<Character> = ["ä", "ö", "ü", "ß", "Ä", "Ö", "Ü"]

    private static let strongGermanStopWords: Set<String> = [
        "und", "der", "die", "das", "nicht", "ein", "eine", "einen", "einem", "einer",
        "mit", "für", "auf", "ist", "sind", "war", "werden", "wird", "auch", "noch",
        "sich", "ich", "wir", "sie", "dass", "aber", "oder", "nach", "über", "durch",
        "zum", "zur", "vom", "beim", "kann", "können", "haben", "hat", "wurde", "sehr"
    ]

    /// Detects whether `text` is English (`.english`) or German (`.german`).
    /// Ambiguous or very short inputs default to `.english`.
    static func detect(_ text: String) -> TextLanguage {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .english }

        // Sample up to the first 4,000 characters for speed on large PDFs.
        let sample = trimmed.count > 4_000 ? String(trimmed.prefix(4_000)) : trimmed
        let letterCount = sample.unicodeScalars.reduce(0) { count, scalar in
            count + (CharacterSet.letters.contains(scalar) ? 1 : 0)
        }
        guard letterCount >= 3 else { return .english }

        let recognizer = NLLanguageRecognizer()
        recognizer.languageConstraints = [.english, .german]
        recognizer.processString(sample)

        let hypotheses = recognizer.languageHypotheses(withMaximum: 2)
        let germanScore = hypotheses[.german] ?? 0
        let englishScore = hypotheses[.english] ?? 0

        let hasGermanDiacritic = sample.contains { germanDiacritics.contains($0) }
        let words = sample
            .lowercased()
            .split { !$0.isLetter }
            .map(String.init)
        let germanStopWordHits = words.reduce(0) { hits, word in
            hits + (strongGermanStopWords.contains(word) ? 1 : 0)
        }

        if letterCount < shortSnippetLetterThreshold {
            // Require clear German evidence on short snippets; otherwise default to English.
            if hasGermanDiacritic && germanScore >= englishScore {
                return .german
            }
            if germanStopWordHits >= 2 && germanScore > 0.55 {
                return .german
            }
            if germanScore >= 0.85 && germanStopWordHits >= 1 {
                return .german
            }
            return .english
        }

        if germanScore >= 0.60 && germanScore > englishScore {
            return .german
        }
        if germanScore > englishScore && (hasGermanDiacritic || germanStopWordHits >= 2) {
            return .german
        }
        return .english
    }
}
