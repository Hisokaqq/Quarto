import Foundation

/// Scope filter for the docked `⌘F` in-document search bar.
enum DocumentSearchScope: String, CaseIterable, Identifiable, Sendable {
    case allPages = "All pages"
    case currentPage = "Current page"

    var id: String { rawValue }
}

/// One in-document search hit mapped cleanly to its owning `TextChunk`, word index,
/// UTF-16 range inside `chunk.displayText`, and optional PDF coordinate spans.
struct SearchMatch: Identifiable, Hashable, Sendable {
    let id: String
    let chunkIndex: Int
    /// First word index in `TextChunk.words` overlapping this match (for `Read from match`).
    let wordIndex: Int
    /// Exact UTF-16 range inside `TextChunk.displayText`.
    let rangeInChunk: UTF16Range
    /// 0-based PDF page index of the first backing `PDFWordSpan`, if any.
    let pageIndex: Int?
    /// Exact `PDFWordSpan` slices covering the matched text on PDF pages.
    let pdfSpans: [PDFWordSpan]

    init(
        chunkIndex: Int,
        wordIndex: Int,
        rangeInChunk: UTF16Range,
        pageIndex: Int?,
        pdfSpans: [PDFWordSpan]
    ) {
        self.id = "\(chunkIndex):\(rangeInChunk.location):\(rangeInChunk.length)"
        self.chunkIndex = chunkIndex
        self.wordIndex = wordIndex
        self.rangeInChunk = rangeInChunk
        self.pageIndex = pageIndex
        self.pdfSpans = pdfSpans
    }
}

/// Fast, offline, case- and diacritic-insensitive search across `TextChunk` arrays
/// for PDF, EPUB, Markdown, and plain-text documents.
struct DocumentSearchService: Sendable {
    init() {}

    /// Finds all non-overlapping matches for `query` across `chunks` in reading order.
    /// When `scope == .currentPage` and `currentPageIndex != nil`, only matches whose PDF spans
    /// appear on `currentPageIndex` (0-based) are returned.
    func search(
        query: String,
        in chunks: [TextChunk],
        scope: DocumentSearchScope = .allPages,
        currentPageIndex: Int? = nil
    ) -> [SearchMatch] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !chunks.isEmpty else { return [] }

        let options: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        var matches: [SearchMatch] = []

        for chunk in chunks {
            // Fast pre-filter for Current Page scope on PDFs.
            if scope == .currentPage, let currentPageIndex {
                let chunkTouchesPage = chunk.words.contains { word in
                    word.pdfSpans.contains { $0.pageIndex == currentPageIndex }
                }
                if !chunkTouchesPage { continue }
            }

            let nsText = chunk.displayText as NSString
            let textLength = nsText.length
            guard textLength > 0 else { continue }

            var searchLocation = 0
            while searchLocation < textLength {
                let remaining = NSRange(location: searchLocation, length: textLength - searchLocation)
                let found = nsText.range(of: trimmed, options: options, range: remaining)
                guard found.location != NSNotFound, found.length > 0 else { break }

                let matchRange = UTF16Range(found)
                let resolved = resolveWordAndSpans(
                    for: matchRange,
                    in: chunk,
                    filterPageIndex: scope == .currentPage ? currentPageIndex : nil
                )

                if scope == .currentPage, let currentPageIndex {
                    let touchesTargetPage = resolved.pdfSpans.contains { $0.pageIndex == currentPageIndex }
                        || resolved.pageIndex == currentPageIndex
                    if touchesTargetPage {
                        matches.append(
                            SearchMatch(
                                chunkIndex: chunk.chunkIndex,
                                wordIndex: resolved.wordIndex,
                                rangeInChunk: matchRange,
                                pageIndex: resolved.pageIndex,
                                pdfSpans: resolved.pdfSpans
                            )
                        )
                    }
                } else {
                    matches.append(
                        SearchMatch(
                            chunkIndex: chunk.chunkIndex,
                            wordIndex: resolved.wordIndex,
                            rangeInChunk: matchRange,
                            pageIndex: resolved.pageIndex,
                            pdfSpans: resolved.pdfSpans
                        )
                    )
                }

                searchLocation = found.location + found.length
            }
        }

        return matches
    }

    // MARK: - Word & PDF Span Mapping

    private struct ResolvedMatchLocation {
        let wordIndex: Int
        let pageIndex: Int?
        let pdfSpans: [PDFWordSpan]
    }

    private func resolveWordAndSpans(
        for matchRange: UTF16Range,
        in chunk: TextChunk,
        filterPageIndex: Int?
    ) -> ResolvedMatchLocation {
        let matchStart = matchRange.location
        let matchEnd = matchRange.endLocation

        var firstOverlappingWordIndex: Int?
        var spans: [PDFWordSpan] = []

        for word in chunk.words {
            let wordStart = word.rangeInChunk.location
            let wordEnd = word.rangeInChunk.endLocation
            let overlaps = wordStart < matchEnd && wordEnd > matchStart
            guard overlaps else { continue }

            if firstOverlappingWordIndex == nil {
                firstOverlappingWordIndex = word.wordIndex
            }

            // If the match falls cleanly inside a single un-split PDF span, slice the exact substring
            // so partial-word searches (e.g. "forecast" inside "forecasts") highlight accurately.
            if word.pdfSpans.count == 1,
               let singleSpan = word.pdfSpans.first,
               singleSpan.length == word.rangeInChunk.length {
                let clampedStart = max(wordStart, matchStart)
                let clampedEnd = min(wordEnd, matchEnd)
                let offsetInWord = clampedStart - wordStart
                let sliceLength = clampedEnd - clampedStart
                if sliceLength > 0 && offsetInWord >= 0 && offsetInWord + sliceLength <= singleSpan.length {
                    let sliced = PDFWordSpan(
                        pageIndex: singleSpan.pageIndex,
                        location: singleSpan.location + offsetInWord,
                        length: sliceLength
                    )
                    if filterPageIndex == nil || sliced.pageIndex == filterPageIndex {
                        spans.append(sliced)
                    }
                    continue
                }
            }

            for span in word.pdfSpans {
                if filterPageIndex == nil || span.pageIndex == filterPageIndex {
                    spans.append(span)
                }
            }
        }

        // If the match landed purely on punctuation/whitespace between words, snap to nearest word.
        let resolvedWordIndex: Int
        if let firstOverlappingWordIndex {
            resolvedWordIndex = firstOverlappingWordIndex
        } else if let nearest = chunk.words.last(where: { $0.rangeInChunk.location <= matchStart }) {
            resolvedWordIndex = nearest.wordIndex
        } else {
            resolvedWordIndex = 0
        }

        let resolvedPageIndex = spans.first?.pageIndex
            ?? chunk.words.first(where: { $0.wordIndex == resolvedWordIndex })?.pdfSpans.first?.pageIndex
            ?? chunk.pdfSpans.first?.pageIndex

        return ResolvedMatchLocation(
            wordIndex: resolvedWordIndex,
            pageIndex: resolvedPageIndex,
            pdfSpans: spans
        )
    }
}
