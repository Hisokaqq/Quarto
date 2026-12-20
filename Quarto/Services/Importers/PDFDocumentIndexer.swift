import Foundation
import PDFKit

/// Sorted lookup entry mapping a `PDFPage.string` UTF-16 range to its owning chunk and word.
struct IndexedPDFWordLocation: Sendable, Equatable, Hashable {
    let span: PDFWordSpan
    let chunkIndex: Int
    let wordIndex: Int
}

/// Complete indexed representation of a PDF document ready for neural TTS playback,
/// live coordinate overlay rendering, and click-any-word seeking.
struct IndexedPDFDocument: Sendable, Equatable {
    let pageCount: Int
    let chunks: [TextChunk]
    /// Per-page sorted spans for O(log N) binary search from `PDFPage.characterIndex(at:)`.
    let pageWordIndex: [Int: [IndexedPDFWordLocation]]
    /// Combined cleaned text suitable for language detection.
    let extractedTextForDetection: String

    var hasSelectableText: Bool {
        !chunks.isEmpty
    }

    /// Resolves a UTF-16 character index on `pageIndex` to `(chunkIndex, wordIndex)` using binary search.
    /// Falls back to the nearest word within a small tolerance (e.g., clicking trailing punctuation
    /// or adjacent whitespace next to a word).
    func locateWord(pageIndex: Int, characterIndex: Int) -> (chunkIndex: Int, wordIndex: Int)? {
        guard let entries = pageWordIndex[pageIndex], !entries.isEmpty else {
            return nil
        }

        var low = 0
        var high = entries.count - 1

        while low <= high {
            let mid = (low + high) / 2
            let entry = entries[mid]
            if characterIndex < entry.span.location {
                high = mid - 1
            } else if characterIndex >= entry.span.endLocation {
                low = mid + 1
            } else {
                return (entry.chunkIndex, entry.wordIndex)
            }
        }

        // User clicked immediately adjacent punctuation or whitespace between words:
        // pick the closest neighbor within 3 UTF-16 code units.
        let maxDistance = 3
        var bestEntry: IndexedPDFWordLocation?
        var bestDistance = Int.max

        for candidateIdx in [low - 1, low] where candidateIdx >= 0 && candidateIdx < entries.count {
            let candidate = entries[candidateIdx]
            let distance: Int
            if characterIndex < candidate.span.location {
                distance = candidate.span.location - characterIndex
            } else if characterIndex >= candidate.span.endLocation {
                distance = characterIndex - candidate.span.endLocation + 1
            } else {
                distance = 0
            }
            if distance <= maxDistance && distance < bestDistance {
                bestDistance = distance
                bestEntry = candidate
            }
        }

        if let bestEntry {
            return (bestEntry.chunkIndex, bestEntry.wordIndex)
        }
        return nil
    }

    /// Builds page-space word bounding rectangles using the exact same `PDFPage.selection(for:)`
    /// line geometry that `PDFHighlightOverlayView` renders for the active-word pill.
    func buildPageHitRects(for page: PDFPage, pageIndex: Int) -> [PDFWordHitRect] {
        guard let entries = pageWordIndex[pageIndex], !entries.isEmpty else {
            return []
        }

        var hitRects: [PDFWordHitRect] = []
        hitRects.reserveCapacity(entries.count)

        for entry in entries {
            let wordText: String
            if entry.chunkIndex >= 0,
               entry.chunkIndex < chunks.count,
               entry.wordIndex >= 0,
               entry.wordIndex < chunks[entry.chunkIndex].words.count {
                wordText = chunks[entry.chunkIndex].words[entry.wordIndex].text
            } else {
                wordText = ""
            }

            // Apple Vision OCR spans carry explicit 72-dpi PDF page-space rects directly.
            if let ocrRect = entry.span.ocrPageRect?.cgRect,
               !ocrRect.isEmpty && ocrRect.width > 0.5 && ocrRect.height > 0.5 {
                hitRects.append(
                    PDFWordHitRect(
                        rect: ocrRect,
                        chunkIndex: entry.chunkIndex,
                        wordIndex: entry.wordIndex,
                        wordText: wordText
                    )
                )
                continue
            }

            guard let selection = page.selection(for: entry.span.utf16Range) else { continue }

            let lineSelections = selection.selectionsByLine()
            if lineSelections.isEmpty {
                let raw = selection.bounds(for: page)
                if !raw.isEmpty && raw.width > 0.5 && raw.height > 0.5 {
                    hitRects.append(
                        PDFWordHitRect(
                            rect: raw,
                            chunkIndex: entry.chunkIndex,
                            wordIndex: entry.wordIndex,
                            wordText: wordText
                        )
                    )
                }
            } else {
                for lineSelection in lineSelections {
                    let raw = lineSelection.bounds(for: page)
                    guard !raw.isEmpty && raw.width > 0.5 && raw.height > 0.5 else { continue }
                    hitRects.append(
                        PDFWordHitRect(
                            rect: raw,
                            chunkIndex: entry.chunkIndex,
                            wordIndex: entry.wordIndex,
                            wordText: wordText
                        )
                    )
                }
            }
        }

        return hitRects
    }

