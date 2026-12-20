import Foundation

/// Result of parsing a Markdown (`.md` / `.markdown`) document into clean spoken chunks,
/// visual block/inline styling metadata, and an H1–H3 outline tree.
struct ParsedMarkdownDocument: Sendable {
    let title: String?
    let chunks: [TextChunk]
    let chunkMetadata: [Int: ChunkDisplayMetadata]
    let outline: [OutlineNode]
    let plainTextForDetection: String
}

/// Offline Markdown parser that strips syntax (`**`, `*`, `` ` ``, `[text](url)`, `#`, `>`, lists)
/// so TTS speaks natural prose while preserving rich editorial styling and H1–H3 navigation.
struct MarkdownParser: Sendable {
    private let chunker: TextChunker

    init(chunker: TextChunker = TextChunker()) {
        self.chunker = chunker
    }

    func parse(_ markdown: String) -> ParsedMarkdownDocument {
        let normalized = markdown
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        let lines = normalized.components(separatedBy: "\n")
        var blocks: [StructuredBlock] = []
        var headingBlockIndices: [(blockIndex: Int, title: String, level: Int)] = []
        var firstH1Title: String?

        var paragraphBuffer: [String] = []
        var blockquoteBuffer: [String] = []
        var inFencedCodeBlock = false
        var codeBuffer: [String] = []

        func flushParagraph() {
            guard !paragraphBuffer.isEmpty else { return }
            let joined = paragraphBuffer.joined(separator: " ")
            paragraphBuffer.removeAll()
            let stripped = stripInlineMarkdown(joined)
            if !stripped.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                blocks.append(StructuredBlock(style: .paragraph, text: stripped.text, inlineRuns: stripped.runs))
            }
        }

