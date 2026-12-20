import SwiftUI

/// Warm Apple Books Editorial single-column reader (`660pt` max width) for EPUB, Markdown,
/// TXT, pasted, and saved Quick Read documents. Supports `ReaderPageTheme` (`Light | Warm | Dark`),
/// structured EPUB chapters & Markdown headings/blockquotes/lists/code blocks, inline emphasis,
/// slate-blue active-sentence wash with `3pt` leading bar, apricot-amber active-word pill,
/// sage bookmark wash + left-margin ribbon, butter-gold search highlights, left-gutter upcoming-chunk
/// pulse dot, click-any-word seeking, and centered auto-scroll.
struct CleanTextReaderView: View {
    let title: String
    let chunks: [TextChunk]
    let chunkMetadata: [Int: ChunkDisplayMetadata]
    let isEPUB: Bool
    let activeChunkIndex: Int
    let activeWordIndex: Int
    let inFlightChunkIndex: Int?
    let showProcessingCue: Bool
    let bookmarkedChunkIndices: Set<Int>
    let searchMatches: [SearchMatch]
    let activeSearchMatchID: String?
    let fontSize: CGFloat
    let useSerif: Bool
    let lineSpacing: CGFloat
    let pageTheme: ReaderPageTheme
    @Binding var autoScrollPaused: Bool
    let scrollToActiveTrigger: Int
    let scrollToChunkTrigger: Int
    let scrollToChunkTarget: Int?
    let onWordClick: (Int, Int) -> Void
    let onToggleBookmarkChunk: (TextChunk) -> Void
    let onAddNoteToChunk: (TextChunk) -> Void
    let onCopyChunk: (TextChunk) -> Void

    @State private var inspectedChunkIndex: Int?

    private struct ParagraphGroup: Identifiable {
        let id: Int
        let chunks: [TextChunk]
    }

    private var paragraphs: [ParagraphGroup] {
        var groups: [ParagraphGroup] = []
        for chunk in chunks {
            if let last = groups.last, last.id == chunk.paragraphIndex {
                groups[groups.count - 1] = ParagraphGroup(id: last.id, chunks: last.chunks + [chunk])
            } else {
                groups.append(ParagraphGroup(id: chunk.paragraphIndex, chunks: [chunk]))
            }
        }
        return groups
    }

    private var searchMatchesByChunk: [Int: [SearchMatch]] {
        Dictionary(grouping: searchMatches, by: \.chunkIndex)
    }

    private var startsWithH1Heading: Bool {
        guard let firstChunk = chunks.first else { return false }
        return chunkMetadata[firstChunk.chunkIndex]?.blockStyle == .heading1
    }

