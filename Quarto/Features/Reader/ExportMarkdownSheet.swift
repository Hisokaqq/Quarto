import AppKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// `580 × 460` sheet for exporting saved bookmarks as clean Markdown (`.md`) for Obsidian,
/// Bear, or Apple Notes, with live monospace preview, Copy, and native `NSSavePanel` save.
struct ExportMarkdownSheet: View {
    @Environment(\.dismiss) private var dismiss

    @Query(sort: \LibraryDocument.lastOpenedAt, order: .reverse)
    private var allDocuments: [LibraryDocument]

    @Query(sort: \Bookmark.createdAt, order: .reverse)
    private var allBookmarks: [Bookmark]

    let activeDocument: LibraryDocument?

    @State private var scope: MarkdownExportScope
    @State private var options = MarkdownExportOptions()
    @State private var copiedConfirmation: Bool = false
    @State private var saveErrorMessage: String?

    init(activeDocument: LibraryDocument?, initialScope: MarkdownExportScope? = nil) {
        self.activeDocument = activeDocument
        let resolvedScope: MarkdownExportScope
        if let initialScope {
            resolvedScope = initialScope
        } else {
            resolvedScope = activeDocument != nil ? .thisBook : .allLibrary
        }
        _scope = State(initialValue: resolvedScope)
    }

    private var activeBookBookmarks: [Bookmark] {
        guard let docID = activeDocument?.id else { return [] }
        return allBookmarks.filter { $0.documentID == docID }
    }

    private var exportBooks: [MarkdownExportBook] {
        switch scope {
        case .thisBook:
            guard let activeDocument else { return [] }
            let items = activeBookBookmarks.map { BookmarkExportItem(bookmark: $0) }
            guard !items.isEmpty else { return [] }
            return [MarkdownExportBook(documentID: activeDocument.id, title: activeDocument.title, items: items)]

        case .allLibrary:
            let titlesByID = Dictionary(uniqueKeysWithValues: allDocuments.map { ($0.id, $0.title) })
            let grouped = Dictionary(grouping: allBookmarks, by: \.documentID)
            var books: [MarkdownExportBook] = []
            // Follow library order first, then any remaining document IDs.
            var emittedIDs = Set<UUID>()
            for doc in allDocuments {
                guard let bookmarks = grouped[doc.id], !bookmarks.isEmpty else { continue }
                books.append(
                    MarkdownExportBook(
                        documentID: doc.id,
                        title: doc.title,
                        items: bookmarks.map { BookmarkExportItem(bookmark: $0) }
                    )
                )
                emittedIDs.insert(doc.id)
            }
            for (docID, bookmarks) in grouped where !emittedIDs.contains(docID) && !bookmarks.isEmpty {
                books.append(
                    MarkdownExportBook(
                        documentID: docID,
                        title: titlesByID[docID] ?? "Saved Document",
                        items: bookmarks.map { BookmarkExportItem(bookmark: $0) }
                    )
                )
            }
            return books
        }
    }

    private var renderedMarkdown: String {
        MarkdownExporter.render(books: exportBooks, options: options)
    }

    private var activeExportCount: Int {
        exportBooks.reduce(0) { $0 + $1.items.count }
    }

    private var headerSubtitle: String {
        switch scope {
        case .thisBook:
            let title = activeDocument?.title ?? "Current Book"
            let count = activeBookBookmarks.count
            return "\(title) · \(count) \(count == 1 ? "bookmark" : "bookmarks")"
        case .allLibrary:
            let count = allBookmarks.count
            return "All Library · \(count) \(count == 1 ? "bookmark" : "bookmarks")"
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            // Header
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .fill(ReaderTheme.badgeQuickBackground)
                        .frame(width: 32, height: 32)
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(ReaderTheme.bookmarkAccent)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text("Export Bookmarks to Markdown")
                        .font(ReaderTheme.Typography.titleSmall)
                        .foregroundStyle(ReaderTheme.inkPrimary)
                    Text(headerSubtitle)
                        .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                        .foregroundStyle(ReaderTheme.inkCalmed)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(ReaderTheme.inkSecondary)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: ReaderTheme.Radius.sm, style: .continuous)
                                .fill(Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Close")
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)
            .background(ReaderTheme.surfaceContainerLow)

            Rectangle()
                .fill(ReaderTheme.outlineVariant)
                .frame(height: 1)

            // Body: Left Options + Right Live .md Preview
            HStack(spacing: 0) {
                // Left Options Column
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("INCLUDE IN FILE")
                            .font(ReaderTheme.Typography.labelSmall)
                            .tracking(0.8)
                            .foregroundStyle(ReaderTheme.inkSecondary)

                        Toggle("Include chapter headings", isOn: $options.includeChapterHeadings)
                        Toggle("Include page numbers", isOn: $options.includePageNumbers)
                        Toggle("Include personal notes", isOn: $options.includePersonalNotes)
                        Toggle("Include date saved", isOn: $options.includeDateSaved)
                    }
                    .toggleStyle(.checkbox)
                    .font(ReaderTheme.Typography.bodyMedium)
                    .foregroundStyle(ReaderTheme.inkPrimary)

                    Rectangle()
                        .fill(ReaderTheme.outlineVariant)
                        .frame(height: 1)

                    VStack(alignment: .leading, spacing: 8) {
                        Text("SCOPE")
                            .font(ReaderTheme.Typography.labelSmall)
                            .tracking(0.8)
                            .foregroundStyle(ReaderTheme.inkSecondary)

                        scopeRadioButton(
                            title: "This book (\(activeBookBookmarks.count))",
                            targetScope: .thisBook,
                            disabled: activeDocument == nil
                        )

                        scopeRadioButton(
                            title: "All library bookmarks (\(allBookmarks.count))",
                            targetScope: .allLibrary,
                            disabled: allBookmarks.isEmpty
                        )
                    }

                    Spacer()

                    if let saveErrorMessage {
                        Text(saveErrorMessage)
                            .font(ReaderTheme.Typography.labelMedium)
                            .foregroundStyle(ReaderTheme.badgePDFText)
                            .lineLimit(2)
                    }
                }
                .padding(18)
                .frame(width: 224, alignment: .topLeading)
                .background(ReaderTheme.surfaceContainerLowest)

