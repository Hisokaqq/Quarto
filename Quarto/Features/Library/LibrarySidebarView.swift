import SwiftData
import SwiftUI
import UniformTypeIdentifiers

private enum LibraryTypeFilter: String, CaseIterable, Identifiable {
    case all = "All"
    case pdf = "PDF"
    case epub = "EPUB"
    case text = "Text"

    var id: String { rawValue }
}

private enum LibraryLanguageFilter: String, CaseIterable, Identifiable {
    case all = "EN/DE"
    case english = "EN"
    case german = "DE"

    var id: String { rawValue }

    var menuTitle: String {
        switch self {
        case .all: "All Languages"
        case .english: "English (EN)"
        case .german: "Deutsch (DE)"
        }
    }
}

private enum BookmarkScope: String, CaseIterable, Identifiable {
    case thisBook = "This Book"
    case allBooks = "All Books"

    var id: String { rawValue }
}

/// Collapsible Apple Books-style warm editorial sidebar with its aligned `52pt` header bar,
/// 3-tab switcher (`Library | Chapters | Bookmarks`), live search, single-row filter chips
/// (`All`, `PDF`, `EPUB`, `Text` + compact `EN/DE ▾` menu), semantic badges (`PDF`, `EPUB`, `MD`,
/// `TXT`, `OCR`, `EN/DE`), tabular progress bars, hover-revealed Info & Delete affordances,
/// and drag-and-drop import.
struct LibrarySidebarView: View {
    @Query(sort: \LibraryDocument.lastOpenedAt, order: .reverse)
    private var documents: [LibraryDocument]

    @Query(sort: \Bookmark.createdAt, order: .reverse)
    private var allBookmarks: [Bookmark]

    @Bindable var viewModel: ReaderViewModel
    let onToggleSidebar: () -> Void
    let onImportPDFTap: () -> Void
    let onPasteTextTap: () -> Void
    let onDropPDFURLs: ([URL]) -> Void
    let onOpenSettings: () -> Void

    @State private var searchQuery: String = ""
    @State private var activeTypeFilter: LibraryTypeFilter = .all
    @State private var activeLanguageFilter: LibraryLanguageFilter = .all
    @State private var chapterFilterQuery: String = ""
    @State private var collapsedOutlineIDs: Set<String> = []
    @State private var bookmarkScope: BookmarkScope = .thisBook
    @State private var isDropTargeted: Bool = false

    private var duplicateTitles: Set<String> {
        var counts: [String: Int] = [:]
        for doc in documents {
            counts[doc.title, default: 0] += 1
        }
        return Set(counts.compactMap { $0.value > 1 ? $0.key : nil })
    }

