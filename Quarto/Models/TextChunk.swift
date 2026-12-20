import Foundation

/// Supported reading and synthesis languages (English and German only).
enum TextLanguage: String, CaseIterable, Identifiable, Codable, Sendable, Hashable {
    case english = "en"
    case german = "de"

    var id: String { rawValue }

    var badgeText: String {
        switch self {
        case .english: "EN"
        case .german: "DE"
        }
    }

    var displayName: String {
        switch self {
        case .english: "English"
        case .german: "German"
        }
    }

    var localePrefix: String {
        rawValue
    }

    init(code: String) {
        let normalized = code.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalized.hasPrefix("de") {
            self = .german
        } else {
            self = .english
        }
    }
}

/// UTF-16 range wrapper that conforms cleanly to `Sendable`, `Hashable`, and `Codable`.
struct UTF16Range: Sendable, Equatable, Hashable, Codable {
    let location: Int
    let length: Int

    var nsRange: NSRange {
        NSRange(location: location, length: length)
    }

    var endLocation: Int {
        location + length
    }

    init(location: Int, length: Int) {
        self.location = location
        self.length = length
    }

    init(_ nsRange: NSRange) {
        self.location = nsRange.location
        self.length = nsRange.length
    }
}

/// A single word inside a `TextChunk`, carrying exact UTF-16 offsets for clean text
/// highlighting and optional PDF page coordinate spans (multiple spans when a hyphenated
/// word crosses a line or page break).
struct WordSpan: Sendable, Equatable, Hashable, Codable {
    /// 0-based index within the owning `TextChunk.words`.
    let wordIndex: Int
    /// Word text as displayed/spoken.
    let text: String
    /// Exact UTF-16 range within `TextChunk.displayText`.
    let rangeInChunk: UTF16Range
    /// Exact UTF-16 range within the full plain-text document (or primary PDF page range).
    let rangeInDocument: UTF16Range
    /// Punctuation immediately following this word (used by `WordTimingEstimator` for pause weighting).
    let trailingPunctuation: String
    /// Original `PDFPage.string` span(s) backing this word. Empty for plain-text documents.
    let pdfSpans: [PDFWordSpan]

    var utf16RangeInChunk: NSRange { rangeInChunk.nsRange }
    var utf16RangeInDocument: NSRange { rangeInDocument.nsRange }

    init(
        wordIndex: Int,
        text: String,
        rangeInChunk: UTF16Range,
        rangeInDocument: UTF16Range,
        trailingPunctuation: String = "",
        pdfSpans: [PDFWordSpan] = []
    ) {
        self.wordIndex = wordIndex
        self.text = text
        self.rangeInChunk = rangeInChunk
        self.rangeInDocument = rangeInDocument
        self.trailingPunctuation = trailingPunctuation
        self.pdfSpans = pdfSpans
    }
}

/// A sub-slice of a `TextChunk` starting at `startWordIndex` (used for mid-sentence
/// click-to-jump playback and fast-start splitting).
struct TextChunkSlice: Sendable, Equatable, Hashable {
    let chunkIndex: Int
    let startWordIndex: Int
    let spokenText: String
    let words: [WordSpan]
}

/// Sentence- or clause-level unit of text queued for neural TTS synthesis and live highlighting.
struct TextChunk: Sendable, Equatable, Hashable, Identifiable {
    var id: Int { chunkIndex }

    let chunkIndex: Int
    let paragraphIndex: Int
    /// Text shown in the Clean Text reader and matched by `WordSpan.rangeInChunk`.
    let displayText: String
    /// Text fed into the TTS backend (identical to `displayText` for plain text; cleaned
    /// of hard PDF line wraps and end-of-line hyphenation for PDFs).
    let spokenText: String
    /// UTF-16 range in the source plain-text document (or cleaned PDF paragraph stream).
    let sourceRange: UTF16Range
    let words: [WordSpan]

    var sourceUTF16Range: NSRange { sourceRange.nsRange }

    /// All PDF spans belonging to this chunk, in reading order.
    var pdfSpans: [PDFWordSpan] {
        words.flatMap(\.pdfSpans)
    }

    /// Slices this chunk from `startWordIndex` through the end of the chunk so playback
    /// starts immediately at that exact word.
    func sliced(fromWordIndex startWordIndex: Int) -> TextChunkSlice? {
        guard !words.isEmpty else { return nil }
        let clampedStart = max(0, min(startWordIndex, words.count - 1))
        let slicedWords = Array(words[clampedStart...])
        guard let firstWord = slicedWords.first else { return nil }

        if clampedStart == 0 {
            return TextChunkSlice(
                chunkIndex: chunkIndex,
                startWordIndex: 0,
                spokenText: spokenText,
                words: words
            )
        }

        let nsText = displayText as NSString
        let startLocation = firstWord.rangeInChunk.location
        let sliceText: String
        if startLocation >= 0 && startLocation < nsText.length {
            sliceText = nsText.substring(from: startLocation)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        } else {
            sliceText = slicedWords.map { $0.text + $0.trailingPunctuation }.joined(separator: " ")
        }

        guard !sliceText.isEmpty else { return nil }
        return TextChunkSlice(
            chunkIndex: chunkIndex,
            startWordIndex: clampedStart,
            spokenText: sliceText,
            words: slicedWords
        )
    }
}
