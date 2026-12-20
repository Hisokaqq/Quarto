import Foundation

/// Visual block kind for Markdown, EPUB, and structured text documents.
enum ReadingBlockStyle: String, Sendable, Equatable, Hashable, Codable {
    case heading1
    case heading2
    case heading3
    case paragraph
    case blockquote
    case listItem
    case codeBlock
}

/// Inline typographic emphasis range within a chunk's clean `displayText`.
enum InlineStyleKind: String, Sendable, Equatable, Hashable, Codable {
    case bold
    case italic
    case code
}

/// UTF-16 inline formatting span inside a stripped `TextChunk.displayText` so visual styling
/// aligns 1:1 with `WordSpan.rangeInChunk` without altering spoken TTS text.
struct InlineStyleRun: Sendable, Equatable, Hashable, Codable {
    let range: UTF16Range
    let kind: InlineStyleKind
}

/// Intermediate parsed block emitted by `MarkdownParser` and `EPUBParser` before sentence chunking.
struct StructuredBlock: Sendable, Equatable {
    let style: ReadingBlockStyle
    let text: String
    let inlineRuns: [InlineStyleRun]
    let chapterIndex: Int?
    let chapterTitle: String?

    init(
        style: ReadingBlockStyle,
        text: String,
        inlineRuns: [InlineStyleRun] = [],
        chapterIndex: Int? = nil,
        chapterTitle: String? = nil
    ) {
        self.style = style
        self.text = text
        self.inlineRuns = inlineRuns
        self.chapterIndex = chapterIndex
        self.chapterTitle = chapterTitle
    }
}

/// Per-chunk visual presentation metadata keyed by `TextChunk.chunkIndex`.
struct ChunkDisplayMetadata: Sendable, Equatable, Hashable {
    let blockStyle: ReadingBlockStyle
    let chapterIndex: Int?
    let chapterTitle: String?
    let isFirstChunkOfChapter: Bool
    let isFirstChunkOfBlock: Bool
    let inlineRuns: [InlineStyleRun]

    init(
        blockStyle: ReadingBlockStyle,
        chapterIndex: Int? = nil,
        chapterTitle: String? = nil,
        isFirstChunkOfChapter: Bool = false,
        isFirstChunkOfBlock: Bool = false,
        inlineRuns: [InlineStyleRun] = []
    ) {
        self.blockStyle = blockStyle
        self.chapterIndex = chapterIndex
        self.chapterTitle = chapterTitle
        self.isFirstChunkOfChapter = isFirstChunkOfChapter
        self.isFirstChunkOfBlock = isFirstChunkOfBlock
        self.inlineRuns = inlineRuns
    }
}

/// Shared helper turning `[StructuredBlock]` into globally indexed `[TextChunk]` + per-chunk
/// `ChunkDisplayMetadata` while delegating all sentence splitting to the untouched `TextChunker`.
enum StructuredChunkBuilder {
    struct Output: Sendable {
        let chunks: [TextChunk]
        let metadata: [Int: ChunkDisplayMetadata]
        let blockFirstChunkIndex: [Int: Int]
    }

    static func build(
        from blocks: [StructuredBlock],
        chunker: TextChunker = TextChunker()
    ) -> Output {
        var allChunks: [TextChunk] = []
        var metadata: [Int: ChunkDisplayMetadata] = [:]
        var blockFirstChunkIndex: [Int: Int] = [:]

        var nextChunkIndex = 0
        var nextParagraphIndex = 0
        var seenChapters = Set<Int>()

        for (blockIdx, block) in blocks.enumerated() {
            let trimmed = block.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }

            // Only apply fast-start splitting to the very first chunk of the entire document.
            let localChunks = chunker.chunk(trimmed, applyFastStart: nextChunkIndex == 0)
            guard !localChunks.isEmpty else { continue }

            blockFirstChunkIndex[blockIdx] = nextChunkIndex

            let isChapterStart: Bool
            if let chIdx = block.chapterIndex, !seenChapters.contains(chIdx) {
                seenChapters.insert(chIdx)
                isChapterStart = true
            } else {
                isChapterStart = false
            }

            let trimmedNS = trimmed as NSString
            let fullNS = block.text as NSString
            let leadingTrimOffset: Int
            let foundInFull = fullNS.range(of: trimmed)
            leadingTrimOffset = (foundInFull.location != NSNotFound) ? foundInFull.location : 0

            for (localIdx, local) in localChunks.enumerated() {
                let globalChunkIdx = nextChunkIndex
                let globalParagraphIdx = nextParagraphIndex
                nextChunkIndex += 1

                let reindexed = TextChunk(
                    chunkIndex: globalChunkIdx,
                    paragraphIndex: globalParagraphIdx,
                    displayText: local.displayText,
                    spokenText: local.spokenText,
                    sourceRange: local.sourceRange,
                    words: local.words
                )
                allChunks.append(reindexed)

                // Project block-level inline runs into this chunk's local UTF-16 coordinate space.
                let chunkStartInTrimmed = local.sourceRange.location
                let chunkLengthInTrimmed = min(local.displayText.utf16.count, trimmedNS.length - max(0, chunkStartInTrimmed))
                let chunkStartInBlock = leadingTrimOffset + max(0, chunkStartInTrimmed)
                let chunkEndInBlock = chunkStartInBlock + max(0, chunkLengthInTrimmed)

                var localRuns: [InlineStyleRun] = []
                if !block.inlineRuns.isEmpty && chunkEndInBlock > chunkStartInBlock {
                    for run in block.inlineRuns {
                        let overlapStart = max(chunkStartInBlock, run.range.location)
                        let overlapEnd = min(chunkEndInBlock, run.range.endLocation)
                        if overlapEnd > overlapStart {
                            localRuns.append(
                                InlineStyleRun(
                                    range: UTF16Range(
                                        location: overlapStart - chunkStartInBlock,
                                        length: overlapEnd - overlapStart
                                    ),
                                    kind: run.kind
                                )
                            )
                        }
                    }
                }

                metadata[globalChunkIdx] = ChunkDisplayMetadata(
                    blockStyle: block.style,
                    chapterIndex: block.chapterIndex,
                    chapterTitle: block.chapterTitle,
                    isFirstChunkOfChapter: isChapterStart && localIdx == 0,
                    isFirstChunkOfBlock: localIdx == 0,
                    inlineRuns: localRuns
                )
            }

            nextParagraphIndex += 1
        }

        return Output(
            chunks: allChunks,
            metadata: metadata,
            blockFirstChunkIndex: blockFirstChunkIndex
        )
    }
}