    private var filteredDocuments: [LibraryDocument] {
        let query = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return documents.filter { doc in
            switch activeTypeFilter {
            case .all:
                break
            case .pdf:
                guard doc.sourceType == .pdf else { return false }
            case .epub:
                guard doc.sourceType == .epub else { return false }
            case .text:
                guard doc.sourceType.isTextFamily else { return false }
            }

            switch activeLanguageFilter {
            case .all:
                break
            case .english:
                guard doc.language == .english else { return false }
            case .german:
                guard doc.language == .german else { return false }
            }

            if !query.isEmpty {
                return doc.title.lowercased().contains(query)
                    || doc.sourceType.badgeLabel.lowercased().contains(query)
                    || doc.language.badgeText.lowercased().contains(query)
                    || (doc.hasVisionOCR && "ocr".contains(query))
            }
            return true
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            sidebarTopBar

            Rectangle()
                .fill(ReaderTheme.outlineVariant)
                .frame(height: 1)

            sidebarTabSwitcher

            switch viewModel.activeSidebarTab {
            case .library:
                libraryTabContent
            case .chapters:
                chaptersTabContent
            case .bookmarks:
                bookmarksTabContent
            }
        }
        .background(ReaderTheme.surfaceContainer)
        .onDeleteCommand {
            guard viewModel.activeSidebarTab == .library,
                  let selectedID = viewModel.selectedDocumentID,
                  let selected = documents.first(where: { $0.id == selectedID }) else {
                return
            }
            Task {
                await viewModel.deleteDocuments([selected])
            }
        }
        .onDrop(of: Self.acceptedDropTypes, isTargeted: $isDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: ReaderTheme.Radius.md, style: .continuous)
                    .strokeBorder(ReaderTheme.primary, style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                    .background(
                        RoundedRectangle(cornerRadius: ReaderTheme.Radius.md, style: .continuous)
                            .fill(ReaderTheme.primary.opacity(0.08))
                    )
                    .padding(6)
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - 3-Tab Segmented Switcher (Library | Chapters | Bookmarks)

    private var sidebarTabSwitcher: some View {
        HStack(spacing: 2) {
            ForEach(SidebarTab.allCases) { tab in
                let isSelected = viewModel.activeSidebarTab == tab
                Button {
                    withAnimation(.easeOut(duration: 0.12)) {
                        viewModel.activeSidebarTab = tab
                    }
                } label: {
                    Text(tab.rawValue)
                        .font(ReaderTheme.Typography.labelMedium)
                        .foregroundStyle(isSelected ? ReaderTheme.inkPrimary : ReaderTheme.inkCalmed)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: ReaderTheme.Radius.sm, style: .continuous)
                                .fill(isSelected ? ReaderTheme.surfaceContainerLowest : Color.clear)
                                .shadow(
                                    color: isSelected ? ReaderTheme.inkPrimary.opacity(0.06) : .clear,
                                    radius: 1.5,
                                    y: 0.5
                                )
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                .fill(ReaderTheme.surfaceContainerHigh)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
        )
        .padding(.horizontal, ReaderTheme.Spacing.gutterMD)
        .padding(.top, ReaderTheme.Spacing.gutterSM)
        .padding(.bottom, viewModel.activeSidebarTab == .library ? 0 : ReaderTheme.Spacing.gutterSM)
    }

    @ViewBuilder
    private var libraryTabContent: some View {
        searchAndFilterHeader

        if documents.isEmpty {
            emptyLibraryView
        } else if filteredDocuments.isEmpty {
            noMatchesView
        } else {
            ScrollView(.vertical) {
                LazyVStack(alignment: .leading, spacing: ReaderTheme.Spacing.gutterSM) {
                    Text("LIBRARY")
                        .font(ReaderTheme.Typography.labelSmall)
                        .tracking(0.8)
                        .foregroundStyle(ReaderTheme.inkSecondary)
                        .padding(.horizontal, ReaderTheme.Spacing.gutterXS)
                        .padding(.top, ReaderTheme.Spacing.gutterXS)

                    ForEach(filteredDocuments) { document in
                        let isSelected = viewModel.selectedDocumentID == document.id
                        let isPlaying = viewModel.activeDocument?.id == document.id && viewModel.snapshot.isPlaying
                        let showSubtitle = document.sourceType == .pdf
                            || (document.sourceType == .epub && document.chapterProgressLabel != nil)
                            || duplicateTitles.contains(document.title)
                        let pageCount = viewModel.pdfPageCount(for: document)
                        let minutesLeft = (viewModel.activeDocument?.id == document.id)
                            ? viewModel.estimatedRemainingMinutes
                            : viewModel.estimatedMinutesLeft(for: document)

                        LibraryDocumentCard(
                            document: document,
                            isSelected: isSelected,
                            isCurrentlyPlaying: isPlaying,
                            showMetadataSubtitle: showSubtitle,
                            pdfPageCount: pageCount,
                            estimatedMinutesLeft: minutesLeft,
                            onSelect: {
                                viewModel.selectedDocumentID = document.id
                                if document.id != viewModel.activeDocument?.id {
                                    Task {
                                        await viewModel.openDocument(document, autoPlay: false)
                                    }
                                }
                            },
                            onReadNow: {
                                Task {
                                    await viewModel.openDocument(document, autoPlay: true)
                                }
                            },
                            onDelete: {
                                Task {
                                    await viewModel.deleteDocuments([document])
                                }
                            }
                        )
                    }
                }
                .padding(.horizontal, ReaderTheme.Spacing.gutterMD)
                .padding(.bottom, ReaderTheme.Spacing.gutterLG)
            }
        }
    }

    // MARK: - Chapters Tab (Collapsible TOC Tree + Filter)

    private var filteredOutlineNodes: [OutlineNode] {
        OutlineNode.filtered(viewModel.documentOutline, matching: chapterFilterQuery)
    }

    private var visibleFlattenedOutline: [OutlineNode] {
        var result: [OutlineNode] = []
        let isFiltering = !chapterFilterQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        func visit(_ nodes: [OutlineNode]) {
            for node in nodes {
                result.append(node)
                if !node.children.isEmpty && (isFiltering || !collapsedOutlineIDs.contains(node.id)) {
                    visit(node.children)
                }
            }
        }

        visit(filteredOutlineNodes)
        return result
    }

    private var chaptersTabContent: some View {
        VStack(spacing: 0) {
            Rectangle()
                .fill(ReaderTheme.outlineVariant)
                .frame(height: 1)

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ReaderTheme.inkSecondary)

                TextField("Filter chapters…", text: $chapterFilterQuery)
                    .textFieldStyle(.plain)
                    .font(ReaderTheme.Typography.bodyMedium)
                    .foregroundStyle(ReaderTheme.inkPrimary)

                if !chapterFilterQuery.isEmpty {
                    Button {
                        chapterFilterQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(ReaderTheme.inkTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear chapter filter")
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                    .fill(ReaderTheme.surfaceContainerLowest)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                    .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
            )
            .padding(.horizontal, ReaderTheme.Spacing.gutterMD)
            .padding(.vertical, ReaderTheme.Spacing.gutterSM)

            if viewModel.documentOutline.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "list.bullet.indent")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(ReaderTheme.inkTertiary)
                    Text(viewModel.activeDocument == nil ? "No Document Open" : "No Table of Contents")
                        .font(ReaderTheme.Typography.titleSmall)
                        .foregroundStyle(ReaderTheme.inkPrimary)
                    Text(
                        viewModel.activeDocument == nil
                            ? "Open a PDF, EPUB, or Markdown document to browse its table of contents."
                            : "This document does not include an embedded outline or chapter headings."
                    )
                    .font(ReaderTheme.Typography.labelMedium)
                    .foregroundStyle(ReaderTheme.inkSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if visibleFlattenedOutline.isEmpty {
                VStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 22, weight: .light))
                        .foregroundStyle(ReaderTheme.inkTertiary)
                    Text("No Matching Chapters")
                        .font(ReaderTheme.Typography.titleSmall)
                        .foregroundStyle(ReaderTheme.inkPrimary)
                    Button("Clear Filter") {
                        chapterFilterQuery = ""
                    }
                    .buttonStyle(.plain)
                    .font(ReaderTheme.Typography.labelMedium)
                    .foregroundStyle(ReaderTheme.primaryHighlight)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        Text("TABLE OF CONTENTS")
                            .font(ReaderTheme.Typography.labelSmall)
                            .tracking(0.8)
                            .foregroundStyle(ReaderTheme.inkSecondary)
                            .padding(.horizontal, ReaderTheme.Spacing.gutterSM)
                            .padding(.bottom, ReaderTheme.Spacing.gutterXS)

                        ForEach(visibleFlattenedOutline) { node in
                            let isActive = viewModel.activeOutlineNodeID == node.id
                            let isExpanded = !collapsedOutlineIDs.contains(node.id)
                            OutlineTreeRow(
                                node: node,
                                isActive: isActive,
                                isExpanded: isExpanded,
                                onToggleExpand: {
                                    withAnimation(.easeOut(duration: 0.14)) {
                                        if collapsedOutlineIDs.contains(node.id) {
                                            collapsedOutlineIDs.remove(node.id)
                                        } else {
                                            collapsedOutlineIDs.insert(node.id)
                                        }
                                    }
                                },
                                onSelect: {
                                    viewModel.jumpToOutlineNode(node)
                                }
                            )
                        }
                    }
                    .padding(.horizontal, ReaderTheme.Spacing.gutterSM)
                    .padding(.vertical, ReaderTheme.Spacing.gutterXS)
                    .padding(.bottom, ReaderTheme.Spacing.gutterLG)
                }
            }
        }
    }