    /// Hit-tests a click point in `PDFPage` 72-dpi page space directly against `hitRects`.
    ///
    /// Rules:
    /// 1. Exact rect hit first (tie-breaking by closest rect center).
    /// 2. Small gap between adjacent words on the **same visual line** snaps to the closer word on that line.
    /// 3. Never wraps backward across lines, column gutters, or into a previous paragraph.
    func hitTestWord(at pagePoint: CGPoint, in hitRects: [PDFWordHitRect]) -> PDFWordHitRect? {
        guard !hitRects.isEmpty else { return nil }

        // 1. Exact rect containment first.
        var exactHit: PDFWordHitRect?
        var bestExactDistSq = CGFloat.greatestFiniteMagnitude
        for candidate in hitRects where candidate.rect.contains(pagePoint) {
            let dx = pagePoint.x - candidate.rect.midX
            let dy = pagePoint.y - candidate.rect.midY
            let distSq = dx * dx + dy * dy
            if distSq < bestExactDistSq {
                bestExactDistSq = distSq
                exactHit = candidate
            }
        }
        if let exactHit {
            return exactHit
        }

        // 2. Restrict fallback strictly to words on the SAME visual line as `pagePoint.y`.
        let sameLineCandidates = hitRects.filter { candidate in
            let verticalSlack = min(1.5, candidate.rect.height * 0.12)
            return pagePoint.y >= candidate.rect.minY - verticalSlack
                && pagePoint.y <= candidate.rect.maxY + verticalSlack
        }
        guard !sameLineCandidates.isEmpty else { return nil }

        // Find immediate left and right neighbors on this line.
        var leftNeighbor: PDFWordHitRect?
        var rightNeighbor: PDFWordHitRect?

        for candidate in sameLineCandidates {
            if candidate.rect.maxX <= pagePoint.x {
                if let current = leftNeighbor {
                    if candidate.rect.maxX > current.rect.maxX {
                        leftNeighbor = candidate
                    }
                } else {
                    leftNeighbor = candidate
                }
            } else if candidate.rect.minX >= pagePoint.x {
                if let current = rightNeighbor {
                    if candidate.rect.minX < current.rect.minX {
                        rightNeighbor = candidate
                    }
                } else {
                    rightNeighbor = candidate
                }
            }
        }

        // 2a. Click fell in a small inter-word gap between two adjacent words on the same line.
        if let left = leftNeighbor, let right = rightNeighbor {
            let gap = right.rect.minX - left.rect.maxX
            let lineHeight = max(left.rect.height, right.rect.height)
            let maxInterWordGap = max(lineHeight * 1.15, 14.0)
            if gap >= 0 && gap <= maxInterWordGap {
                let distLeft = pagePoint.x - left.rect.maxX
                let distRight = right.rect.minX - pagePoint.x
                return distRight < distLeft ? right : left
            }
            return nil
        }

        // 2b. Click fell on trailing punctuation immediately following the end of a word on the same line
        // (never snaps from the left margin before a line/paragraph start).
        if let left = leftNeighbor {
            let trailingTolerance = min(4.5, max(2.0, left.rect.height * 0.35))
            if pagePoint.x - left.rect.maxX <= trailingTolerance {
                return left
            }
        }

        return nil
    }

