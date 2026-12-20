import AppKit
import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// Top-level two-column warm editorial shell coordinating the collapsible, resizable
/// `276pt` Library sidebar, the detail reader pane with its aligned `52pt` unified top bar,
/// the floating Quick Read utility window, file picker + drag-and-drop PDF import,
/// Paste Text sheet, and password-protected PDF unlock sheet.
struct ContentView: View {
    @Environment(\.modelContext) private var modelContext
    @Environment(\.openSettings) private var openSettings
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    @Bindable var viewModel: ReaderViewModel
    @Binding var showingPasteSheet: Bool
    @Binding var showingPDFImporter: Bool
    @Binding var isSidebarVisible: Bool

    @State private var sidebarWidth: CGFloat = ReaderTheme.Spacing.sidebarWidth
    @State private var dragStartSidebarWidth: CGFloat?
    @State private var isHoveringDivider: Bool = false
    @State private var pdfPasswordInput: String = ""

    private let minSidebarWidth: CGFloat = 240
    private let maxSidebarWidth: CGFloat = 360

    var body: some View {
        HStack(spacing: 0) {
            if isSidebarVisible {
                LibrarySidebarView(
                    viewModel: viewModel,
                    onToggleSidebar: toggleSidebar,
                    onImportPDFTap: { showingPDFImporter = true },
                    onPasteTextTap: { showingPasteSheet = true },
                    onDropPDFURLs: { urls in
                        importDroppedURLs(urls)
                    },
                    onOpenSettings: { openSettings() }
                )
                .frame(width: sidebarWidth)
                .transition(.move(edge: .leading).combined(with: .opacity))

                sidebarResizeDivider
            }

            ReaderContainerView(
                viewModel: viewModel,
                isSidebarVisible: isSidebarVisible,
                onToggleSidebar: toggleSidebar,
                onImportPDFTap: { showingPDFImporter = true },
                onPasteTextTap: { showingPasteSheet = true },
                onDropPDFURLs: { urls in
                    importDroppedURLs(urls)
                },
                onOpenSettings: { openSettings() },
                onShowQuickReadPanel: {
                    openWindow(id: QuickReadWindowID.value)
                }
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .ignoresSafeArea(.container, edges: .top)
        .background(ReaderTheme.background)
        .tint(ReaderTheme.primary)
        .onAppear {
            viewModel.attachModelContext(modelContext)
        }
        .onChange(of: viewModel.quickReadSession) { _, newSession in
            if newSession != nil {
                openWindow(id: QuickReadWindowID.value)
            } else {
                dismissWindow(id: QuickReadWindowID.value)
            }
        }
        .fileImporter(
            isPresented: $showingPDFImporter,
            allowedContentTypes: Self.supportedImportTypes,
            allowsMultipleSelection: true
        ) { result in
            switch result {
            case .success(let urls):
                importDroppedURLs(urls)
            case .failure(let error):
                viewModel.inlineErrorMessage = error.localizedDescription
            }
        }
        .sheet(isPresented: $showingPasteSheet) {
            PasteTextSheet { title, text, language, autoPlay in
                Task {
                    await viewModel.createAndOpenTextDocument(
                        title: title,
                        text: text,
                        languageOverride: language,
                        sourceType: .paste,
                        autoPlay: autoPlay
                    )
                }
            }
        }
        .sheet(
            isPresented: Binding(
                get: { viewModel.pendingPasswordPDFURL != nil },
                set: { isPresented in
                    if !isPresented {
                        viewModel.pendingPasswordPDFURL = nil
                        viewModel.passwordPromptError = nil
                        pdfPasswordInput = ""
                    }
                }
            )
        ) {
            pdfPasswordSheet
        }
        .sheet(isPresented: $viewModel.showingExportMarkdownSheet) {
            ExportMarkdownSheet(
                activeDocument: viewModel.activeDocument,
                initialScope: viewModel.exportMarkdownInitialScope
            )
        }
        .sheet(item: $viewModel.editingBookmark) { bookmark in
            BookmarkNoteEditorSheet(
                quoteText: bookmark.quoteText,
                locationLabel: bookmark.locationDisplayLabel,
                initialNote: bookmark.note,
                onSave: { newNote in
                    viewModel.updateBookmarkNote(bookmark, note: newNote)
                }
            )
        }
    }

    private var sidebarResizeDivider: some View {
        Rectangle()
            .fill(ReaderTheme.outlineVariant)
            .frame(width: 1)
            .overlay {
                Color.clear
                    .frame(width: 7)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        if hovering, !isHoveringDivider {
                            isHoveringDivider = true
                            NSCursor.resizeLeftRight.push()
                        } else if !hovering, isHoveringDivider {
                            isHoveringDivider = false
                            NSCursor.pop()
                        }
                    }
                    .onDisappear {
                        if isHoveringDivider {
                            isHoveringDivider = false
                            NSCursor.pop()
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 1, coordinateSpace: .global)
                            .onChanged { value in
                                let startWidth = dragStartSidebarWidth ?? sidebarWidth
                                if dragStartSidebarWidth == nil {
                                    dragStartSidebarWidth = startWidth
                                }
                                let proposed = startWidth + value.translation.width
                                sidebarWidth = min(maxSidebarWidth, max(minSidebarWidth, proposed))
                            }
                            .onEnded { _ in
                                dragStartSidebarWidth = nil
                            }
                    )
            }
    }

    private func toggleSidebar() {
        withAnimation(.snappy(duration: 0.2)) {
            isSidebarVisible.toggle()
        }
    }

    private var pdfPasswordSheet: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Unlock Password-Protected PDF")
                .font(ReaderTheme.Typography.headlineMedium)
                .foregroundStyle(ReaderTheme.inkPrimary)

            if let url = viewModel.pendingPasswordPDFURL {
                Text("Enter the password to unlock and import \"\(url.lastPathComponent)\".")
                    .font(ReaderTheme.Typography.bodyMedium)
                    .foregroundStyle(ReaderTheme.inkSecondary)
            }

            SecureField("PDF Password", text: $pdfPasswordInput)
                .textFieldStyle(.plain)
                .font(ReaderTheme.Typography.bodyMedium)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .fill(ReaderTheme.surfaceContainerLowest)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
                )

