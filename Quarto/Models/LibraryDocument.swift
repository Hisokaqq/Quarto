import Foundation
import SwiftData

/// Source origin for a saved library document.
enum DocumentSourceType: String, CaseIterable, Codable, Sendable, Hashable {
    case paste
    case pdf
    case hotkey
    case epub
    case markdown
    case txt

    var badgeLabel: String {
        switch self {
        case .paste: "Text"
        case .pdf: "PDF"
        case .hotkey: "Quick"
        case .epub: "EPUB"
        case .markdown: "MD"
        case .txt: "TXT"
        }
    }

    var systemImageName: String {
        switch self {
        case .paste: "doc.plaintext"
        case .pdf: "doc.richtext"
        case .hotkey: "bolt.horizontal.circle"
        case .epub: "book.closed"
        case .markdown: "doc.text"
        case .txt: "doc.plaintext"
        }
    }

    /// True for non-PDF, non-EPUB text formats grouped under the "Text" library filter chip.
    var isTextFamily: Bool {
        switch self {
        case .paste, .hotkey, .markdown, .txt: true
        case .pdf, .epub: false
        }
    }
}

/// Persistent library entry stored via SwiftData with playback progress and app-managed file references.
/// Newly added columns are optional so existing user libraries migrate cleanly without data loss.
@Model
final class LibraryDocument {
    var id: UUID
    var title: String
    /// Raw value of `DocumentSourceType` (`paste` | `pdf` | `hotkey` | `epub` | `markdown` | `txt`).
    var sourceTypeRaw: String
    /// Relative filename inside `~/Library/Application Support/<AppName>/PDFs/` for PDF items.
    var pdfRelativeFilename: String?
    /// Relative filename inside `~/Library/Application Support/<AppName>/EPUBs/` for EPUB items.
    var epubRelativeFilename: String?
    /// Relative filename inside `~/Library/Application Support/<AppName>/Texts/` for imported MD/TXT items.
    var textRelativeFilename: String?
    /// Full plain text for pasted, hotkey-captured, or imported text/markdown items.
    var rawText: String?
    /// ISO language code (`en` | `de`).
    var languageCode: String
    var lastChunkIndex: Int
    var lastWordIndex: Int
    var totalChunks: Int
    /// Whether this PDF has cached on-device Apple Vision OCR results (`nil` treated as `false`).
    var hasOCR: Bool?
    /// Optional chapter count for EPUB / structured documents.
    var totalChapters: Int?
    /// Optional 0-based active chapter index for EPUB progress display.
    var lastChapterIndex: Int?
    var createdAt: Date
    var lastOpenedAt: Date

    init(
        id: UUID = UUID(),
        title: String,
        sourceType: DocumentSourceType,
        pdfRelativeFilename: String? = nil,
        epubRelativeFilename: String? = nil,
        textRelativeFilename: String? = nil,
        rawText: String? = nil,
        language: TextLanguage = .english,
        lastChunkIndex: Int = 0,
        lastWordIndex: Int = 0,
        totalChunks: Int = 0,
        hasOCR: Bool? = nil,
        totalChapters: Int? = nil,
        lastChapterIndex: Int? = nil,
        createdAt: Date = Date(),
        lastOpenedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.sourceTypeRaw = sourceType.rawValue
        self.pdfRelativeFilename = pdfRelativeFilename
        self.epubRelativeFilename = epubRelativeFilename
        self.textRelativeFilename = textRelativeFilename
        self.rawText = rawText
        self.languageCode = language.rawValue
        self.lastChunkIndex = lastChunkIndex
        self.lastWordIndex = lastWordIndex
        self.totalChunks = totalChunks
        self.hasOCR = hasOCR
        self.totalChapters = totalChapters
        self.lastChapterIndex = lastChapterIndex
        self.createdAt = createdAt
        self.lastOpenedAt = lastOpenedAt
    }

    var sourceType: DocumentSourceType {
        get { DocumentSourceType(rawValue: sourceTypeRaw) ?? .paste }
        set { sourceTypeRaw = newValue.rawValue }
    }

    var language: TextLanguage {
        get { TextLanguage(code: languageCode) }
        set { languageCode = newValue.rawValue }
    }

    var hasVisionOCR: Bool {
        get { hasOCR ?? false }
        set { hasOCR = newValue }
    }

    /// Compact chapter progress label (e.g. `"Ch. 3 / 10"`) when chapter metadata is available.
    var chapterProgressLabel: String? {
        guard let totalChapters, totalChapters > 0 else { return nil }
        let current = min(totalChapters, max(1, (lastChapterIndex ?? 0) + 1))
        return "Ch. \(current) / \(totalChapters)"
    }

    /// Completion fraction in `0.0...1.0` for the library sidebar progress bar.
    var progressFraction: Double {
        guard totalChunks > 0 else { return 0 }
        if totalChunks == 1 {
            return lastChunkIndex > 0 ? 1.0 : 0.0
        }
        let clamped = max(0, min(lastChunkIndex, totalChunks - 1))
        return Double(clamped) / Double(totalChunks - 1)
    }

    /// Compact readout like `"3 / 42"` or `"Ready"` if unstarted.
    var progressLabel: String {
        guard totalChunks > 0 else { return "Empty" }
        let displayChunk = min(totalChunks, max(1, lastChunkIndex + 1))
        return "\(displayChunk) / \(totalChunks)"
    }
}