    /// Convenience helper building page hit rects and resolving `pagePoint` directly in page space.
    func locateWord(at pagePoint: CGPoint, on page: PDFPage, pageIndex: Int) -> PDFWordHitRect? {
        let rects = buildPageHitRects(for: page, pageIndex: pageIndex)
        return hitTestWord(at: pagePoint, in: rects)
    }
}

/// Page-space bounding rectangle for a single word segment (`PDFWordSpan`), derived from
/// `PDFPage.selection(for:)` so click hit-testing matches the rendered word highlight pill exactly.
struct PDFWordHitRect: Sendable, Equatable {
    let rect: CGRect
    let chunkIndex: Int
    let wordIndex: Int
    let wordText: String
}

/// Indexes a `PDFDocument` (or raw per-page strings) while keeping original `PDFPage.string`
/// intact as the coordinate source of truth. Cleans hard PDF line wraps and end-of-line
/// hyphenation for smooth speech while mapping every spoken word back to its exact
/// `(pageIndex, utf16Range)` span(s).
struct PDFDocumentIndexer: Sendable {
    private let chunker: TextChunker

    /// German conjunctions that follow a suspended compound hyphen (`Vor- und Nachname`)
    /// and therefore must NOT be merged into the preceding hyphenated token.
    private static let suspendedCompoundConjunctions: Set<String> = [
        "und", "oder", "bzw", "sowie", "bis", "and", "or"
    ]

    init(chunker: TextChunker = TextChunker()) {
        self.chunker = chunker
    }

    /// Indexes a live `PDFKit.PDFDocument`.
    func index(document: PDFDocument) -> IndexedPDFDocument {
        var pageStrings: [String] = []
        pageStrings.reserveCapacity(document.pageCount)
        for pageIdx in 0..<document.pageCount {
            let pageText = document.page(at: pageIdx)?.string ?? ""
            pageStrings.append(pageText)
        }
        return indexPages(pageStrings)
    }

    /// Pure, testable indexing entry point operating directly on per-page raw `PDFPage.string` values.
    func indexPages(_ pageStrings: [String]) -> IndexedPDFDocument {
        indexHybridPages(nativePageStrings: pageStrings, ocrPages: [:], preferOCRForPages: [])
    }

