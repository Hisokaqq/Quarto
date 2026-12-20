import Foundation

/// Pure, deterministic, `Sendable` sentence and clause chunker supporting both English and German.
struct TextChunker: Sendable {
    /// Target range for the fast-start opening chunk (Chunk 0 or post-seek opening slice).
    let fastStartMinLength: Int
    let fastStartMaxLength: Int
    /// Maximum character length for regular chunks to keep Core ML latency low and predictable.
    let maxChunkLength: Int

    init(
        fastStartMinLength: Int = 60,
        fastStartMaxLength: Int = 100,
        maxChunkLength: Int = 280
    ) {
        self.fastStartMinLength = fastStartMinLength
        self.fastStartMaxLength = fastStartMaxLength
        self.maxChunkLength = maxChunkLength
    }

    // MARK: - Language Rules (EN + DE)

    /// Case-insensitive abbreviations (without trailing dot) that must not trigger a sentence break.
    static let nonBreakingAbbreviations: Set<String> = [
        // English
        "dr", "mr", "mrs", "ms", "prof", "sr", "jr", "st", "vs", "etc",
        "eg", "ie", "no", "fig", "inc", "ltd", "corp", "vol", "rev", "est",
        "jan", "feb", "mar", "apr", "aug", "sep", "sept", "oct", "nov", "dec",
        // German
        "bzw", "ca", "nr", "vgl", "abs", "art", "evtl", "ggf", "inkl",
        "max", "min", "mio", "mrd", "usw", "hr", "fr", "str", "tel",
        "geb", "gest", "jh", "mär", "okt", "dez", "s", "ff", "ebd",
        "bsp", "bspw", "bzgl", "gem", "lt", "mind", "sog", "zzgl", "et", "al"
    ]

    /// Spaced two-part German abbreviations such as `z. B.`, `d. h.`, `u. a.`, `v. a.`, `z. T.`.
    static let spacedGermanAbbreviationPairs: Set<String> = [
        "z|b", "d|h", "u|a", "v|a", "z|t", "u|u", "o|ä", "s|o", "s|u", "m|e", "i|d", "i|a"
    ]

    /// German month names (lowercased) used to recognize ordinal dates like `20. Dezember`.
    static let germanMonthNames: Set<String> = [
        "januar", "jänner", "februar", "märz", "april", "mai", "juni",
        "juli", "august", "september", "oktober", "november", "dezember"
    ]

    /// German prepositions/articles that commonly precede an ordinal number (`am 20. ...`, `im 19. ...`).
    private static let germanOrdinalPreceders: Set<String> = [
        "am", "im", "zum", "zur", "vom", "den", "der", "die", "das", "dem", "des",
        "ein", "eine", "einen", "einem", "einer", "seit", "ab", "bis", "nach", "vor"
    ]

    private static let germanOrdinalFollowers: Set<String> = [
        "jahrhundert", "platz", "kapitel", "teil", "abschnitt", "stock",
        "klasse", "mal", "auflage", "band", "rang", "semester", "quartal"
    ]

    private static let closingQuotesAndBrackets: Set<Character> = [
        "\"", "'", "”", "“", "’", "‘", "«", "»", ")", "]", "}"
    ]

    private static let openingQuotesAndBrackets: Set<Character> = [
        "\"", "'", "“", "„", "‘", "‚", "«", "»", "(", "[", "{"
    ]

    private static let leadingStripPunctuation: Set<Character> = [
        "\"", "'", "“", "„", "‘", "‚", "«", "»", "(", "[", "{", "—", "–", "-", "…", "•"
    ]

    private static let trailingStripPunctuation: Set<Character> = [
        ".", ",", ";", ":", "!", "?", "…", "\"", "'", "”", "“", "’", "‘", "«", "»", ")", "]", "}", "—", "–"
    ]

    private static let clauseBreakPunctuation: Set<Character> = [
        ",", ";", ":", "—", "–"
    ]

    // MARK: - Public Chunking API

    /// Splits plain text into sentence/clause chunks preserving `paragraphIndex`, `chunkIndex`,
    /// display text, and exact UTF-16 word spans.
    func chunk(_ text: String, applyFastStart: Bool = true) -> [TextChunk] {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return []
        }