    var body: some View {
        let matchesMap = searchMatchesByChunk
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: ReaderTheme.Spacing.gutterXL) {
                    if !isEPUB && !startsWithH1Heading {
                        Text(title)
                            .font(ReaderTheme.Typography.displayLarge)
                            .foregroundStyle(pageTheme.inkPrimary)
                            .padding(.bottom, 4)
                    }

                    ForEach(paragraphs) { paragraph in
                        let firstChunk = paragraph.chunks.first
                        let firstMeta = firstChunk.flatMap { chunkMetadata[$0.chunkIndex] }
                        let blockStyle = firstMeta?.blockStyle ?? .paragraph

                        VStack(alignment: .leading, spacing: blockStyle == .listItem ? 4 : 6) {
                            if isEPUB,
                               let meta = firstMeta,
                               meta.isFirstChunkOfChapter,
                               let chIdx = meta.chapterIndex {
                                epubChapterHeader(
                                    chapterIndex: chIdx,
                                    chapterTitle: meta.chapterTitle,
                                    blockStyle: meta.blockStyle
                                )
                            }

                            ForEach(paragraph.chunks) { chunk in
                                let meta = chunkMetadata[chunk.chunkIndex]
                                let isBookmarked = bookmarkedChunkIndices.contains(chunk.chunkIndex)
                                let isInspected = inspectedChunkIndex == chunk.chunkIndex
                                VStack(alignment: .leading, spacing: 6) {
                                    if isInspected {
                                        SelectionActionPillView(
                                            isAlreadyBookmarked: isBookmarked,
                                            onBookmark: {
                                                onToggleBookmarkChunk(chunk)
                                                inspectedChunkIndex = nil
                                            },
                                            onAddNote: {
                                                onAddNoteToChunk(chunk)
                                                inspectedChunkIndex = nil
                                            },
                                            onStartHere: {
                                                onWordClick(chunk.chunkIndex, 0)
                                                inspectedChunkIndex = nil
                                            },
                                            onCopy: {
                                                onCopyChunk(chunk)
                                                inspectedChunkIndex = nil
                                            }
                                        )
                                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottomLeading)))
                                    }

                                    ChunkSentenceRow(
                                        chunk: chunk,
                                        metadata: meta,
                                        isActive: chunk.chunkIndex == activeChunkIndex,
                                        activeWordIndex: chunk.chunkIndex == activeChunkIndex ? activeWordIndex : nil,
                                        isProcessing: showProcessingCue
                                            && chunk.chunkIndex == inFlightChunkIndex
                                            && chunk.chunkIndex != activeChunkIndex,
                                        isBookmarked: isBookmarked,
                                        isInspected: isInspected,
                                        searchMatches: matchesMap[chunk.chunkIndex] ?? [],
                                        activeSearchMatchID: activeSearchMatchID,
                                        fontSize: fontSize,
                                        useSerif: useSerif,
                                        lineSpacing: lineSpacing,
                                        pageTheme: pageTheme,
                                        onInspectToggle: {
                                            withAnimation(.easeOut(duration: 0.14)) {
                                                inspectedChunkIndex = isInspected ? nil : chunk.chunkIndex
                                            }
                                        }
                                    )
                                    .contextMenu {
                                        Button {
                                            onToggleBookmarkChunk(chunk)
                                        } label: {
                                            Label(
                                                isBookmarked ? "Remove Bookmark" : "Bookmark Sentence",
                                                systemImage: isBookmarked ? "bookmark.slash" : "bookmark"
                                            )
                                        }

                                        Button {
                                            onAddNoteToChunk(chunk)
                                        } label: {
                                            Label("Add Note…", systemImage: "square.and.pencil")
                                        }

                                        Divider()

                                        Button {
                                            onWordClick(chunk.chunkIndex, 0)
                                        } label: {
                                            Label("Start Reading Here", systemImage: "play.fill")
                                        }

                                        Button {
                                            onCopyChunk(chunk)
                                        } label: {
                                            Label("Copy Sentence", systemImage: "doc.on.doc")
                                        }
                                    }
                                }
                                .id(chunk.chunkIndex)
                            }
                        }
                    }
                }
                .frame(maxWidth: 660, alignment: .leading)
                .padding(.horizontal, 44)
                .padding(.top, 44)
                .padding(.bottom, 140)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .background(pageTheme.paperBackground)
            .onScrollPhaseChange { _, newPhase in
                if newPhase == .interacting && !autoScrollPaused {
                    autoScrollPaused = true
                }
            }
            .onChange(of: activeChunkIndex) { _, newChunkIndex in
                guard !autoScrollPaused else { return }
                withAnimation(.easeInOut(duration: 0.25)) {
                    proxy.scrollTo(newChunkIndex, anchor: .center)
                }
            }
            .onChange(of: scrollToActiveTrigger) { _, _ in
                withAnimation(.easeInOut(duration: 0.28)) {
                    proxy.scrollTo(activeChunkIndex, anchor: .center)
                }
            }
            .onChange(of: scrollToChunkTrigger) { _, _ in
                guard let target = scrollToChunkTarget else { return }
                withAnimation(.easeInOut(duration: 0.26)) {
                    proxy.scrollTo(target, anchor: .center)
                }
            }
            .environment(
                \.openURL,
                OpenURLAction { url in
                    if handleWordClickURL(url) {
                        inspectedChunkIndex = nil
                        return .handled
                    }
                    return .systemAction
                }
            )
        }
    }

    @ViewBuilder
    private func epubChapterHeader(
        chapterIndex: Int,
        chapterTitle: String?,
        blockStyle: ReadingBlockStyle
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if chapterIndex > 0 {
                Rectangle()
                    .fill(pageTheme.divider)
                    .frame(height: 1)
                    .padding(.vertical, 16)
            }

            Text("CHAPTER \(chapterIndex + 1)")
                .font(ReaderTheme.Typography.labelSmall)
                .tracking(1.4)
                .foregroundStyle(pageTheme.inkCalmed)

            if let chapterTitle,
               !chapterTitle.isEmpty,
               blockStyle != .heading1,
               blockStyle != .heading2 {
                Text(chapterTitle)
                    .font(ReaderTheme.Typography.displayLarge)
                    .foregroundStyle(pageTheme.inkPrimary)
                    .padding(.bottom, 6)
            }
        }
    }

    private func handleWordClickURL(_ url: URL) -> Bool {
        guard url.scheme == "readerword",
              let host = url.host,
              let chunkIndex = Int(host) else {
            return false
        }
        let pathWord = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let wordIndex = Int(pathWord) else { return false }
        onWordClick(chunkIndex, wordIndex)
        return true
    }
}