    /// Indexes a PDF combining native `PDFPage.string` layers with optional on-device Apple Vision
    /// OCR page results (`ocrPages`). Pages listed in `preferOCRForPages` with a cached `OCRPageResult`
    /// emit `PDFWordSpan` items carrying exact 72-dpi `ocrPageRect` geometry while native pages keep
    /// exact `PDFPage.string` UTF-16 ranges.
    func indexHybridPages(
        nativePageStrings: [String],
        ocrPages: [Int: OCRPageResult],
        preferOCRForPages: Set<Int>
    ) -> IndexedPDFDocument {
        let logicalParagraphs = buildLogicalParagraphs(
            from: nativePageStrings,
            ocrPages: ocrPages,
            preferOCRForPages: preferOCRForPages
        )

        var allChunks: [TextChunk] = []
        var pageIndexMap: [Int: [IndexedPDFWordLocation]] = [:]
        var detectionParts: [String] = []
        var nextChunkIndex = 0
        var paragraphIndex = 0

        for paragraphTokens in logicalParagraphs {
            let mergedTokens = mergeEndOfLineHyphenation(paragraphTokens)
            guard !mergedTokens.isEmpty else { continue }

            // Assemble cleaned paragraph text with single spaces and track each token's UTF-16 span.
            var cleanedText = ""
            var positionedTokens: [PositionedToken] = []
            positionedTokens.reserveCapacity(mergedTokens.count)

            var cursorUTF16 = 0
            for (idx, token) in mergedTokens.enumerated() {
                if idx > 0 {
                    cleanedText.append(" ")
                    cursorUTF16 += 1
                }
                let startUTF16 = cursorUTF16
                let lengthUTF16 = token.cleanedText.utf16.count
                cleanedText.append(token.cleanedText)
                cursorUTF16 += lengthUTF16

                positionedTokens.append(
                    PositionedToken(
                        utf16Start: startUTF16,
                        utf16End: cursorUTF16,
                        token: token
                    )
                )
            }

            if detectionParts.count < 40 {
                detectionParts.append(cleanedText)
            }

            let sentenceSpans = chunker.splitIntoSentences(cleanedText, baseUTF16Offset: 0)
            var producedChunkInParagraph = false

            for sentence in sentenceSpans {
                let isFirstChunk = (nextChunkIndex == 0)
                let subSpans = chunker.splitSentenceToFitLimits(
                    sentence,
                    applyFastStartCap: isFirstChunk
                )

                for span in subSpans {
                    let rawWords = chunker.extractWords(
                        in: span.text,
                        chunkDocumentUTF16Offset: span.utf16Offset
                    )
                    guard !rawWords.isEmpty else { continue }

                    var mappedWords: [WordSpan] = []
                    mappedWords.reserveCapacity(rawWords.count)

                    for word in rawWords {
                        let pdfSpans = resolvePDFSpans(
                            for: word,
                            in: positionedTokens
                        )
                        let primaryDocRange = pdfSpans.first.map {
                            UTF16Range(location: $0.location, length: $0.length)
                        } ?? word.rangeInDocument

                        let mappedWord = WordSpan(
                            wordIndex: word.wordIndex,
                            text: word.text,
                            rangeInChunk: word.rangeInChunk,
                            rangeInDocument: primaryDocRange,
                            trailingPunctuation: word.trailingPunctuation,
                            pdfSpans: pdfSpans
                        )
                        mappedWords.append(mappedWord)

                        for pdfSpan in pdfSpans {
                            pageIndexMap[pdfSpan.pageIndex, default: []].append(
                                IndexedPDFWordLocation(
                                    span: pdfSpan,
                                    chunkIndex: nextChunkIndex,
                                    wordIndex: mappedWord.wordIndex
                                )
                            )
                        }
                    }

                    let chunk = TextChunk(
                        chunkIndex: nextChunkIndex,
                        paragraphIndex: paragraphIndex,
                        displayText: span.text,
                        spokenText: span.text,
                        sourceRange: UTF16Range(location: span.utf16Offset, length: span.utf16Length),
                        words: mappedWords
                    )
                    allChunks.append(chunk)
                    nextChunkIndex += 1
                    producedChunkInParagraph = true
                }
            }

            if producedChunkInParagraph {
                paragraphIndex += 1
            }
        }

        // Guarantee sorted order per page for binary search.
        for pageKey in pageIndexMap.keys {
            pageIndexMap[pageKey]?.sort { lhs, rhs in
                if lhs.span.location != rhs.span.location {
                    return lhs.span.location < rhs.span.location
                }
                return lhs.span.length < rhs.span.length
            }
        }

        return IndexedPDFDocument(
            pageCount: nativePageStrings.count,
            chunks: allChunks,
            pageWordIndex: pageIndexMap,
            extractedTextForDetection: detectionParts.joined(separator: "\n")
        )
    }

    // MARK: - Line Extraction & Paragraph Grouping

    private struct RawLineToken: Sendable {
        let pageIndex: Int
        let rawText: String
        let utf16Start: Int
        let utf16Length: Int
        let isStartOfLine: Bool
        let isEndOfLine: Bool
        let ocrPageRect: CodableRect?
    }

    private struct MergedTokenPiece: Sendable {
        let pageIndex: Int
        let utf16Start: Int
        let utf16Length: Int
        let rawText: String
        let ocrPageRect: CodableRect?
    }

    private struct MergedToken: Sendable {
        let cleanedText: String
        let pieces: [MergedTokenPiece]
    }

    private struct PositionedToken: Sendable {
        let utf16Start: Int
        let utf16End: Int
        let token: MergedToken
    }