        let paragraphs = extractParagraphs(from: text)
        var chunks: [TextChunk] = []
        var nextChunkIndex = 0

        for (paragraphIndex, paragraph) in paragraphs.enumerated() {
            let sentenceSpans = splitIntoSentences(paragraph.text, baseUTF16Offset: paragraph.utf16Offset)

            for sentence in sentenceSpans {
                let isFirstChunk = applyFastStart && nextChunkIndex == 0
                let subSpans = splitSentenceToFitLimits(
                    sentence,
                    applyFastStartCap: isFirstChunk
                )

                for span in subSpans {
                    let words = extractWords(
                        in: span.text,
                        chunkDocumentUTF16Offset: span.utf16Offset
                    )
                    guard !words.isEmpty else { continue }

                    let chunk = TextChunk(
                        chunkIndex: nextChunkIndex,
                        paragraphIndex: paragraphIndex,
                        displayText: span.text,
                        spokenText: span.text,
                        sourceRange: UTF16Range(location: span.utf16Offset, length: span.utf16Length),
                        words: words
                    )
                    chunks.append(chunk)
                    nextChunkIndex += 1
                }
            }
        }

        return chunks
    }

    /// Splits a click-to-jump slice into a fast-start opening piece (~60–100 chars) plus an
    /// optional remainder slice when the slice exceeds `fastStartMaxLength`.
    func splitSliceForFastStart(_ slice: TextChunkSlice) -> (opening: TextChunkSlice, remainder: TextChunkSlice?) {
        guard slice.spokenText.count > fastStartMaxLength, slice.words.count > 1 else {
            return (slice, nil)
        }

        let chars = Array(slice.spokenText)
        let splitCharOffset = findPreferredSplitOffset(
            in: chars,
            minLength: fastStartMinLength,
            maxLength: fastStartMaxLength
        )

        guard let splitCharOffset, splitCharOffset > 0, splitCharOffset < chars.count else {
            return (slice, nil)
        }

        let prefixString = String(chars[..<splitCharOffset])
        let prefixUTF16Length = prefixString.utf16.count
        guard let firstWordStart = slice.words.first?.rangeInChunk.location else {
            return (slice, nil)
        }

        // Partition `slice.words` by whether each word begins before the split UTF-16 boundary.
        let cutoffInChunk = firstWordStart + prefixUTF16Length
        var splitWordArrayIndex = slice.words.firstIndex { $0.rangeInChunk.location >= cutoffInChunk } ?? slice.words.count
        splitWordArrayIndex = max(1, min(splitWordArrayIndex, slice.words.count - 1))

        let openingWords = Array(slice.words[..<splitWordArrayIndex])
        let remainderWords = Array(slice.words[splitWordArrayIndex...])

        guard let remainderFirstWord = remainderWords.first else {
            return (slice, nil)
        }

        let openingUTF16End = max(0, remainderFirstWord.rangeInChunk.location - firstWordStart)
        let nsSpoken = slice.spokenText as NSString
        guard openingUTF16End > 0, openingUTF16End < nsSpoken.length else {
            return (slice, nil)
        }

        let openingText = nsSpoken.substring(to: openingUTF16End)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let remainderText = nsSpoken.substring(from: openingUTF16End)
            .trimmingCharacters(in: .whitespacesAndNewlines)

        guard !openingText.isEmpty, !remainderText.isEmpty else {
            return (slice, nil)
        }

        let opening = TextChunkSlice(
            chunkIndex: slice.chunkIndex,
            startWordIndex: openingWords[0].wordIndex,
            spokenText: openingText,
            words: openingWords
        )
        let remainder = TextChunkSlice(
            chunkIndex: slice.chunkIndex,
            startWordIndex: remainderWords[0].wordIndex,
            spokenText: remainderText,
            words: remainderWords
        )
        return (opening, remainder)
    }

    // MARK: - Internal Helpers Shared with PDFDocumentIndexer

    struct TextSpan: Sendable {
        let text: String
        let utf16Offset: Int
        var utf16Length: Int { text.utf16.count }
    }

    /// Splits a single paragraph string into trimmed sentence spans with UTF-16 offsets
    /// relative to `baseUTF16Offset`.
    func splitIntoSentences(_ paragraph: String, baseUTF16Offset: Int) -> [TextSpan] {
        let chars = Array(paragraph)
        guard !chars.isEmpty else { return [] }

        let utf16Offsets = buildUTF16OffsetTable(for: chars)
        var spans: [TextSpan] = []

        var sentenceStart = 0
        var index = 0

        while index < chars.count {
            let ch = chars[index]

            if ch == "." || ch == "!" || ch == "?" || ch == "…" {
                if let boundaryEnd = sentenceBoundaryEndIndex(in: chars, punctuationIndex: index) {
                    if let span = makeTrimmedSpan(
                        chars: chars,
                        utf16Offsets: utf16Offsets,
                        startCharIndex: sentenceStart,
                        endCharIndex: boundaryEnd,
                        baseUTF16Offset: baseUTF16Offset
                    ) {
                        spans.append(span)
                    }
                    sentenceStart = boundaryEnd
                    index = boundaryEnd
                    continue
                } else if ch == "." {
                    // Skip over consecutive ellipsis dots so we don't re-evaluate mid-ellipsis.
                    while index + 1 < chars.count && chars[index + 1] == "." {
                        index += 1
                    }
                }
            }

            index += 1
        }

        if sentenceStart < chars.count {
            if let span = makeTrimmedSpan(
                chars: chars,
                utf16Offsets: utf16Offsets,
                startCharIndex: sentenceStart,
                endCharIndex: chars.count,
                baseUTF16Offset: baseUTF16Offset
            ) {
                spans.append(span)
            }
        }

        return spans
    }

    /// Splits a sentence span to satisfy `fastStartMaxLength` (for Chunk 0) and `maxChunkLength`.
    func splitSentenceToFitLimits(
        _ sentence: TextSpan,
        applyFastStartCap: Bool
    ) -> [TextSpan] {
        let chars = Array(sentence.text)
        let utf16Offsets = buildUTF16OffsetTable(for: chars)
        var results: [TextSpan] = []

        var cursor = 0
        var needsFastStart = applyFastStartCap

        while cursor < chars.count {
            // Skip leading whitespace.
            while cursor < chars.count && chars[cursor].isWhitespace {
                cursor += 1
            }
            guard cursor < chars.count else { break }

            let remainingCount = chars.count - cursor
            let limit = needsFastStart ? fastStartMaxLength : maxChunkLength
            let minTarget = needsFastStart ? fastStartMinLength : max(60, maxChunkLength / 2)

            if remainingCount <= limit {
                if let span = makeTrimmedSpan(
                    chars: chars,
                    utf16Offsets: utf16Offsets,
                    startCharIndex: cursor,
                    endCharIndex: chars.count,
                    baseUTF16Offset: sentence.utf16Offset
                ) {
                    results.append(span)
                }
                break
            }

            let sliceChars = Array(chars[cursor...])
            let relativeSplit = findPreferredSplitOffset(
                in: sliceChars,
                minLength: minTarget,
                maxLength: limit
            ) ?? min(limit, remainingCount)

            let splitEnd = cursor + max(1, relativeSplit)
            if let span = makeTrimmedSpan(
                chars: chars,
                utf16Offsets: utf16Offsets,
                startCharIndex: cursor,
                endCharIndex: splitEnd,
                baseUTF16Offset: sentence.utf16Offset
            ) {
                results.append(span)
            }

            cursor = splitEnd
            needsFastStart = false
        }

        return results
    }

    /// Extracts words and exact UTF-16 ranges inside `chunkText`.
    /// Guaranteed: `(chunkText as NSString).substring(with: word.utf16RangeInChunk) == word.text`.
    func extractWords(
        in chunkText: String,
        chunkDocumentUTF16Offset: Int
    ) -> [WordSpan] {
        let chars = Array(chunkText)
        let utf16Offsets = buildUTF16OffsetTable(for: chars)
        var rawTokens: [(start: Int, end: Int)] = []

        var idx = 0
        while idx < chars.count {
            while idx < chars.count && chars[idx].isWhitespace {
                idx += 1
            }
            guard idx < chars.count else { break }
            let tokenStart = idx
            while idx < chars.count && !chars[idx].isWhitespace {
                idx += 1
            }
            rawTokens.append((start: tokenStart, end: idx))
        }

        var words: [WordSpan] = []
        words.reserveCapacity(rawTokens.count)

        for token in rawTokens {
            var wordStart = token.start
            let wordEnd = token.end

            // Strip leading opening punctuation / quotes.
            while wordStart < wordEnd && Self.leadingStripPunctuation.contains(chars[wordStart]) {
                wordStart += 1
            }

            // Strip trailing punctuation while preserving abbreviation periods (e.g., `Dr.`, `e.g.`, `U.S.`, `z.`).
            var trailingStart = wordEnd
            while trailingStart > wordStart {
                let candidate = chars[trailingStart - 1]
                guard Self.trailingStripPunctuation.contains(candidate) else { break }

                if candidate == "." {
                    let coreWithDot = String(chars[wordStart..<trailingStart])
                    if shouldKeepTrailingPeriodOnWord(coreWithDot, atEndOfChunk: trailingStart == chars.count) {
                        break
                    }
                }
                trailingStart -= 1
            }

            let trailingPunct = String(chars[trailingStart..<wordEnd])

            if wordStart >= trailingStart {
                // Standalone punctuation token (e.g., `"—"` between spaces): attach pause to previous word.
                let standalone = String(chars[token.start..<token.end])
                if let last = words.popLast() {
                    let updated = WordSpan(
                        wordIndex: last.wordIndex,
                        text: last.text,
                        rangeInChunk: last.rangeInChunk,
                        rangeInDocument: last.rangeInDocument,
                        trailingPunctuation: last.trailingPunctuation + standalone,
                        pdfSpans: last.pdfSpans
                    )
                    words.append(updated)
                }
                continue
            }

            let wordText = String(chars[wordStart..<trailingStart])
            let chunkUTF16Start = utf16Offsets[wordStart]
            let chunkUTF16Length = utf16Offsets[trailingStart] - chunkUTF16Start

            let word = WordSpan(
                wordIndex: words.count,
                text: wordText,
                rangeInChunk: UTF16Range(location: chunkUTF16Start, length: chunkUTF16Length),
                rangeInDocument: UTF16Range(
                    location: chunkDocumentUTF16Offset + chunkUTF16Start,
                    length: chunkUTF16Length
                ),
                trailingPunctuation: trailingPunct
            )
            words.append(word)
        }

        return words
    }

    // MARK: - Private Sentence Boundary Engine

    private func extractParagraphs(from text: String) -> [TextSpan] {
        let chars = Array(text)
        let utf16Offsets = buildUTF16OffsetTable(for: chars)
        var paragraphs: [TextSpan] = []

        var lineStart = 0
        var i = 0
        while i < chars.count {
            let ch = chars[i]
            if ch == "\n" || ch == "\r" {
                if let span = makeTrimmedSpan(
                    chars: chars,
                    utf16Offsets: utf16Offsets,
                    startCharIndex: lineStart,
                    endCharIndex: i,
                    baseUTF16Offset: 0
                ) {
                    paragraphs.append(span)
                }
                if ch == "\r" && i + 1 < chars.count && chars[i + 1] == "\n" {
                    i += 1
                }
                lineStart = i + 1
            }
            i += 1
        }

        if lineStart < chars.count {
            if let span = makeTrimmedSpan(
                chars: chars,
                utf16Offsets: utf16Offsets,
                startCharIndex: lineStart,
                endCharIndex: chars.count,
                baseUTF16Offset: 0
            ) {
                paragraphs.append(span)
            }
        }

        return paragraphs
    }

    /// Returns the exclusive character end index of a sentence if `punctuationIndex` closes a
    /// sentence, or `nil` if the punctuation is non-breaking (abbreviation, decimal, date, etc.).
    private func sentenceBoundaryEndIndex(in chars: [Character], punctuationIndex: Int) -> Int? {
        let ch = chars[punctuationIndex]

        // 1. Handle ellipsis (`...` or `…`).
        if ch == "…" || (ch == "." && isPartOfEllipsis(in: chars, at: punctuationIndex)) {
            var end = punctuationIndex + 1
            if ch == "." {
                while end < chars.count && chars[end] == "." {
                    end += 1
                }
            }
            end = consumeClosingQuotes(in: chars, from: end)
            return endsSentenceAfterClosingPunctuation(in: chars, indexAfterClosing: end, isEllipsis: true)
                ? end
                : nil
        }

        // 2. Handle `!` and `?`.
        if ch == "!" || ch == "?" {
            var end = punctuationIndex + 1
            while end < chars.count && (chars[end] == "!" || chars[end] == "?") {
                end += 1
            }
            end = consumeClosingQuotes(in: chars, from: end)
            return endsSentenceAfterClosingPunctuation(in: chars, indexAfterClosing: end, isEllipsis: false)
                ? end
                : nil
        }

        // 3. Handle `.` (period).
        guard ch == "." else { return nil }

        // Decimal or dotted numeric date (`3.14`, `20.12.2026`) or domain/abbreviation interior (`e.g.`, `U.S.`).
        if punctuationIndex + 1 < chars.count {
            let next = chars[punctuationIndex + 1]
            if next.isLetter || next.isNumber || next == "/" || next == "," || next == ";" || next == ":" {
                return nil
            }
        }

        let tokenBeforeDot = precedingToken(in: chars, before: punctuationIndex)
        let lowerToken = tokenBeforeDot.lowercased()

        // Multi-period abbreviations (`e.g.`, `i.e.`, `U.S.`, `z.B.`, `d.h.`, `u.a.`, `Ph.D.`).
        if tokenBeforeDot.contains(".") {
            let afterClosing = consumeClosingQuotes(in: chars, from: punctuationIndex + 1)
            if afterClosing >= chars.count {
                return afterClosing
            }
            // Keep inline abbreviations attached to the rest of the sentence.
            return nil
        }

        // Known EN & DE abbreviations (`Dr.`, `Mr.`, `Mrs.`, `Ms.`, `Prof.`, `vs.`, `bzw.`, `ca.`, `Nr.`, `vgl.`, ...).
        if Self.nonBreakingAbbreviations.contains(lowerToken) {
            return nil
        }

        // Spaced two-part German abbreviations (`z. B.`, `d. h.`, `u. a.`, `v. a.`, `z. T.`).
        let afterDot = consumeClosingQuotes(in: chars, from: punctuationIndex + 1)
        let nextWord = followingWordToken(in: chars, from: afterDot)
        if let nextWord, nextWord.hasSuffix(".") {
            let nextStem = String(nextWord.dropLast()).lowercased()
            if Self.spacedGermanAbbreviationPairs.contains("\(lowerToken)|\(nextStem)") {
                return nil
            }
        }
        if let prevWord = previousSpaceSeparatedToken(in: chars, beforeTokenEndingAt: punctuationIndex),
           prevWord.hasSuffix(".") {
            let prevStem = String(prevWord.dropLast()).lowercased()
            if Self.spacedGermanAbbreviationPairs.contains("\(prevStem)|\(lowerToken)") {
                return nil
            }
        }

        // German ordinal dates & ordinal numbers (`20. Dezember`, `1. Januar`, `am 5. Mai`, `im 20. Jahrhundert`).
        if !tokenBeforeDot.isEmpty && tokenBeforeDot.allSatisfy(\.isASCII) && tokenBeforeDot.allSatisfy(\.isNumber) {
            if tokenBeforeDot.count <= 2 {
                if let nextWord {
                    let cleanNext = nextWord.trimmingCharacters(in: CharacterSet.letters.inverted).lowercased()
                    if Self.germanMonthNames.contains(cleanNext) || Self.germanOrdinalFollowers.contains(cleanNext) {
                        return nil
                    }
                    if let firstNextChar = nextWord.first, firstNextChar.isLowercase {
                        return nil
                    }
                }
                if let prevWord = previousSpaceSeparatedToken(in: chars, beforeTokenEndingAt: punctuationIndex) {
                    let cleanPrev = prevWord.trimmingCharacters(in: CharacterSet.letters.inverted).lowercased()
                    if Self.germanOrdinalPreceders.contains(cleanPrev) {
                        return nil
                    }
                }
            }
        }

        // Single uppercase initial followed by another capitalized word (`J. K. Rowling`, `John F. Kennedy`).
        if tokenBeforeDot.count == 1,
           let scalar = tokenBeforeDot.first,
           scalar.isUppercase,
           let nextWord,
           let firstNext = nextWord.first,
           firstNext.isUppercase {
            return nil
        }

        return endsSentenceAfterClosingPunctuation(in: chars, indexAfterClosing: afterDot, isEllipsis: false)
            ? afterDot
            : nil
    }

    private func isPartOfEllipsis(in chars: [Character], at index: Int) -> Bool {
        let prevIsDot = index > 0 && chars[index - 1] == "."
        let nextIsDot = index + 1 < chars.count && chars[index + 1] == "."
        return prevIsDot || nextIsDot
    }

    private func consumeClosingQuotes(in chars: [Character], from index: Int) -> Int {
        var cursor = index
        while cursor < chars.count && Self.closingQuotesAndBrackets.contains(chars[cursor]) {
            cursor += 1
        }
        return cursor
    }

    private func endsSentenceAfterClosingPunctuation(
        in chars: [Character],
        indexAfterClosing: Int,
        isEllipsis: Bool
    ) -> Bool {
        // End of paragraph always closes the sentence.
        if indexAfterClosing >= chars.count {
            return true
        }

        let immediate = chars[indexAfterClosing]

        // Dialogue tags attached via comma/semicolon (`„Das stimmt!“, sagte er.`).
        if immediate == "," || immediate == ";" || immediate == ":" {
            return false
        }

        // Must have whitespace separating sentences.
        guard immediate.isWhitespace else {
            return false
        }

        // Find first non-whitespace character after the gap.
        var nextIdx = indexAfterClosing
        while nextIdx < chars.count && chars[nextIdx].isWhitespace {
            nextIdx += 1
        }
        guard nextIdx < chars.count else { return true }

        // Skip any opening quotes/brackets on the next sentence (`„Guten Tag.“`, `“Hello.”`, `»Hallo«`).
        var contentIdx = nextIdx
        while contentIdx < chars.count && Self.openingQuotesAndBrackets.contains(chars[contentIdx]) {
            contentIdx += 1
        }
        guard contentIdx < chars.count else { return true }

        let nextContentChar = chars[contentIdx]
        if nextContentChar.isLowercase {
            // Lowercase dialogue tag (`“Wait!” she whispered.`) or lowercase continuation after ellipsis.
            return false
        }

        if isEllipsis {
            return nextContentChar.isUppercase
        }

        return true
    }

    private func precedingToken(in chars: [Character], before dotIndex: Int) -> String {
        var start = dotIndex
        while start > 0 {
            let prev = chars[start - 1]
            if prev.isLetter || prev.isNumber || prev == "." {
                start -= 1
            } else {
                break
            }
        }
        return String(chars[start..<dotIndex])
    }

    private func previousSpaceSeparatedToken(in chars: [Character], beforeTokenEndingAt dotIndex: Int) -> String? {
        var tokenStart = dotIndex
        while tokenStart > 0 && !chars[tokenStart - 1].isWhitespace {
            tokenStart -= 1
        }
        var prevEnd = tokenStart
        while prevEnd > 0 && chars[prevEnd - 1].isWhitespace {
            prevEnd -= 1
        }
        guard prevEnd > 0 else { return nil }
        var prevStart = prevEnd
        while prevStart > 0 && !chars[prevStart - 1].isWhitespace {
            prevStart -= 1
        }
        return String(chars[prevStart..<prevEnd])
    }

    private func followingWordToken(in chars: [Character], from index: Int) -> String? {
        var start = index
        while start < chars.count && chars[start].isWhitespace {
            start += 1
        }
        guard start < chars.count else { return nil }
        var end = start
        while end < chars.count && !chars[end].isWhitespace {
            end += 1
        }
        return String(chars[start..<end])
    }

    // MARK: - Length Splitting Helpers

    /// Finds the best split index (exclusive character count) inside `chars`, preferring a clause
    /// punctuation boundary in `[minLength...maxLength]`, falling back to the last word boundary
    /// `<= maxLength`.
    private func findPreferredSplitOffset(
        in chars: [Character],
        minLength: Int,
        maxLength: Int
    ) -> Int? {
        guard chars.count > maxLength else { return nil }

        let cappedMax = min(maxLength, chars.count - 1)
        let clauseMin = max(1, min(minLength, cappedMax))

        // 1. Prefer clause punctuation (`,`, `;`, `:`, `—`, `–`) followed by whitespace within `[minLength...maxLength]`.
        var bestClauseEnd: Int?
        for i in stride(from: cappedMax - 1, through: clauseMin - 1, by: -1) {
            if Self.clauseBreakPunctuation.contains(chars[i]) {
                let end = i + 1
                if end < chars.count && chars[end].isWhitespace {
                    bestClauseEnd = end
                    break
                }
            }
        }
        if let bestClauseEnd {
            return bestClauseEnd
        }

        // 2. Also accept a clause break slightly below `minLength` (down to 65% of `minLength`) if available.
        let relaxedClauseMin = max(20, (minLength * 65) / 100)
        if relaxedClauseMin < clauseMin {
            for i in stride(from: clauseMin - 1, through: relaxedClauseMin, by: -1) {
                if Self.clauseBreakPunctuation.contains(chars[i]) {
                    let end = i + 1
                    if end < chars.count && chars[end].isWhitespace {
                        return end
                    }
                }
            }
        }

        // 3. Fall back to the last whitespace boundary at or before `maxLength`.
        for i in stride(from: cappedMax, through: 1, by: -1) {
            if chars[i].isWhitespace {
                return i
            }
        }

        // 4. Single unbroken token exceeding `maxLength`: find the first space after `maxLength`,
        // or hard-split at `maxLength` if the single token is truly enormous.
        for i in (cappedMax + 1)..<chars.count {
            if chars[i].isWhitespace {
                return i
            }
        }
        return cappedMax
    }

    // MARK: - Word & UTF-16 Helpers

    private func shouldKeepTrailingPeriodOnWord(_ wordWithDot: String, atEndOfChunk: Bool) -> Bool {
        guard wordWithDot.hasSuffix(".") else { return false }
        let stem = String(wordWithDot.dropLast())
        guard !stem.isEmpty else { return false }

        // Multi-dot abbreviations (`e.g.`, `i.e.`, `U.S.`, `z.B.`, `d.h.`, `u.a.`).
        if stem.contains(".") && stem.contains(where: \.isLetter) {
            return true
        }
        // Known EN/DE abbreviations (`Dr.`, `Prof.`, `Nr.`, `bzw.`, ...).
        if Self.nonBreakingAbbreviations.contains(stem.lowercased()) {
            return !atEndOfChunk || stem.count <= 4
        }
        // Single-letter abbreviation part (`z.`, `B.`, `d.`, `h.`, `u.`, `a.`, `J.`, `K.`).
        if stem.count == 1, let first = stem.first, first.isLetter, !atEndOfChunk {
            return true
        }
        return false
    }

    private func buildUTF16OffsetTable(for chars: [Character]) -> [Int] {
        var offsets: [Int] = []
        offsets.reserveCapacity(chars.count + 1)
        var current = 0
        for ch in chars {
            offsets.append(current)
            current += ch.utf16.count
        }
        offsets.append(current)
        return offsets
    }

    private func makeTrimmedSpan(
        chars: [Character],
        utf16Offsets: [Int],
        startCharIndex: Int,
        endCharIndex: Int,
        baseUTF16Offset: Int
    ) -> TextSpan? {
        var start = startCharIndex
        var end = endCharIndex
        while start < end && chars[start].isWhitespace {
            start += 1
        }
        while end > start && chars[end - 1].isWhitespace {
            end -= 1
        }
        guard start < end else { return nil }
        let text = String(chars[start..<end])
        return TextSpan(
            text: text,
            utf16Offset: baseUTF16Offset + utf16Offsets[start]
        )
    }
}