/// Renders one sentence-level `TextChunk` with structured block styling, inline runs,
/// interactive per-word click-to-seek links, `3pt` slate-blue active sentence bar + soft wash,
/// apricot-amber active word pill, sage saved-bookmark wash + left-margin ribbon,
/// butter-gold search highlights, and subtle left-gutter buffering pulse dot.
private struct ChunkSentenceRow: View {
    let chunk: TextChunk
    let metadata: ChunkDisplayMetadata?
    let isActive: Bool
    let activeWordIndex: Int?
    let isProcessing: Bool
    let isBookmarked: Bool
    let isInspected: Bool
    let searchMatches: [SearchMatch]
    let activeSearchMatchID: String?
    let fontSize: CGFloat
    let useSerif: Bool
    let lineSpacing: CGFloat
    let pageTheme: ReaderPageTheme
    let onInspectToggle: () -> Void

    @State private var isHovering: Bool = false

    private var blockStyle: ReadingBlockStyle {
        metadata?.blockStyle ?? .paragraph
    }

    private var isHeading: Bool {
        switch blockStyle {
        case .heading1, .heading2, .heading3: true
        default: false
        }
    }

    private var hasPaddedCard: Bool {
        isActive || isBookmarked || isInspected
    }

    private var rowBackgroundFill: Color {
        if isActive {
            return pageTheme.sentenceWash
        }
        if isInspected {
            return pageTheme.selectionWash
        }
        if isBookmarked {
            return pageTheme.bookmarkWash
        }
        if blockStyle == .codeBlock {
            return pageTheme.codeBackground
        }
        return Color.clear
    }

    private var resolvedFont: Font {
        let design: Font.Design = useSerif ? .serif : .default
        switch blockStyle {
        case .heading1:
            return .system(size: max(26, fontSize + 11), weight: .semibold, design: design)
        case .heading2:
            return .system(size: max(21, fontSize + 5), weight: .semibold, design: design)
        case .heading3:
            return .system(size: max(18, fontSize + 2), weight: .semibold, design: design)
        case .codeBlock:
            return .system(size: max(12.5, fontSize - 5), weight: .regular, design: .monospaced)
        case .blockquote:
            return .system(size: fontSize, weight: .regular, design: design).italic()
        case .paragraph, .listItem:
            return ReaderTheme.Typography.readingBody(size: fontSize, useSerif: useSerif)
        }
    }

    private var defaultForeground: Color {
        if isActive || isBookmarked || isInspected || isHeading {
            return pageTheme.inkPrimary
        }
        return pageTheme.inkCalmed
    }

    var body: some View {
        rowContent
            .padding(.horizontal, hasPaddedCard ? 16 : (blockStyle == .codeBlock ? 12 : 0))
            .padding(.vertical, hasPaddedCard ? 10 : (blockStyle == .codeBlock ? 10 : 2))
            .background {
                if hasPaddedCard || blockStyle == .codeBlock {
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .fill(rowBackgroundFill)
                }
            }
            .overlay {
                if blockStyle == .codeBlock && !hasPaddedCard {
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .strokeBorder(pageTheme.divider, lineWidth: 1)
                }
            }
            .overlay(alignment: .leading) {
                if isActive {
                    Rectangle()
                        .fill(pageTheme.sentenceBar)
                        .frame(width: 3)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous))
            .padding(.horizontal, hasPaddedCard ? -16 : 0)
            .padding(.top, topBlockSpacing)
            .overlay(alignment: .topLeading) {
                if isBookmarked {
                    Button(action: onInspectToggle) {
                        Image(systemName: "bookmark.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(pageTheme.bookmarkAccent)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .offset(x: -24, y: (hasPaddedCard ? 10 : 3) + topBlockSpacing)
                    .help("Bookmarked sentence — click for actions")
                } else if isProcessing {
                    Circle()
                        .fill(pageTheme.bufferDot)
                        .frame(width: 8, height: 8)
                        .offset(x: -20, y: 12 + topBlockSpacing)
                        .accessibilityLabel("Background neural buffering")
                } else if isHovering || isInspected {
                    Button(action: onInspectToggle) {
                        Image(systemName: "bookmark")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(isInspected ? pageTheme.sentenceBar : pageTheme.inkTertiary)
                            .frame(width: 18, height: 18)
                    }
                    .buttonStyle(.plain)
                    .offset(x: -24, y: (hasPaddedCard ? 10 : 3) + topBlockSpacing)
                    .help("Bookmark, add note, or copy sentence")
                }
            }
            .onHover { hovering in
                isHovering = hovering
            }
            .animation(.easeOut(duration: 0.14), value: isActive)
            .animation(.easeOut(duration: 0.14), value: isProcessing)
            .animation(.easeOut(duration: 0.14), value: isBookmarked)
    }

    private var topBlockSpacing: CGFloat {
        guard metadata?.isFirstChunkOfBlock ?? true else { return 0 }
        switch blockStyle {
        case .heading1: return 10
        case .heading2: return 6
        case .heading3: return 4
        default: return 0
        }
    }

    @ViewBuilder
    private var rowContent: some View {
        let textView = Text(attributedSentence)
            .font(resolvedFont)
            .lineSpacing(blockStyle == .codeBlock ? 4 : (isHeading ? 4 : lineSpacing))
            .tint(defaultForeground)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)

        switch blockStyle {
        case .blockquote:
            HStack(alignment: .top, spacing: 14) {
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(pageTheme.quoteBar)
                    .frame(width: 3)
                textView
            }
        case .listItem:
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(metadata?.isFirstChunkOfBlock ?? true ? "•" : " ")
                    .font(resolvedFont)
                    .foregroundStyle(pageTheme.inkSecondary)
                    .frame(width: 10, alignment: .center)
                textView
            }
            .padding(.leading, 6)
        default:
            textView
        }
    }