    private func buildLogicalParagraphs(
        from pageStrings: [String],
        ocrPages: [Int: OCRPageResult],
        preferOCRForPages: Set<Int>
    ) -> [[RawLineToken]] {
        var paragraphs: [[RawLineToken]] = []
        var currentParagraph: [RawLineToken] = []

        func flushParagraph() {
            if !currentParagraph.isEmpty {
                paragraphs.append(currentParagraph)
                currentParagraph.removeAll(keepingCapacity: true)
            }
        }

        for (pageIndex, pageText) in pageStrings.enumerated() {
            if preferOCRForPages.contains(pageIndex), let ocrPage = ocrPages[pageIndex] {
                guard !ocrPage.lines.isEmpty else {
                    flushParagraph()
                    continue
                }

                var syntheticUTF16Cursor = 0
                var previousLineRect: CGRect?

                for ocrLine in ocrPage.lines {
                    let words = ocrLine.words.filter { !$0.text.isEmpty }
                    guard !words.isEmpty else { continue }

                    let lineRect = ocrLine.boundingBox.cgRect
                    if let prev = previousLineRect {
                        // In PDF page coordinates (bottom-left origin), a large vertical gap
                        // between lines indicates a new logical paragraph.
                        let verticalGap = prev.minY - lineRect.maxY
                        let threshold = max(prev.height, lineRect.height) * 0.75
                        if verticalGap > max(8.0, threshold) {
                            flushParagraph()
                        }
                    }

                    if let lastToken = currentParagraph.last,
                       lastToken.pageIndex != pageIndex,
                       !endsWithLineBreakHyphen(lastToken.rawText),
                       endsWithSentenceTerminal(lastToken.rawText) {
                        flushParagraph()
                    }

                    for (wordIdx, wordBox) in words.enumerated() {
                        let len = wordBox.text.utf16.count
                        currentParagraph.append(
                            RawLineToken(
                                pageIndex: pageIndex,
                                rawText: wordBox.text,
                                utf16Start: syntheticUTF16Cursor,
                                utf16Length: len,
                                isStartOfLine: wordIdx == 0,
                                isEndOfLine: wordIdx == words.count - 1,
                                ocrPageRect: wordBox.pageRect
                            )
                        )
                        syntheticUTF16Cursor += len + 1
                    }

                    previousLineRect = lineRect
                }
                continue
            }

            guard !pageText.isEmpty else {
                flushParagraph()
                continue
            }

            let lines = splitPageIntoLines(pageText)
            var consecutiveBlankLines = 0

            for line in lines {
                let tokens = tokenizeLine(
                    line.text,
                    pageIndex: pageIndex,
                    lineUTF16Start: line.utf16Start
                )

                if tokens.isEmpty {
                    consecutiveBlankLines += 1
                    if consecutiveBlankLines >= 1 {
                        flushParagraph()
                    }
                    continue
                }

                consecutiveBlankLines = 0

                // If transitioning across pages without hyphenation and the previous page ended
                // with sentence-ending punctuation, start a fresh paragraph cleanly.
                if let lastToken = currentParagraph.last,
                   lastToken.pageIndex != pageIndex,
                   !endsWithLineBreakHyphen(lastToken.rawText),
                   endsWithSentenceTerminal(lastToken.rawText) {
                    flushParagraph()
                }

                currentParagraph.append(contentsOf: tokens)
            }
        }

        flushParagraph()
        return paragraphs
    }

    private struct PageLine: Sendable {
        let text: String
        let utf16Start: Int
    }

    private func splitPageIntoLines(_ pageText: String) -> [PageLine] {
        var lines: [PageLine] = []
        let chars = Array(pageText)

        var lineStartChar = 0
        var lineStartUTF16 = 0
        var currentUTF16 = 0
        var i = 0

        while i < chars.count {
            let ch = chars[i]
            if ch == "\n" || ch == "\r" {
                let text = String(chars[lineStartChar..<i])
                lines.append(PageLine(text: text, utf16Start: lineStartUTF16))

                currentUTF16 += ch.utf16.count
                if ch == "\r" && i + 1 < chars.count && chars[i + 1] == "\n" {
                    i += 1
                    currentUTF16 += chars[i].utf16.count
                }
                lineStartChar = i + 1
                lineStartUTF16 = currentUTF16
            } else {
                currentUTF16 += ch.utf16.count
            }
            i += 1
        }

        if lineStartChar <= chars.count {
            let text = String(chars[lineStartChar..<chars.count])
            if !text.isEmpty || lines.isEmpty {
                lines.append(PageLine(text: text, utf16Start: lineStartUTF16))
            }
        }

        return lines
    }