            if let error = viewModel.passwordPromptError {
                Text(error)
                    .font(ReaderTheme.Typography.labelMedium)
                    .foregroundStyle(ReaderTheme.badgePDFText)
            }

            HStack {
                Spacer()
                Button("Cancel") {
                    viewModel.pendingPasswordPDFURL = nil
                    viewModel.passwordPromptError = nil
                    pdfPasswordInput = ""
                }
                .keyboardShortcut(.cancelAction)

                Button("Unlock & Import") {
                    guard let url = viewModel.pendingPasswordPDFURL else { return }
                    let entered = pdfPasswordInput
                    pdfPasswordInput = ""
                    Task {
                        await viewModel.importPDF(from: url, password: entered)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(ReaderTheme.primary)
                .disabled(pdfPasswordInput.isEmpty)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 400)
        .background(ReaderTheme.surfaceContainerLow)
    }

    private static let supportedImportTypes: [UTType] = {
        var types: [UTType] = [.pdf, .plainText]
        if let epub = UTType(filenameExtension: "epub") {
            types.append(epub)
        }
        if let md = UTType(filenameExtension: "md") {
            types.append(md)
        }
        if let markdown = UTType(filenameExtension: "markdown") {
            types.append(markdown)
        }
        return types
    }()

    private static let supportedFileExtensions: Set<String> = [
        "pdf", "epub", "md", "markdown", "mdown", "txt", "text"
    ]

    private func importDroppedURLs(_ urls: [URL]) {
        let supportedURLs = urls.filter { Self.supportedFileExtensions.contains($0.pathExtension.lowercased()) }
        guard !supportedURLs.isEmpty else {
            viewModel.inlineErrorMessage = "Supported formats for import are PDF, EPUB, Markdown (.md), and plain text (.txt)."
            return
        }
        Task {
            for url in supportedURLs {
                await viewModel.importFile(from: url)
            }
        }
    }
}

/// Shared scene identifier for the floating Quick Read utility window.
enum QuickReadWindowID {
    static let value = "quick-read-utility-panel"
}
