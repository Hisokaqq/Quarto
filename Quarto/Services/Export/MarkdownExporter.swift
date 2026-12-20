import Foundation

/// Scope selection in the Export Bookmarks to Markdown sheet.
enum MarkdownExportScope: String, CaseIterable, Identifiable, Sendable {
    case thisBook = "This book"
    case allLibrary = "All library bookmarks"

    var id: String { rawValue }
}

/// Toggleable formatting options for exported Markdown bookmark notes.
struct MarkdownExportOptions: Sendable, Equatable {
    var includeChapterHeadings: Bool
    var includePageNumbers: Bool
    var includePersonalNotes: Bool
    var includeDateSaved: Bool

    init(
        includeChapterHeadings: Bool = true,
        includePageNumbers: Bool = true,
        includePersonalNotes: Bool = true,
        includeDateSaved: Bool = false
    ) {
        self.includeChapterHeadings = includeChapterHeadings
        self.includePageNumbers = includePageNumbers
        self.includePersonalNotes = includePersonalNotes
        self.includeDateSaved = includeDateSaved
    }
}

/// One book's bookmarks bundled for Markdown rendering.
struct MarkdownExportBook: Sendable, Equatable {
    let documentID: UUID
    let title: String
    let items: [BookmarkExportItem]
}

/// Renders saved bookmarks into clean, portable Markdown ready for Obsidian, Bear, or Apple Notes.
struct MarkdownExporter: Sendable {

    /// Renders one or more books into a single UTF-8 Markdown document.
    static func render(
        books: [MarkdownExportBook],
        options: MarkdownExportOptions,
        locale: Locale = Locale(identifier: "en_US_POSIX")
    ) -> String {
        let nonEmptyBooks = books.filter { !$0.items.isEmpty }
        guard !nonEmptyBooks.isEmpty else {
            return ""
        }

        let dateFormatter = DateFormatter()
        dateFormatter.locale = locale
        dateFormatter.dateStyle = .medium
        dateFormatter.timeStyle = .none

        var bookBlocks: [String] = []

        for book in nonEmptyBooks {
            var lines: [String] = []
            lines.append("# \(book.title)")

            // Sort bookmarks in natural reading order within a book.
            let sortedItems = book.items.sorted { lhs, rhs in
                if lhs.chunkIndex != rhs.chunkIndex {
                    return lhs.chunkIndex < rhs.chunkIndex
                }
                if lhs.startWordIndex != rhs.startWordIndex {
                    return lhs.startWordIndex < rhs.startWordIndex
                }
                return lhs.createdAt < rhs.createdAt
            }

            var lastChapterHeading: String?
            var hasEmittedEntryInSection = false

            for item in sortedItems {
                let normalizedChapter = item.chapterTitle?
                    .trimmingCharacters(in: .whitespacesAndNewlines)

                if options.includeChapterHeadings,
                   let chapter = normalizedChapter,
                   !chapter.isEmpty,
                   chapter != lastChapterHeading {
                    lines.append("")
                    lines.append("## \(chapter)")
                    lastChapterHeading = chapter
                    hasEmittedEntryInSection = false
                }

                if hasEmittedEntryInSection {
                    lines.append("")
                    lines.append("---")
                }

                lines.append("")
                let cleanedQuote = item.quoteText
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let quoteLines = cleanedQuote.components(separatedBy: .newlines)
                for (lineIdx, qLine) in quoteLines.enumerated() {
                    if quoteLines.count == 1 {
                        lines.append("> “\(qLine)”")
                    } else if lineIdx == 0 {
                        lines.append("> “\(qLine)")
                    } else if lineIdx == quoteLines.count - 1 {
                        lines.append("> \(qLine)”")
                    } else {
                        lines.append("> \(qLine)")
                    }
                }

                var metaParts: [String] = []
                if options.includePageNumbers, let pageIndex = item.pageIndex {
                    metaParts.append("p. \(pageIndex + 1)")
                }
                if options.includeDateSaved {
                    metaParts.append("Saved \(dateFormatter.string(from: item.createdAt))")
                }
                if !metaParts.isEmpty {
                    lines.append("— \(metaParts.joined(separator: " · "))")
                }

                let trimmedNote = item.note.trimmingCharacters(in: .whitespacesAndNewlines)
                if options.includePersonalNotes, !trimmedNote.isEmpty {
                    lines.append("")
                    lines.append("*Note: \(trimmedNote)*")
                }

                hasEmittedEntryInSection = true
            }

            bookBlocks.append(lines.joined(separator: "\n"))
        }

        return bookBlocks.joined(separator: "\n\n---\n\n") + "\n"
    }

    /// Generates a filesystem-safe default `.md` filename for saving exported bookmarks.
    static func suggestedFilename(scope: MarkdownExportScope, activeBookTitle: String?) -> String {
        switch scope {
        case .allLibrary:
            return "Quarto-Bookmarks.md"
        case .thisBook:
            let base = (activeBookTitle ?? "Bookmarks")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: " -_"))
            let sanitizedScalars = base.unicodeScalars.map { allowed.contains($0) ? Character($0) : " " }
            let collapsed = String(sanitizedScalars)
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: "-")
            let stem = collapsed.isEmpty ? "Bookmarks" : String(collapsed.prefix(64))
            return "\(stem)-Bookmarks.md"
        }
    }
}
