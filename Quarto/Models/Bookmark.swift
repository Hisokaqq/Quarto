import Foundation
import SwiftData

/// Persistent user bookmark attached to a `LibraryDocument` sentence or word span,
/// with optional personal note, PDF page number, and resolved chapter heading.
@Model
final class Bookmark {
    var id: UUID
    var documentID: UUID
    var chunkIndex: Int
    var startWordIndex: Int
    var endWordIndex: Int
    /// 0-based PDF page index (nil for Clean Text / Markdown / EPUB documents).
    var pageIndex: Int?
    /// Resolved chapter or section heading at the time the bookmark was saved.
    var chapterTitle: String?
    var quoteText: String
    var note: String
    var createdAt: Date

    init(
        id: UUID = UUID(),
        documentID: UUID,
        chunkIndex: Int,
        startWordIndex: Int = 0,
        endWordIndex: Int = 0,
        pageIndex: Int? = nil,
        chapterTitle: String? = nil,
        quoteText: String,
        note: String = "",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.documentID = documentID
        self.chunkIndex = chunkIndex
        self.startWordIndex = startWordIndex
        self.endWordIndex = endWordIndex
        self.pageIndex = pageIndex
        self.chapterTitle = chapterTitle
        self.quoteText = quoteText
        self.note = note
        self.createdAt = createdAt
    }

    var trimmedNote: String {
        note.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasNote: Bool {
        !trimmedNote.isEmpty
    }

    /// 1-based page badge text (e.g., `"p. 496"`), or `nil` for non-paginated documents.
    var pageDisplayLabel: String? {
        guard let pageIndex else { return nil }
        return "p. \(pageIndex + 1)"
    }

    /// Compact location badge falling back to chunk number when no PDF page index exists.
    var locationDisplayLabel: String {
        if let pageDisplayLabel {
            return pageDisplayLabel
        }
        return "§\(chunkIndex + 1)"
    }
}

/// Lightweight `Sendable` snapshot of a `Bookmark` used by pure Markdown export logic and unit tests.
struct BookmarkExportItem: Sendable, Equatable, Hashable {
    let id: UUID
    let documentID: UUID
    let chunkIndex: Int
    let startWordIndex: Int
    let endWordIndex: Int
    let pageIndex: Int?
    let chapterTitle: String?
    let quoteText: String
    let note: String
    let createdAt: Date

    init(
        id: UUID = UUID(),
        documentID: UUID,
        chunkIndex: Int,
        startWordIndex: Int = 0,
        endWordIndex: Int = 0,
        pageIndex: Int? = nil,
        chapterTitle: String? = nil,
        quoteText: String,
        note: String = "",
        createdAt: Date = Date()
    ) {
        self.id = id
        self.documentID = documentID
        self.chunkIndex = chunkIndex
        self.startWordIndex = startWordIndex
        self.endWordIndex = endWordIndex
        self.pageIndex = pageIndex
        self.chapterTitle = chapterTitle
        self.quoteText = quoteText
        self.note = note
        self.createdAt = createdAt
    }

    @MainActor
    init(bookmark: Bookmark) {
        self.id = bookmark.id
        self.documentID = bookmark.documentID
        self.chunkIndex = bookmark.chunkIndex
        self.startWordIndex = bookmark.startWordIndex
        self.endWordIndex = bookmark.endWordIndex
        self.pageIndex = bookmark.pageIndex
        self.chapterTitle = bookmark.chapterTitle
        self.quoteText = bookmark.quoteText
        self.note = bookmark.note
        self.createdAt = bookmark.createdAt
    }
}