    private var attributedSentence: AttributedString {
        let baseText = chunk.displayText
        var attributed = AttributedString(baseText)
        attributed.foregroundColor = defaultForeground

        let utf16View = baseText.utf16
        let totalUTF16 = utf16View.count

        // 1. Word click-to-seek links.
        for word in chunk.words {
            if let attrRange = attributedRange(for: word.rangeInChunk, in: baseText, utf16View: utf16View, totalUTF16: totalUTF16, attributed: attributed) {
                if let wordURL = URL(string: "readerword://\(chunk.chunkIndex)/\(word.wordIndex)") {
                    attributed[attrRange].link = wordURL
                }
                attributed[attrRange].underlineStyle = nil
            }
        }

        // 2. Inline editorial runs (bold, italic, inline code) from Markdown / EPUB parsing.
        if let runs = metadata?.inlineRuns, !runs.isEmpty {
            for run in runs {
                if let attrRange = attributedRange(for: run.range, in: baseText, utf16View: utf16View, totalUTF16: totalUTF16, attributed: attributed) {
                    switch run.kind {
                    case .bold:
                        attributed[attrRange].inlinePresentationIntent = .stronglyEmphasized
                    case .italic:
                        attributed[attrRange].inlinePresentationIntent = .emphasized
                    case .code:
                        attributed[attrRange].font = .system(
                            size: max(12, fontSize - 3.5),
                            weight: .regular,
                            design: .monospaced
                        )
                        attributed[attrRange].backgroundColor = pageTheme.codeBackground
                    }
                }
            }
        }

        // 3. Butter-gold search match highlights (below active spoken word pill).
        for match in searchMatches {
            if let attrRange = attributedRange(for: match.rangeInChunk, in: baseText, utf16View: utf16View, totalUTF16: totalUTF16, attributed: attributed) {
                let isFocusedMatch = match.id == activeSearchMatchID
                attributed[attrRange].backgroundColor = isFocusedMatch
                    ? pageTheme.searchMatchActiveFill
                    : pageTheme.searchMatchWash
                attributed[attrRange].foregroundColor = pageTheme.inkPrimary
                if isFocusedMatch {
                    attributed[attrRange].inlinePresentationIntent = .stronglyEmphasized
                }
            }
        }

        // 4. Apricot-amber active spoken word pill (always topmost).
        if let activeWordIndex,
           let activeWord = chunk.words.first(where: { $0.wordIndex == activeWordIndex }),
           let attrRange = attributedRange(for: activeWord.rangeInChunk, in: baseText, utf16View: utf16View, totalUTF16: totalUTF16, attributed: attributed) {
            attributed[attrRange].backgroundColor = pageTheme.wordPill
            attributed[attrRange].foregroundColor = pageTheme.inkPrimary
            attributed[attrRange].inlinePresentationIntent = .stronglyEmphasized
        }

        return attributed
    }

    private func attributedRange(
        for utf16Range: UTF16Range,
        in baseText: String,
        utf16View: String.UTF16View,
        totalUTF16: Int,
        attributed: AttributedString
    ) -> Range<AttributedString.Index>? {
        let start = utf16Range.location
        let end = utf16Range.endLocation
        guard start >= 0, end <= totalUTF16, start < end else { return nil }

        let utf16Start = utf16View.index(utf16View.startIndex, offsetBy: start)
        let utf16End = utf16View.index(utf16View.startIndex, offsetBy: end)
        guard let stringStart = utf16Start.samePosition(in: baseText),
              let stringEnd = utf16End.samePosition(in: baseText),
              let attrStart = AttributedString.Index(stringStart, within: attributed),
              let attrEnd = AttributedString.Index(stringEnd, within: attributed),
              attrStart < attrEnd else {
            return nil
        }
        return attrStart..<attrEnd
    }
}
