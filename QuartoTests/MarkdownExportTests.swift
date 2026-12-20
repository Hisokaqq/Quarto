import Foundation
import Testing
@testable import Quarto

@Suite("MarkdownExporter")
struct MarkdownExportTests {
    private let sampleDate = Date(timeIntervalSince1970: 1_766_232_000) // Dec 20, 2025

    @Test("Renders full Markdown with chapter grouping, page numbers, personal notes, and reading-order sorting")
    func fullMarkdownExportWithGrouping() {
        let docID = UUID()
        // Intentionally out of reading order to verify exporter sorts by chunkIndex.
        let second = BookmarkExportItem(
            documentID: docID,
            chunkIndex: 12,
            startWordIndex: 0,
            endWordIndex: 5,
            pageIndex: 496,
            chapterTitle: "15. Processing Sequences",
            quoteText: "The MAE, MAPE, and MSE are common metrics.",
            note: "",
            createdAt: sampleDate
        )
        let first = BookmarkExportItem(
            documentID: docID,
            chunkIndex: 4,
            startWordIndex: 0,
            endWordIndex: 6,
            pageIndex: 495,
            chapterTitle: "15. Processing Sequences",
            quoteText: "When a time series is correlated with a lagged version of itself, it is autocorrelated.",
            note: "Key definition for lag plots.",
            createdAt: sampleDate
        )

        let book = MarkdownExportBook(
            documentID: docID,
            title: "Hands-On Machine Learning",
            items: [second, first]
        )

        let markdown = MarkdownExporter.render(
            books: [book],
            options: MarkdownExportOptions(
                includeChapterHeadings: true,
                includePageNumbers: true,
                includePersonalNotes: true,
                includeDateSaved: true
            )
        )

        #expect(markdown.contains("# Hands-On Machine Learning"))
        #expect(markdown.contains("## 15. Processing Sequences"))
        #expect(markdown.contains("> “When a time series is correlated with a lagged version of itself, it is autocorrelated.”"))
        #expect(markdown.contains("— p. 496 · Saved "))
        #expect(markdown.contains("*Note: Key definition for lag plots.*"))
        #expect(markdown.contains("\n---\n"))

        // Verify reading order: chunk 4 appears before chunk 12.
        let firstRange = markdown.range(of: "autocorrelated")
        let secondRange = markdown.range(of: "MAE, MAPE")
        #expect(firstRange != nil && secondRange != nil)
        if let firstRange, let secondRange {
            #expect(firstRange.lowerBound < secondRange.lowerBound)
        }
    }

    @Test("Respects disabled options and handles missing chapters, pages, and notes cleanly")
    func disabledOptionsAndMissingMetadata() {
        let docID = UUID()
        let item = BookmarkExportItem(
            documentID: docID,
            chunkIndex: 0,
            pageIndex: nil,
            chapterTitle: nil,
            quoteText: "Line one\nLine two",
            note: "Should be hidden when notes are off",
            createdAt: sampleDate
        )

        let markdown = MarkdownExporter.render(
            books: [MarkdownExportBook(documentID: docID, title: "Plain Note", items: [item])],
            options: MarkdownExportOptions(
                includeChapterHeadings: false,
                includePageNumbers: false,
                includePersonalNotes: false,
                includeDateSaved: false
            )
        )

        #expect(markdown.contains("# Plain Note"))
        #expect(!markdown.contains("## "))
        #expect(!markdown.contains("— p."))
        #expect(!markdown.contains("*Note:"))
        #expect(markdown.contains("> “Line one\n> Line two”"))
    }

    @Test("Renders multi-book library export separated by horizontal rules and sanitizes filenames")
    func multiBookExportAndFilenameSanitization() {
        let bookA = MarkdownExportBook(
            documentID: UUID(),
            title: "Book A",
            items: [BookmarkExportItem(documentID: UUID(), chunkIndex: 0, quoteText: "Quote A")]
        )
        let bookB = MarkdownExportBook(
            documentID: UUID(),
            title: "Book B",
            items: [BookmarkExportItem(documentID: UUID(), chunkIndex: 0, quoteText: "Quote B")]
        )

        let markdown = MarkdownExporter.render(books: [bookA, bookB], options: MarkdownExportOptions())
        #expect(markdown.contains("# Book A"))
        #expect(markdown.contains("# Book B"))
        #expect(markdown.contains("\n\n---\n\n# Book B"))

        let bookFile = MarkdownExporter.suggestedFilename(
            scope: .thisBook,
            activeBookTitle: "Hands-On ML: 3rd Ed. / Notes?"
        )
        #expect(bookFile == "Hands-On-ML-3rd-Ed-Notes-Bookmarks.md")

        let allFile = MarkdownExporter.suggestedFilename(
            scope: .allLibrary,
            activeBookTitle: "Ignored"
        )
        #expect(allFile == "Quarto-Bookmarks.md")
    }
}