                Rectangle()
                    .fill(ReaderTheme.outlineVariant)
                    .frame(width: 1)

                // Right Live Preview Column
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("LIVE PREVIEW · BOOKMARKS.MD")
                            .font(ReaderTheme.Typography.labelSmall)
                            .tracking(0.8)
                            .foregroundStyle(ReaderTheme.inkSecondary)
                        Spacer()
                        EditorialBadge(
                            text: "MD",
                            foreground: ReaderTheme.badgeMDText,
                            background: ReaderTheme.badgeMDBackground
                        )
                    }

                    ScrollView(.vertical) {
                        if renderedMarkdown.isEmpty {
                            Text("No bookmarks in the selected scope.")
                                .font(ReaderTheme.Typography.bodyMedium)
                                .foregroundStyle(ReaderTheme.inkSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                        } else {
                            Text(renderedMarkdown)
                                .font(.system(size: 11.5, weight: .regular, design: .monospaced))
                                .foregroundStyle(ReaderTheme.inkPrimary)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                        }
                    }
                    .background(
                        RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                            .fill(ReaderTheme.surfaceContainerLowest)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                            .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
                    )
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(ReaderTheme.surface)
            }

            Rectangle()
                .fill(ReaderTheme.outlineVariant)
                .frame(height: 1)

            // Footer Actions
            HStack(spacing: 10) {
                Spacer()

                Button {
                    copyMarkdownToPasteboard()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: copiedConfirmation ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 12, weight: .medium))
                        Text(copiedConfirmation ? "Copied!" : "Copy Markdown")
                            .font(ReaderTheme.Typography.labelLarge)
                    }
                    .foregroundStyle(copiedConfirmation ? ReaderTheme.bookmarkAccent : ReaderTheme.inkPrimary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(ReaderTheme.toolbarControlBackground))
                    .overlay(Capsule().strokeBorder(ReaderTheme.outline, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(activeExportCount == 0)
                .opacity(activeExportCount == 0 ? 0.5 : 1.0)

                Button {
                    saveMarkdownFile()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.down.doc")
                            .font(.system(size: 12, weight: .medium))
                        Text("Save .md File…")
                            .font(ReaderTheme.Typography.labelLarge)
                    }
                    .foregroundStyle(ReaderTheme.onPrimary)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(ReaderTheme.primary))
                }
                .buttonStyle(.plain)
                .disabled(activeExportCount == 0)
                .opacity(activeExportCount == 0 ? 0.5 : 1.0)
                .keyboardShortcut(.defaultAction)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .background(ReaderTheme.surfaceContainerLow)
        }
        .frame(width: 580, height: 460)
        .background(ReaderTheme.surfaceContainerLowest)
    }

    private func scopeRadioButton(
        title: String,
        targetScope: MarkdownExportScope,
        disabled: Bool
    ) -> some View {
        let isSelected = scope == targetScope
        return Button {
            scope = targetScope
        } label: {
            HStack(spacing: 8) {
                Image(systemName: isSelected ? "largecircle.fill.circle" : "circle")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(isSelected ? ReaderTheme.primaryHighlight : ReaderTheme.inkSecondary)
                Text(title)
                    .font(ReaderTheme.Typography.bodyMedium.monospacedDigit())
                    .foregroundStyle(disabled ? ReaderTheme.inkTertiary : ReaderTheme.inkPrimary)
                    .lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .disabled(disabled)
    }

    private func copyMarkdownToPasteboard() {
        let markdown = renderedMarkdown
        guard !markdown.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(markdown, forType: .string)
        copiedConfirmation = true
        Task {
            try? await Task.sleep(for: .seconds(1.8))
            copiedConfirmation = false
        }
    }

    private func saveMarkdownFile() {
        let markdown = renderedMarkdown
        guard !markdown.isEmpty else { return }
        saveErrorMessage = nil

        let panel = NSSavePanel()
        panel.title = "Export Bookmarks to Markdown"
        panel.nameFieldStringValue = MarkdownExporter.suggestedFilename(
            scope: scope,
            activeBookTitle: activeDocument?.title
        )
        let markdownType = UTType(filenameExtension: "md") ?? .plainText
        panel.allowedContentTypes = [markdownType, .plainText]
        panel.canCreateDirectories = true

        guard panel.runModal() == .OK, let destinationURL = panel.url else { return }
        do {
            try markdown.write(to: destinationURL, atomically: true, encoding: .utf8)
            dismiss()
        } catch {
            saveErrorMessage = "Could not save file: \(error.localizedDescription)"
        }
    }
}