    private func tokenizeLine(
        _ lineText: String,
        pageIndex: Int,
        lineUTF16Start: Int
    ) -> [RawLineToken] {
        let chars = Array(lineText)
        var rawTokens: [(text: String, utf16Start: Int, utf16Length: Int)] = []

        var i = 0
        var currentUTF16 = 0

        while i < chars.count {
            while i < chars.count && chars[i].isWhitespace {
                currentUTF16 += chars[i].utf16.count
                i += 1
            }
            guard i < chars.count else { break }

            let tokenStartChar = i
            let tokenStartUTF16 = currentUTF16

            while i < chars.count && !chars[i].isWhitespace {
                currentUTF16 += chars[i].utf16.count
                i += 1
            }

            let tokenText = String(chars[tokenStartChar..<i])
            let tokenLengthUTF16 = currentUTF16 - tokenStartUTF16
            rawTokens.append((tokenText, lineUTF16Start + tokenStartUTF16, tokenLengthUTF16))
        }

        return rawTokens.enumerated().map { idx, item in
            RawLineToken(
                pageIndex: pageIndex,
                rawText: item.text,
                utf16Start: item.utf16Start,
                utf16Length: item.utf16Length,
                isStartOfLine: idx == 0,
                isEndOfLine: idx == rawTokens.count - 1,
                ocrPageRect: nil
            )
        }
    }

    // MARK: - End-of-Line Hyphenation Merging

    private func mergeEndOfLineHyphenation(_ rawTokens: [RawLineToken]) -> [MergedToken] {
        var result: [MergedToken] = []
        result.reserveCapacity(rawTokens.count)

        var i = 0
        while i < rawTokens.count {
            let current = rawTokens[i]
            var combinedText = current.rawText
            var pieces: [MergedTokenPiece] = [
                MergedTokenPiece(
                    pageIndex: current.pageIndex,
                    utf16Start: current.utf16Start,
                    utf16Length: current.utf16Length,
                    rawText: current.rawText,
                    ocrPageRect: current.ocrPageRect
                )
            ]
            var lastRaw = current

            while lastRaw.isEndOfLine && (i + 1) < rawTokens.count {
                let next = rawTokens[i + 1]
                guard next.isStartOfLine else { break }

                if let mergeMode = hyphenationMergeMode(previousText: combinedText, nextText: next.rawText) {
                    switch mergeMode {
                    case .dropHyphen:
                        combinedText = String(combinedText.dropLast()) + next.rawText
                    case .keepHyphen:
                        combinedText = combinedText + next.rawText
                    }
                    pieces.append(
                        MergedTokenPiece(
                            pageIndex: next.pageIndex,
                            utf16Start: next.utf16Start,
                            utf16Length: next.utf16Length,
                            rawText: next.rawText,
                            ocrPageRect: next.ocrPageRect
                        )
                    )
                    lastRaw = next
                    i += 1
                } else {
                    break
                }
            }

            result.append(MergedToken(cleanedText: combinedText, pieces: pieces))
            i += 1
        }

        return result
    }

    private enum HyphenMergeMode {
        case dropHyphen
        case keepHyphen
    }