    // MARK: - Bookmarks Tab (This Book | All Books + Quote Cards + Export Markdown)

    private var displayedBookmarks: [Bookmark] {
        switch bookmarkScope {
        case .thisBook:
            guard let activeDocID = viewModel.activeDocument?.id else { return [] }
            return allBookmarks.filter { $0.documentID == activeDocID }
        case .allBooks:
            return allBookmarks
        }
    }

    private var documentTitlesByID: [UUID: String] {
        Dictionary(uniqueKeysWithValues: documents.map { ($0.id, $0.title) })
    }

    private var bookmarksTabContent: some View {
        let items = displayedBookmarks
        let titlesMap = documentTitlesByID
        return VStack(spacing: 0) {
            HStack(spacing: 2) {
                ForEach(BookmarkScope.allCases) { scope in
                    let isSelected = bookmarkScope == scope
                    Button {
                        withAnimation(.easeOut(duration: 0.12)) {
                            bookmarkScope = scope
                        }
                    } label: {
                        Text(scope.rawValue)
                            .font(ReaderTheme.Typography.labelMedium)
                            .foregroundStyle(isSelected ? ReaderTheme.inkPrimary : ReaderTheme.inkCalmed)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(isSelected ? ReaderTheme.surfaceContainerLowest : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(2)
            .background(Capsule().fill(ReaderTheme.surfaceContainerHigh))
            .overlay(Capsule().strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1))
            .padding(.horizontal, ReaderTheme.Spacing.gutterMD)
            .padding(.bottom, ReaderTheme.Spacing.gutterSM)

            Rectangle()
                .fill(ReaderTheme.outlineVariant)
                .frame(height: 1)

            if items.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "bookmark")
                        .font(.system(size: 26, weight: .light))
                        .foregroundStyle(ReaderTheme.bookmarkAccent)
                    Text("No Bookmarks Yet")
                        .font(ReaderTheme.Typography.titleSmall)
                        .foregroundStyle(ReaderTheme.inkPrimary)
                    Text(
                        bookmarkScope == .thisBook && viewModel.activeDocument == nil
                            ? "Open a document or switch to All Books to view saved bookmarks."
                            : "Press ⌘D, select text, or tap the bookmark icon in the toolbar to save passages and notes."
                    )
                    .font(ReaderTheme.Typography.labelMedium)
                    .foregroundStyle(ReaderTheme.inkSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: ReaderTheme.Spacing.gutterSM) {
                        HStack {
                            Text("\(items.count) \(items.count == 1 ? "BOOKMARK" : "BOOKMARKS")")
                                .font(ReaderTheme.Typography.labelSmall)
                                .tracking(0.8)
                                .foregroundStyle(ReaderTheme.inkSecondary)
                            Spacer()
                            Text("Newest")
                                .font(ReaderTheme.Typography.labelMedium)
                                .foregroundStyle(ReaderTheme.inkCalmed)
                        }
                        .padding(.horizontal, ReaderTheme.Spacing.gutterXS)

                        ForEach(items) { bookmark in
                            let secondaryMeta: String? = {
                                if bookmarkScope == .allBooks {
                                    return titlesMap[bookmark.documentID] ?? bookmark.chapterTitle
                                }
                                return bookmark.chapterTitle
                            }()

                            BookmarkSidebarCard(
                                bookmark: bookmark,
                                secondaryLabel: secondaryMeta,
                                onJump: {
                                    viewModel.jumpToBookmark(bookmark, in: documents)
                                },
                                onEditNote: {
                                    viewModel.editingBookmark = bookmark
                                },
                                onDelete: {
                                    viewModel.deleteBookmark(bookmark)
                                }
                            )
                        }
                    }
                    .padding(.horizontal, ReaderTheme.Spacing.gutterMD)
                    .padding(.vertical, ReaderTheme.Spacing.gutterMD)
                }
            }

            Rectangle()
                .fill(ReaderTheme.outlineVariant)
                .frame(height: 1)

            Button {
                let targetScope: MarkdownExportScope = bookmarkScope == .thisBook ? .thisBook : .allLibrary
                viewModel.openExportMarkdownSheet(scope: targetScope)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 12, weight: .medium))
                    Text("Export Markdown…")
                        .font(ReaderTheme.Typography.labelLarge)
                }
                .foregroundStyle(allBookmarks.isEmpty ? ReaderTheme.inkSecondary : ReaderTheme.inkPrimary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
                .background(Capsule().fill(ReaderTheme.toolbarControlBackground))
                .overlay(Capsule().strokeBorder(allBookmarks.isEmpty ? ReaderTheme.outlineVariant : ReaderTheme.outline, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(allBookmarks.isEmpty)
            .opacity(allBookmarks.isEmpty ? 0.55 : 1.0)
            .padding(ReaderTheme.Spacing.gutterMD)
        }
    }

    // MARK: - Aligned 52pt Sidebar Top Bar

    private var sidebarTopBar: some View {
        HStack(spacing: 0) {
            // Leading clearance for native macOS traffic light window controls + window drag region.
            Color.clear
                .frame(minWidth: 78)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .allowsWindowActivationEvents(true)

            HStack(spacing: 4) {
                SidebarToolbarIconButton(
                    systemImage: "sidebar.left",
                    helpText: "Hide Library Sidebar (⌘\\)",
                    action: onToggleSidebar
                )

                SidebarToolbarIconButton(
                    systemImage: "doc.on.clipboard",
                    helpText: "Paste or Type Text (⌘N)",
                    action: onPasteTextTap
                )

                SidebarToolbarIconButton(
                    systemImage: "doc.badge.plus",
                    helpText: "Import File (⌘O)",
                    action: onImportPDFTap
                )

                SidebarToolbarIconButton(
                    systemImage: "gearshape",
                    helpText: "Voice & Model Settings (⌘,)",
                    action: onOpenSettings
                )
            }
            .padding(.trailing, 12)
        }
        .frame(height: ReaderTheme.Spacing.toolbarHeight)
        .background(ReaderTheme.surfaceContainer)
    }

    private var searchAndFilterHeader: some View {
        VStack(alignment: .leading, spacing: ReaderTheme.Spacing.gutterSM) {
            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(ReaderTheme.inkSecondary)

                TextField("Search library…", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(ReaderTheme.Typography.bodyMedium)
                    .foregroundStyle(ReaderTheme.inkPrimary)

                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(ReaderTheme.inkTertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear search")
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                    .fill(ReaderTheme.surfaceContainerLowest)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                    .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
            )

            HStack(spacing: ReaderTheme.Spacing.gutterXS) {
                ForEach(LibraryTypeFilter.allCases) { filter in
                    let isActive = activeTypeFilter == filter
                    Button {
                        withAnimation(.easeOut(duration: 0.12)) {
                            activeTypeFilter = filter
                        }
                    } label: {
                        Text(filter.rawValue)
                            .font(ReaderTheme.Typography.labelMedium)
                            .foregroundStyle(isActive ? ReaderTheme.inkPrimary : ReaderTheme.inkSecondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(
                                Capsule()
                                    .fill(isActive ? ReaderTheme.surfaceContainerHigh : Color.clear)
                            )
                            .fixedSize()
                    }
                    .buttonStyle(.plain)
                }

                Spacer(minLength: 0)

                Menu {
                    ForEach(LibraryLanguageFilter.allCases) { langFilter in
                        Button {
                            withAnimation(.easeOut(duration: 0.12)) {
                                activeLanguageFilter = langFilter
                            }
                        } label: {
                            HStack {
                                Text(langFilter.menuTitle)
                                if activeLanguageFilter == langFilter {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    let isFiltered = activeLanguageFilter != .all
                    HStack(spacing: 2) {
                        Text(activeLanguageFilter.rawValue)
                            .font(ReaderTheme.Typography.labelMedium)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                    .foregroundStyle(isFiltered ? ReaderTheme.inkPrimary : ReaderTheme.inkSecondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(
                        Capsule()
                            .fill(isFiltered ? ReaderTheme.surfaceContainerHigh : Color.clear)
                    )
                    .fixedSize()
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .help("Filter by language (\(activeLanguageFilter.menuTitle))")
            }
        }
        .padding(.horizontal, ReaderTheme.Spacing.gutterMD)
        .padding(.top, ReaderTheme.Spacing.gutterSM)
        .padding(.bottom, ReaderTheme.Spacing.gutterSM)
    }

    private var emptyLibraryView: some View {
        VStack(spacing: 10) {
            Image(systemName: "books.vertical")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(ReaderTheme.inkTertiary)
            Text("No Saved Items")
                .font(ReaderTheme.Typography.titleSmall)
                .foregroundStyle(ReaderTheme.inkPrimary)
            Text("Drop a PDF, EPUB, MD, or TXT here, or use the top icons to paste text or import a file.")
                .font(ReaderTheme.Typography.labelMedium)
                .foregroundStyle(ReaderTheme.inkSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 18)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var noMatchesView: some View {
        VStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(ReaderTheme.inkTertiary)
            Text("No Matching Items")
                .font(ReaderTheme.Typography.titleSmall)
                .foregroundStyle(ReaderTheme.inkPrimary)
            Button("Reset Filters") {
                searchQuery = ""
                activeTypeFilter = .all
                activeLanguageFilter = .all
            }
            .buttonStyle(.plain)
            .font(ReaderTheme.Typography.labelMedium)
            .foregroundStyle(ReaderTheme.primaryHighlight)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private static let acceptedDropTypes: [UTType] = {
        var types: [UTType] = [.fileURL, .pdf, .plainText]
        if let epub = UTType(filenameExtension: "epub") {
            types.append(epub)
        }
        if let md = UTType(filenameExtension: "md") {
            types.append(md)
        }
        return types
    }()

    private func handleDroppedProviders(_ providers: [NSItemProvider]) -> Bool {
        let acceptedIDs = Self.acceptedDropTypes.map(\.identifier)
        let matching = providers.filter { provider in
            acceptedIDs.contains { provider.hasItemConformingToTypeIdentifier($0) }
        }
        guard !matching.isEmpty else { return false }

        for provider in matching {
            let typeIdentifier = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
                ? UTType.fileURL.identifier
                : (acceptedIDs.first { provider.hasItemConformingToTypeIdentifier($0) } ?? UTType.fileURL.identifier)

            provider.loadItem(forTypeIdentifier: typeIdentifier, options: nil) { item, _ in
                let resolvedURL: URL?
                if let url = item as? URL {
                    resolvedURL = url
                } else if let data = item as? Data,
                          let str = String(data: data, encoding: .utf8),
                          let url = URL(string: str) {
                    resolvedURL = url
                } else {
                    resolvedURL = nil
                }

                guard let resolvedURL else { return }
                Task { @MainActor in
                    onDropPDFURLs([resolvedURL])
                }
            }
        }
        return true
    }
}

/// Crisp `28×28` hover-reactive icon button shared by the sidebar top bar and collapsed-sidebar detail header.
struct SidebarToolbarIconButton: View {
    let systemImage: String
    let helpText: String
    let action: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 14, weight: .regular))
                .foregroundStyle(isHovering ? ReaderTheme.inkPrimary : ReaderTheme.inkSecondary)
                .frame(width: 28, height: 28)
                .background(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.sm, style: .continuous)
                        .fill(isHovering ? ReaderTheme.surfaceContainerHigh : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
        .help(helpText)
    }
}

private struct LibraryDocumentCard: View {
    let document: LibraryDocument
    let isSelected: Bool
    let isCurrentlyPlaying: Bool
    let showMetadataSubtitle: Bool
    let pdfPageCount: Int?
    let estimatedMinutesLeft: Int
    let onSelect: () -> Void
    let onReadNow: () -> Void
    let onDelete: () -> Void

    @State private var isHovering: Bool = false
    @State private var showingInfoPopover: Bool = false

    private var addedDateLabel: String {
        document.createdAt.formatted(.dateTime.month(.abbreviated).day())
    }

    private var metadataSubtitle: String {
        if document.sourceType == .epub, let chapterProgress = document.chapterProgressLabel {
            return "\(chapterProgress) · Added \(addedDateLabel)"
        }
        if let pdfPageCount, pdfPageCount > 0 {
            if document.hasVisionOCR || (document.sourceType == .pdf && document.totalChunks == 0) {
                return "\(pdfPageCount.formatted()) pp · Scanned PDF"
            }
            return "\(pdfPageCount.formatted()) pp · Added \(addedDateLabel)"
        }
        return "Added \(addedDateLabel)"
    }

    private var formattedProgressFooter: String {
        let pct = Int((document.progressFraction * 100).rounded())
        if document.sourceType == .epub, let chapterProgress = document.chapterProgressLabel {
            if estimatedMinutesLeft > 0 {
                return "\(pct)% · \(estimatedMinutesLeft) min left · \(chapterProgress)"
            }
            return "\(pct)% · \(chapterProgress)"
        }
        let current = document.totalChunks > 0 ? min(document.totalChunks, max(1, document.lastChunkIndex + 1)) : 0
        let total = document.totalChunks
        if estimatedMinutesLeft > 0 {
            return "\(pct)% · \(estimatedMinutesLeft) min left · \(current.formatted()) / \(total.formatted())"
        }
        return "\(pct)% · \(current.formatted()) / \(total.formatted())"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: ReaderTheme.Spacing.gutterXS) {
            HStack(alignment: .top, spacing: 6) {
                HStack(spacing: 5) {
                    if isCurrentlyPlaying {
                        Image(systemName: "speaker.wave.2.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(ReaderTheme.primaryHighlight)
                    }
                    Text(document.title)
                        .font(ReaderTheme.Typography.titleSmall)
                        .foregroundStyle(ReaderTheme.inkPrimary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if isHovering || showingInfoPopover {
                    HStack(spacing: 2) {
                        Button {
                            showingInfoPopover.toggle()
                        } label: {
                            Image(systemName: "info.circle")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(ReaderTheme.inkSecondary)
                                .frame(width: 22, height: 22)
                                .background(
                                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.xs, style: .continuous)
                                        .fill(showingInfoPopover ? ReaderTheme.surfaceContainerHigh : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                        .help("Document details")
                        .popover(isPresented: $showingInfoPopover, arrowEdge: .trailing) {
                            documentInfoPopover
                                .presentationBackground(ReaderTheme.surfaceContainerLowest)
                        }

                        Button(role: .destructive, action: onDelete) {
                            Image(systemName: "trash")
                                .font(.system(size: 12, weight: .medium))
                                .foregroundStyle(ReaderTheme.badgePDFText)
                                .frame(width: 22, height: 22)
                                .background(
                                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.xs, style: .continuous)
                                        .fill(ReaderTheme.badgePDFBackground.opacity(0.6))
                                )
                        }
                        .buttonStyle(.plain)
                        .help("Remove from Library")
                    }
                    .transition(.opacity)
                }
            }

            if showMetadataSubtitle {
                Text(metadataSubtitle)
                    .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                    .foregroundStyle(isSelected ? ReaderTheme.inkCalmed : ReaderTheme.inkSecondary)
                    .lineLimit(1)
            }

            HStack(spacing: ReaderTheme.Spacing.gutterXS) {
                let sourceColors = ReaderTheme.sourceBadgeColors(for: document.sourceType)
                EditorialBadge(
                    text: document.sourceType.badgeLabel,
                    foreground: sourceColors.foreground,
                    background: sourceColors.background
                )
                if document.hasVisionOCR {
                    EditorialBadge(
                        text: "OCR",
                        foreground: ReaderTheme.badgeOCRText,
                        background: ReaderTheme.badgeOCRBackground
                    )
                }
                EditorialBadge(
                    text: document.language.badgeText,
                    foreground: ReaderTheme.badgeLangText,
                    background: ReaderTheme.badgeLangBackground
                )
            }
            .padding(.top, 2)

            if document.totalChunks > 0 {
                EditorialProgressBar(fraction: document.progressFraction, height: 4)
                    .padding(.top, 4)

                Text(formattedProgressFooter)
                    .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                    .foregroundStyle(isSelected ? ReaderTheme.inkCalmed : ReaderTheme.inkSecondary)
                    .lineLimit(1)
            }
        }
        .padding(.vertical, ReaderTheme.Spacing.gutterMD)
        .padding(.trailing, ReaderTheme.Spacing.gutterMD)
        .padding(.leading, isSelected ? ReaderTheme.Spacing.gutterMD + 3 : ReaderTheme.Spacing.gutterMD)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            RoundedRectangle(cornerRadius: ReaderTheme.Radius.md, style: .continuous)
                .fill(cardBackgroundColor)
                .shadow(
                    color: (!isSelected && isHovering) ? ReaderTheme.inkPrimary.opacity(0.06) : .clear,
                    radius: 4,
                    y: 1
                )
        }
        .overlay(alignment: .leading) {
            if isSelected {
                Rectangle()
                    .fill(ReaderTheme.primaryHighlight)
                    .frame(width: 3)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: ReaderTheme.Radius.md, style: .continuous))
        .overlay {
            if !isSelected && isHovering {
                RoundedRectangle(cornerRadius: ReaderTheme.Radius.md, style: .continuous)
                    .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
            }
        }
        .contentShape(RoundedRectangle(cornerRadius: ReaderTheme.Radius.md, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
        .contextMenu {
            Button(action: onReadNow) {
                Label("Read Now", systemImage: "play.fill")
            }

            Divider()

            Button(role: .destructive, action: onDelete) {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private var cardBackgroundColor: Color {
        if isSelected {
            return ReaderTheme.sidebarActiveFill
        }
        if isHovering {
            return ReaderTheme.surfaceContainerLowest
        }
        return Color.clear
    }

    private var documentInfoPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(document.title)
                .font(ReaderTheme.Typography.titleSmall)
                .foregroundStyle(ReaderTheme.inkPrimary)
                .lineLimit(3)

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                infoRow("Format", document.sourceType.badgeLabel)
                infoRow("Language", document.language.displayName)
                if let pdfPageCount, pdfPageCount > 0 {
                    infoRow("Pages", "\(pdfPageCount.formatted())")
                }
                if let totalChapters = document.totalChapters, totalChapters > 0 {
                    infoRow("Chapters", "\(totalChapters.formatted())")
                }
                if document.hasVisionOCR {
                    infoRow("Text Layer", "Apple Vision OCR")
                }
                infoRow("Sentences", "\(document.totalChunks.formatted())")
                infoRow("Added", document.createdAt.formatted(date: .abbreviated, time: .shortened))
                infoRow("Last Opened", document.lastOpenedAt.formatted(.relative(presentation: .named)))
            }
        }
        .padding(14)
        .frame(width: 240)
        .background(ReaderTheme.surfaceContainerLowest)
    }

    private func infoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(ReaderTheme.Typography.labelMedium)
                .foregroundStyle(ReaderTheme.inkSecondary)
            Spacer()
            Text(value)
                .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                .foregroundStyle(ReaderTheme.inkPrimary)
        }
    }
}

/// One row inside the collapsible `Chapters` table-of-contents tree.
private struct OutlineTreeRow: View {
    let node: OutlineNode
    let isActive: Bool
    let isExpanded: Bool
    let onToggleExpand: () -> Void
    let onSelect: () -> Void

    @State private var isHovering: Bool = false

    private var indentWidth: CGFloat {
        CGFloat(min(4, max(0, node.level))) * 14
    }

    var body: some View {
        HStack(spacing: 4) {
            if !node.children.isEmpty {
                Button(action: onToggleExpand) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(ReaderTheme.inkSecondary)
                        .frame(width: 16, height: 18)
                }
                .buttonStyle(.plain)
            } else {
                Spacer()
                    .frame(width: 16)
            }

            Text(node.title)
                .font(isActive || node.level == 0 ? ReaderTheme.Typography.titleSmall : ReaderTheme.Typography.bodyMedium)
                .foregroundStyle(isActive || node.level == 0 ? ReaderTheme.inkPrimary : ReaderTheme.inkSecondary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            if let label = node.locationLabel {
                Text(label)
                    .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                    .foregroundStyle(isActive ? ReaderTheme.primaryHighlight : ReaderTheme.inkCalmed)
                    .fixedSize()
            }
        }
        .padding(.leading, 8 + indentWidth)
        .padding(.trailing, 8)
        .padding(.vertical, 6)
        .background {
            RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                .fill(
                    isActive
                        ? ReaderTheme.sidebarActiveFill
                        : (isHovering ? ReaderTheme.surfaceContainerLow : Color.clear)
                )
        }
        .overlay(alignment: .leading) {
            if isActive {
                Rectangle()
                    .fill(ReaderTheme.primaryHighlight)
                    .frame(width: 3)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous))
        .onTapGesture(perform: onSelect)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.1)) {
                isHovering = hovering
            }
        }
    }
}

/// Sage-tinted quote card rendered inside the `Bookmarks` sidebar tab.
private struct BookmarkSidebarCard: View {
    let bookmark: Bookmark
    let secondaryLabel: String?
    let onJump: () -> Void
    let onEditNote: () -> Void
    let onDelete: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    Image(systemName: "bookmark.fill")
                        .font(.system(size: 11, weight: .semibold))
                    Text(bookmark.locationDisplayLabel)
                        .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                }
                .foregroundStyle(ReaderTheme.bookmarkAccent)

                Spacer(minLength: 4)

                if isHovering {
                    HStack(spacing: 2) {
                        Button(action: onEditNote) {
                            Image(systemName: "square.and.pencil")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(ReaderTheme.inkSecondary)
                                .frame(width: 22, height: 22)
                                .background(
                                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.xs, style: .continuous)
                                        .fill(ReaderTheme.surfaceContainerLowest.opacity(0.85))
                                )
                        }
                        .buttonStyle(.plain)
                        .help("Edit Note")

                        Button(role: .destructive, action: onDelete) {
                            Image(systemName: "trash")
                                .font(.system(size: 11, weight: .medium))
                                .foregroundStyle(ReaderTheme.badgePDFText)
                                .frame(width: 22, height: 22)
                                .background(
                                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.xs, style: .continuous)
                                        .fill(ReaderTheme.badgePDFBackground.opacity(0.75))
                                )
                        }
                        .buttonStyle(.plain)
                        .help("Delete Bookmark")
                    }
                    .transition(.opacity)
                } else if let secondaryLabel, !secondaryLabel.isEmpty {
                    Text(secondaryLabel)
                        .font(ReaderTheme.Typography.labelMedium)
                        .foregroundStyle(ReaderTheme.inkCalmed)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
            }

            Text("“\(bookmark.quoteText)”")
                .font(.system(size: 13.5, weight: .regular, design: .serif))
                .foregroundStyle(ReaderTheme.inkPrimary)
                .lineSpacing(2)
                .lineLimit(3)
                .multilineTextAlignment(.leading)

            if bookmark.hasNote {
                Text("Note: \(bookmark.trimmedNote)")
                    .font(ReaderTheme.Typography.labelMedium)
                    .italic()
                    .foregroundStyle(ReaderTheme.inkCalmed)
                    .lineLimit(2)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: ReaderTheme.Radius.xs, style: .continuous)
                            .fill(ReaderTheme.surfaceContainerLowest.opacity(0.82))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ReaderTheme.Radius.xs, style: .continuous)
                            .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
                    )
            }
        }
        .padding(ReaderTheme.Spacing.gutterMD)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: ReaderTheme.Radius.md, style: .continuous)
                .fill(ReaderTheme.bookmarkCardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ReaderTheme.Radius.md, style: .continuous)
                .strokeBorder(
                    isHovering ? ReaderTheme.bookmarkAccent.opacity(0.45) : ReaderTheme.bookmarkCardBorder,
                    lineWidth: 1
                )
        )
        .contentShape(RoundedRectangle(cornerRadius: ReaderTheme.Radius.md, style: .continuous))
        .onTapGesture(perform: onJump)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.12)) {
                isHovering = hovering
            }
        }
        .contextMenu {
            Button(action: onJump) {
                Label("Jump to Passage", systemImage: "arrow.right.circle")
            }
            Button(action: onEditNote) {
                Label(bookmark.hasNote ? "Edit Note…" : "Add Note…", systemImage: "square.and.pencil")
            }
            Divider()
            Button(role: .destructive, action: onDelete) {
                Label("Delete Bookmark", systemImage: "trash")
            }
        }
    }
}