        func flushBlockquote() {
            guard !blockquoteBuffer.isEmpty else { return }
            let joined = blockquoteBuffer.joined(separator: " ")
            blockquoteBuffer.removeAll()
            let stripped = stripInlineMarkdown(joined)
            if !stripped.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                blocks.append(StructuredBlock(style: .blockquote, text: stripped.text, inlineRuns: stripped.runs))
            }
        }

        func flushCodeBlock() {
            guard !codeBuffer.isEmpty else { return }
            let joined = codeBuffer.joined(separator: "\n")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            codeBuffer.removeAll()
            if !joined.isEmpty {
                blocks.append(StructuredBlock(style: .codeBlock, text: joined))
            }
        }

        for rawLine in lines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)

            // Fenced code blocks (``` or ~~~)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                flushParagraph()
                flushBlockquote()
                if inFencedCodeBlock {
                    flushCodeBlock()
                    inFencedCodeBlock = false
                } else {
                    inFencedCodeBlock = true
                }
                continue
            }

            if inFencedCodeBlock {
                codeBuffer.append(rawLine)
                continue
            }

            // Blank line separates paragraphs / blockquotes
            if trimmed.isEmpty {
                flushParagraph()
                flushBlockquote()
                continue
            }

            // Horizontal rules (---, ***, ___) — skip so TTS doesn't read punctuation
            if isHorizontalRule(trimmed) {
                flushParagraph()
                flushBlockquote()
                continue
            }

            // ATX Headings (#, ##, ###, ####)
            if let heading = parseATXHeading(trimmed) {
                flushParagraph()
                flushBlockquote()
                let stripped = stripInlineMarkdown(heading.title)
                let cleanTitle = stripped.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleanTitle.isEmpty else { continue }

                let style: ReadingBlockStyle = switch heading.level {
                case 1: .heading1
                case 2: .heading2
                default: .heading3
                }

                if heading.level == 1, firstH1Title == nil {
                    firstH1Title = cleanTitle
                }

                let blockIdx = blocks.count
                blocks.append(StructuredBlock(style: style, text: cleanTitle, inlineRuns: stripped.runs))
                if heading.level <= 3 {
                    headingBlockIndices.append((blockIndex: blockIdx, title: cleanTitle, level: heading.level - 1))
                }
                continue
            }

            // Blockquote lines (> ...)
            if trimmed.hasPrefix(">") {
                flushParagraph()
                var content = String(trimmed.dropFirst())
                if content.hasPrefix(" ") {
                    content.removeFirst()
                }
                let cleanLine = content.trimmingCharacters(in: .whitespaces)
                if !cleanLine.isEmpty {
                    blockquoteBuffer.append(cleanLine)
                }
                continue
            } else {
                flushBlockquote()
            }

            // Unordered or ordered list items (- , * , + , 1. )
            if let listContent = parseListItem(trimmed) {
                flushParagraph()
                let stripped = stripInlineMarkdown(listContent)
                let cleanText = stripped.text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !cleanText.isEmpty {
                    blocks.append(StructuredBlock(style: .listItem, text: cleanText, inlineRuns: stripped.runs))
                }
                continue
            }

            paragraphBuffer.append(trimmed)
        }

        flushParagraph()
        flushBlockquote()
        if inFencedCodeBlock {
            flushCodeBlock()
        }

        let built = StructuredChunkBuilder.build(from: blocks, chunker: chunker)

        let outlineEntries: [(title: String, level: Int, chunkIndex: Int)] = headingBlockIndices.compactMap { entry in
            guard let chunkIdx = built.blockFirstChunkIndex[entry.blockIndex] else { return nil }
            return (title: entry.title, level: entry.level, chunkIndex: chunkIdx)
        }
        let outline = DocumentOutlineExtractor.buildTree(from: outlineEntries)

        let plainForDetection = blocks.prefix(40).map(\.text).joined(separator: " ")

        return ParsedMarkdownDocument(
            title: firstH1Title,
            chunks: built.chunks,
            chunkMetadata: built.metadata,
            outline: outline,
            plainTextForDetection: plainForDetection
        )
    }

    // MARK: - Block Helpers

    private func isHorizontalRule(_ line: String) -> Bool {
        let stripped = line.replacingOccurrences(of: " ", with: "")
        guard stripped.count >= 3 else { return false }
        let unique = Set(stripped)
        return unique.count == 1 && (unique.contains("-") || unique.contains("*") || unique.contains("_"))
    }

    private func parseATXHeading(_ line: String) -> (level: Int, title: String)? {
        guard line.hasPrefix("#") else { return nil }
        var level = 0
        for ch in line {
            if ch == "#" {
                level += 1
            } else {
                break
            }
        }
        guard level >= 1 && level <= 6 else { return nil }
        let remainder = line.dropFirst(level)
        guard remainder.first == " " || remainder.first == "\t" else { return nil }
        let title = remainder
            .trimmingCharacters(in: .whitespaces)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            .trimmingCharacters(in: .whitespaces)
        return (level: level, title: title)
    }

    private func parseListItem(_ line: String) -> String? {
        if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("+ ") {
            return String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        // Ordered list item: e.g. "1. Item" or "12) Item"
        var digitCount = 0
        for ch in line {
            if ch.isNumber {
                digitCount += 1
            } else {
                break
            }
        }
        if digitCount > 0 && digitCount <= 4 {
            let afterDigits = line.dropFirst(digitCount)
            if (afterDigits.hasPrefix(". ") || afterDigits.hasPrefix(") ")) {
                return String(afterDigits.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    // MARK: - Inline Markdown Stripper (preserving UTF-16 style runs)

    struct StrippedInlineResult {
        let text: String
        let runs: [InlineStyleRun]
    }

    /// Strips inline Markdown tokens (`[label](url)`, `![alt](url)`, `**bold**`, `__bold__`,
    /// `*italic*`, `_italic_`, `` `code` ``, `~~strike~~`) into clean readable/spoken prose
    /// while recording exact UTF-16 ranges for visual bold/italic/code styling.
    func stripInlineMarkdown(_ input: String) -> StrippedInlineResult {
        // First collapse links and images before scanning emphasis tokens so link labels can still be styled.
        let withoutLinks = stripLinksAndImages(input)

        var output = ""
        var runs: [InlineStyleRun] = []
        let chars = Array(withoutLinks)
        let count = chars.count
        var i = 0

        func currentUTF16Offset() -> Int {
            output.utf16.count
        }

        while i < count {
            // Backslash escape: \* -> *
            if chars[i] == "\\", i + 1 < count {
                let next = chars[i + 1]
                if "\\`*_{}[]()#+-.!~".contains(next) {
                    output.append(next)
                    i += 2
                    continue
                }
            }

            // Inline code: `code`
            if chars[i] == "`" {
                if let closeIdx = findClosingSingle(chars, from: i + 1, delimiter: "`") {
                    let startOffset = currentUTF16Offset()
                    let inner = String(chars[(i + 1)..<closeIdx])
                    output.append(inner)
                    let length = currentUTF16Offset() - startOffset
                    if length > 0 {
                        runs.append(InlineStyleRun(range: UTF16Range(location: startOffset, length: length), kind: .code))
                    }
                    i = closeIdx + 1
                    continue
                }
            }

            // Bold: **text** or __text__
            if i + 1 < count && ((chars[i] == "*" && chars[i + 1] == "*") || (chars[i] == "_" && chars[i + 1] == "_")) {
                let delim = chars[i]
                if let closeIdx = findClosingDouble(chars, from: i + 2, delimiter: delim) {
                    let startOffset = currentUTF16Offset()
                    let innerRaw = String(chars[(i + 2)..<closeIdx])
                    let nested = stripInlineMarkdown(innerRaw)
                    output.append(nested.text)
                    let length = currentUTF16Offset() - startOffset
                    if length > 0 {
                        runs.append(InlineStyleRun(range: UTF16Range(location: startOffset, length: length), kind: .bold))
                        for nestedRun in nested.runs {
                            runs.append(
                                InlineStyleRun(
                                    range: UTF16Range(
                                        location: startOffset + nestedRun.range.location,
                                        length: nestedRun.range.length
                                    ),
                                    kind: nestedRun.kind
                                )
                            )
                        }
                    }
                    i = closeIdx + 2
                    continue
                }
            }

            // Strikethrough: ~~text~~ -> strip tildes cleanly
            if i + 1 < count && chars[i] == "~" && chars[i + 1] == "~" {
                if let closeIdx = findClosingDouble(chars, from: i + 2, delimiter: "~") {
                    let innerRaw = String(chars[(i + 2)..<closeIdx])
                    let nested = stripInlineMarkdown(innerRaw)
                    let startOffset = currentUTF16Offset()
                    output.append(nested.text)
                    for nestedRun in nested.runs {
                        runs.append(
                            InlineStyleRun(
                                range: UTF16Range(
                                    location: startOffset + nestedRun.range.location,
                                    length: nestedRun.range.length
                                ),
                                kind: nestedRun.kind
                            )
                        )
                    }
                    i = closeIdx + 2
                    continue
                }
            }

            // Italic: *text* or _text_ (avoid splitting snake_case words like foo_bar_baz)
            if chars[i] == "*" || chars[i] == "_" {
                let delim = chars[i]
                let prevIsWordChar = i > 0 && (chars[i - 1].isLetter || chars[i - 1].isNumber)
                let nextIsSpace = i + 1 < count && chars[i + 1].isWhitespace
                if !(delim == "_" && prevIsWordChar), !nextIsSpace,
                   let closeIdx = findClosingSingle(chars, from: i + 1, delimiter: delim),
                   closeIdx > i + 1,
                   !chars[closeIdx - 1].isWhitespace {
                    let afterCloseIsWordChar = closeIdx + 1 < count && (chars[closeIdx + 1].isLetter || chars[closeIdx + 1].isNumber)
                    if !(delim == "_" && afterCloseIsWordChar) {
                        let startOffset = currentUTF16Offset()
                        let inner = String(chars[(i + 1)..<closeIdx])
                        output.append(inner)
                        let length = currentUTF16Offset() - startOffset
                        if length > 0 {
                            runs.append(InlineStyleRun(range: UTF16Range(location: startOffset, length: length), kind: .italic))
                        }
                        i = closeIdx + 1
                        continue
                    }
                }
            }

            output.append(chars[i])
            i += 1
        }

        return StrippedInlineResult(text: output, runs: runs)
    }

    private func stripLinksAndImages(_ input: String) -> String {
        let chars = Array(input)
        let count = chars.count
        var result = ""
        var i = 0

        while i < count {
            let isImage = chars[i] == "!" && i + 1 < count && chars[i + 1] == "["
            let isLink = chars[i] == "["
            if isImage || isLink {
                let bracketStart = isImage ? i + 1 : i
                if let closeBracket = findClosingSingle(chars, from: bracketStart + 1, delimiter: "]"),
                   closeBracket + 1 < count,
                   chars[closeBracket + 1] == "(",
                   let closeParen = findClosingSingle(chars, from: closeBracket + 2, delimiter: ")") {
                    let label = String(chars[(bracketStart + 1)..<closeBracket])
                    if !label.isEmpty {
                        result.append(label)
                    }
                    i = closeParen + 1
                    continue
                }
            }
            result.append(chars[i])
            i += 1
        }
        return result
    }

    private func findClosingSingle(_ chars: [Character], from start: Int, delimiter: Character) -> Int? {
        var idx = start
        while idx < chars.count {
            if chars[idx] == "\\" {
                idx += 2
                continue
            }
            if chars[idx] == delimiter {
                return idx
            }
            idx += 1
        }
        return nil
    }

    private func findClosingDouble(_ chars: [Character], from start: Int, delimiter: Character) -> Int? {
        var idx = start
        while idx + 1 < chars.count {
            if chars[idx] == "\\" {
                idx += 2
                continue
            }
            if chars[idx] == delimiter && chars[idx + 1] == delimiter {
                return idx
            }
            idx += 1
        }
        return nil
    }
}