    private func hyphenationMergeMode(previousText: String, nextText: String) -> HyphenMergeMode? {
        guard let lastChar = previousText.last else { return nil }
        let isSoftHyphen = (lastChar == "\u{00AD}")
        let isRegularHyphen = (lastChar == "-" || lastChar == "\u{2010}")
        guard isSoftHyphen || isRegularHyphen else { return nil }

        let stem = previousText.dropLast()
        // Require at least 2 letters before the hyphen (or 1 letter for uppercase compounds like `E-\nMail`).
        let stemLetters = stem.filter(\.isLetter)
        guard !stemLetters.isEmpty else { return nil }
        guard let nextFirst = nextText.first, nextFirst.isLetter else { return nil }

        // Avoid merging German/English suspended compounds (`Vor-\nund Nachname`).
        let nextStemLower = nextText.trimmingCharacters(in: CharacterSet.letters.inverted).lowercased()
        if Self.suspendedCompoundConjunctions.contains(nextStemLower) {
            return nil
        }

        if isSoftHyphen {
            return .dropHyphen
        }

        if nextFirst.isLowercase {
            // Standard end-of-line word break (`Entwick-\nlung`, `compre-\nhensive`).
            guard stemLetters.count >= 2 else { return nil }
            return .dropHyphen
        }

        if nextFirst.isUppercase {
            // Hyphenated compound broken at line end (`Baden-\nWürttemberg`, `E-\nMail`).
            return .keepHyphen
        }

        return nil
    }

    private func endsWithLineBreakHyphen(_ text: String) -> Bool {
        guard let last = text.last else { return false }
        return last == "-" || last == "\u{00AD}" || last == "\u{2010}"
    }

    private func endsWithSentenceTerminal(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: "\"'”„“’»«)]}"))
        guard let last = trimmed.last else { return false }
        return last == "." || last == "!" || last == "?" || last == "…"
    }

    // MARK: - Word-to-PDF Span Resolution

    private func resolvePDFSpans(
        for word: WordSpan,
        in positionedTokens: [PositionedToken]
    ) -> [PDFWordSpan] {
        let wordStart = word.rangeInDocument.location
        let wordEnd = word.rangeInDocument.endLocation

        // Binary search for the positioned token containing `wordStart`.
        var low = 0
        var high = positionedTokens.count - 1
        var matchIdx: Int?

        while low <= high {
            let mid = (low + high) / 2
            let candidate = positionedTokens[mid]
            if wordStart < candidate.utf16Start {
                high = mid - 1
            } else if wordStart >= candidate.utf16End {
                low = mid + 1
            } else {
                matchIdx = mid
                break
            }
        }

        guard let matchIdx else { return [] }
        let positioned = positionedTokens[matchIdx]
        let pieces = positioned.token.pieces

        let leadingTrim = max(0, wordStart - positioned.utf16Start)
        let trailingTrim = max(0, positioned.utf16End - wordEnd)

        if pieces.count == 1 {
            let piece = pieces[0]
            let adjustedStart = piece.utf16Start + min(leadingTrim, piece.utf16Length)
            let adjustedLength = max(1, piece.utf16Length - leadingTrim - trailingTrim)
            let clampedLength = min(adjustedLength, max(0, (piece.utf16Start + piece.utf16Length) - adjustedStart))
            guard clampedLength > 0 else { return [] }
            return [
                PDFWordSpan(
                    pageIndex: piece.pageIndex,
                    location: adjustedStart,
                    length: clampedLength,
                    ocrPageRect: piece.ocrPageRect
                )
            ]
        }

        // Hyphenated multi-piece word: trim leading punctuation from the first piece and
        // trailing punctuation from the last piece while preserving every piece's exact page rect.
        var spans: [PDFWordSpan] = []
        spans.reserveCapacity(pieces.count)

        for (index, piece) in pieces.enumerated() {
            let isFirst = (index == 0)
            let isLast = (index == pieces.count - 1)

            let startTrim = isFirst ? min(leadingTrim, piece.utf16Length) : 0
            let endTrim = isLast ? min(trailingTrim, max(0, piece.utf16Length - startTrim)) : 0
            let adjustedStart = piece.utf16Start + startTrim
            let adjustedLength = max(0, piece.utf16Length - startTrim - endTrim)

            if adjustedLength > 0 {
                spans.append(
                    PDFWordSpan(
                        pageIndex: piece.pageIndex,
                        location: adjustedStart,
                        length: adjustedLength,
                        ocrPageRect: piece.ocrPageRect
                    )
                )
            }
        }

        return spans
    }
}
