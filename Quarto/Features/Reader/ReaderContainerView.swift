import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Main detail pane hosting the unified `52pt` top bar, `PDFOverlayReaderView` (for imported PDFs),
/// `CleanTextReaderView` (for pasted/saved text), editorial drag-and-drop empty state,
/// floating Liquid Glass `PlayerCapsuleView`, inline error/permission banners, and in-app keyboard shortcuts.
struct ReaderContainerView: View {
    @Bindable var viewModel: ReaderViewModel
    let isSidebarVisible: Bool
    let onToggleSidebar: () -> Void
    let onImportPDFTap: () -> Void
    let onPasteTextTap: () -> Void
    let onDropPDFURLs: ([URL]) -> Void
    let onOpenSettings: () -> Void
    let onShowQuickReadPanel: () -> Void

    @State private var isDropTargeted: Bool = false
    @State private var zoomCommandTrigger: Int = 0
    @State private var zoomCommandAction: PDFZoomAction?
    @State private var keyMonitor: Any?
    @State private var showingTypographyPopover: Bool = false
    @State private var showingDocumentInfoPopover: Bool = false
    @State private var activePDFSelection: PDFSelectionPayload?
    @State private var clearPDFSelectionTrigger: Int = 0

    private var showsDetailDocument: Bool {
        guard viewModel.activeDocument != nil else { return false }
        return viewModel.isViewingPDF || !viewModel.chunks.isEmpty
    }

    var body: some View {
        VStack(spacing: 0) {
            unifiedTopBar
                .zIndex(2)

            Rectangle()
                .fill(ReaderTheme.outlineVariant)
                .frame(height: 1)
                .zIndex(2)

            if viewModel.isViewingPDF && showsDetailDocument {
                PDFOCRBannerView(
                    isRunningOCR: viewModel.isRunningOCR,
                    ocrCompletedPages: viewModel.ocrCompletedPages,
                    ocrTotalPages: viewModel.ocrTotalPages,
                    ocrCurrentPageNumber: viewModel.ocrCurrentPageNumber,
                    showsScannedBanner: viewModel.showsScannedPDFBanner,
                    showsSplitTextTip: viewModel.showsSplitTextTip,
                    currentPDFPageNumber: viewModel.currentPDFPageNumber,
                    languageOption: $viewModel.ocrLanguageOption,
                    onScanCurrentPage: { viewModel.scanCurrentPDFPageWithOCR() },
                    onScanAllPages: { viewModel.scanAllPDFPagesWithOCR() },
                    onCancelScan: { viewModel.cancelOCRScan() },
                    onDismissSplitTip: { viewModel.dismissSplitTextTipForCurrentPage() }
                )
                .zIndex(1)
            }

            if viewModel.isSearchBarPresented && showsDetailDocument && !viewModel.chunks.isEmpty {
                DocumentSearchBarView(
                    query: Binding(
                        get: { viewModel.searchQuery },
                        set: { viewModel.updateSearchQuery($0) }
                    ),
                    scope: Binding(
                        get: { viewModel.searchScope },
                        set: { viewModel.updateSearchScope($0) }
                    ),
                    showsScopePicker: viewModel.isViewingPDF,
                    matchCount: viewModel.searchMatches.count,
                    activeMatchIndex: viewModel.activeSearchMatchIndex,
                    focusTrigger: viewModel.searchFocusTrigger,
                    onPreviousMatch: { viewModel.previousSearchMatch() },
                    onNextMatch: { viewModel.nextSearchMatch() },
                    onReadFromMatch: { viewModel.readFromActiveSearchMatch() },
                    onClose: { viewModel.dismissSearchBar() }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(1)
            }

            ZStack {
                readerContent
                    .clipped()

                if let selection = activePDFSelection, viewModel.isViewingPDF, showsDetailDocument {
                    let isSelectionBookmarked = viewModel.activeDocumentBookmarks.contains {
                        $0.chunkIndex == selection.chunkIndex
                    }
                    SelectionActionPillView(
                        isAlreadyBookmarked: isSelectionBookmarked,
                        onBookmark: {
                            _ = viewModel.createBookmark(
                                chunkIndex: selection.chunkIndex,
                                startWordIndex: selection.startWordIndex,
                                endWordIndex: selection.endWordIndex,
                                quoteText: selection.selectedText,
                                pageIndex: selection.pageIndex
                            )
                            clearPDFSelectionTrigger &+= 1
                            activePDFSelection = nil
                        },
                        onAddNote: {
                            if let created = viewModel.createBookmark(
                                chunkIndex: selection.chunkIndex,
                                startWordIndex: selection.startWordIndex,
                                endWordIndex: selection.endWordIndex,
                                quoteText: selection.selectedText,
                                pageIndex: selection.pageIndex
                            ) {
                                viewModel.editingBookmark = created
                            }
                            clearPDFSelectionTrigger &+= 1
                            activePDFSelection = nil
                        },
                        onStartHere: {
                            viewModel.seek(
                                toChunkIndex: selection.chunkIndex,
                                wordIndex: selection.startWordIndex,
                                autoPlay: true
                            )
                            clearPDFSelectionTrigger &+= 1
                            activePDFSelection = nil
                        },
                        onCopy: {
                            viewModel.copyTextToPasteboard(selection.selectedText)
                            clearPDFSelectionTrigger &+= 1
                            activePDFSelection = nil
                        }
                    )
                    .position(selection.anchorPoint)
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
                }

                if viewModel.showAccessibilityPermissionBanner || viewModel.inlineErrorMessage != nil {
                    VStack(spacing: 8) {
                        if viewModel.showAccessibilityPermissionBanner {
                            accessibilityPermissionBanner
                        }
                        if let errorMessage = viewModel.inlineErrorMessage {
                            inlineErrorBanner(message: errorMessage)
                        }
                        Spacer()
                    }
                    .padding(.top, 14)
                    .padding(.horizontal, 20)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                if viewModel.isLoadingDocument {
                    ProgressView("Preparing document…")
                        .font(ReaderTheme.Typography.bodyMedium)
                        .foregroundStyle(ReaderTheme.inkPrimary)
                        .padding(18)
                        .glassEffect(.regular, in: .rect(cornerRadius: ReaderTheme.Radius.xl))
                }

                if showsDetailDocument && !viewModel.chunks.isEmpty {
                    VStack {
                        Spacer()
                        PlayerCapsuleView(
                            viewModel: viewModel,
                            onOpenSettings: onOpenSettings
                        )
                        .padding(.bottom, 22)
                        .padding(.horizontal, 20)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            .zIndex(0)
        }
        .animation(.snappy(duration: 0.2), value: viewModel.inlineErrorMessage)
        .animation(.snappy(duration: 0.2), value: viewModel.showAccessibilityPermissionBanner)
        .animation(.snappy(duration: 0.2), value: viewModel.isRunningOCR)
        .animation(.snappy(duration: 0.2), value: viewModel.showsScannedPDFBanner)
        .animation(.snappy(duration: 0.2), value: viewModel.showsSplitTextTip)
        .onDrop(of: Self.acceptedDropTypes, isTargeted: $isDropTargeted) { providers in
            handleDroppedProviders(providers)
        }
        .overlay {
            if isDropTargeted {
                RoundedRectangle(cornerRadius: ReaderTheme.Radius.xl, style: .continuous)
                    .strokeBorder(ReaderTheme.primary, style: StrokeStyle(lineWidth: 2.5, dash: [8, 6]))
                    .background(
                        RoundedRectangle(cornerRadius: ReaderTheme.Radius.xl, style: .continuous)
                            .fill(ReaderTheme.primary.opacity(0.06))
                    )
                    .padding(10)
                    .allowsHitTesting(false)
            }
        }
        .onAppear {
            installKeyboardMonitor()
        }
        .onDisappear {
            removeKeyboardMonitor()
            viewModel.persistProgress()
        }
    }

    // MARK: - Unified 52pt Detail Top Bar (Left Title + Flexible Drag Region + Right Controls)

    private var unifiedTopBar: some View {
        HStack(spacing: ReaderTheme.Spacing.gutterMD) {
            if !isSidebarVisible {
                HStack(spacing: 4) {
                    SidebarToolbarIconButton(
                        systemImage: "sidebar.left",
                        helpText: "Show Library Sidebar (⌘\\)",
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
                .padding(.leading, 78)

                Rectangle()
                    .fill(ReaderTheme.outlineVariant)
                    .frame(width: 1, height: 18)
            }

            toolbarLeadingContent
                .padding(.leading, isSidebarVisible ? 24 : 4)
                .layoutPriority(0)

            // Flexible window-drag region keeping leading & trailing clusters cleanly separated.
            Color.clear
                .frame(minWidth: 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(WindowDragGesture())
                .allowsWindowActivationEvents(true)

            toolbarTrailingContent
                .padding(.trailing, 24)
                .layoutPriority(1)
        }
        .frame(height: ReaderTheme.Spacing.toolbarHeight)
        .background(ReaderTheme.surfaceContainerLow)
    }

    @ViewBuilder
    private var toolbarLeadingContent: some View {
        if let doc = viewModel.activeDocument, showsDetailDocument {
            HStack(spacing: ReaderTheme.Spacing.gutterSM) {
                Text(doc.title)
                    .font(ReaderTheme.Typography.titleSmall)
                    .foregroundStyle(ReaderTheme.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                if !viewModel.isViewingPDF {
                    let sourceColors = ReaderTheme.sourceBadgeColors(for: doc.sourceType)
                    EditorialBadge(
                        text: doc.sourceType.badgeLabel,
                        foreground: sourceColors.foreground,
                        background: sourceColors.background
                    )
                }

                if viewModel.isViewingPDF && viewModel.activeDocumentHasOCR {
                    EditorialBadge(
                        text: "OCR",
                        foreground: ReaderTheme.badgeOCRText,
                        background: ReaderTheme.badgeOCRBackground
                    )
                }

                EditorialBadge(
                    text: viewModel.documentLanguage.badgeText,
                    foreground: ReaderTheme.badgeLangText,
                    background: ReaderTheme.badgeLangBackground
                )
            }
        } else {
            Image("QuartoLogo")
                .resizable()
                .scaledToFit()
                .frame(height: 17)
                .accessibilityLabel("Quarto")
        }
    }

    @ViewBuilder
    private var toolbarTrailingContent: some View {
        if showsDetailDocument, viewModel.isViewingPDF {
            pdfToolbarControls
        } else if showsDetailDocument {
            cleanTextToolbarControls
        } else {
            Text("100% On-Device · EN & DE")
                .font(ReaderTheme.Typography.labelMedium)
                .foregroundStyle(ReaderTheme.inkSecondary)
                .fixedSize()
        }
    }

    private var pdfToolbarControls: some View {
        HStack(spacing: ReaderTheme.Spacing.gutterSM) {
            // Segmented Zoom Pill (- | 100% | + | Fit)
            HStack(spacing: 2) {
                Button {
                    triggerZoom(.zoomOut)
                } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(ReaderTheme.inkSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Zoom Out (⌘⌥−)")

                Text("\(viewModel.pdfScalePercentage)%")
                    .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                    .foregroundStyle(ReaderTheme.inkPrimary)
                    .frame(width: 44)
                    .multilineTextAlignment(.center)

                Button {
                    triggerZoom(.zoomIn)
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(ReaderTheme.inkSecondary)
                        .frame(width: 24, height: 24)
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .help("Zoom In (⌘⌥+)")

                Rectangle()
                    .fill(ReaderTheme.outlineVariant)
                    .frame(width: 1, height: 14)
                    .padding(.horizontal, 2)

                Button {
                    triggerZoom(.fitWidth)
                } label: {
                    Text("Fit")
                        .font(ReaderTheme.Typography.labelMedium)
                        .foregroundStyle(ReaderTheme.inkSecondary)
                        .padding(.horizontal, 7)
                        .frame(height: 24)
                }
                .buttonStyle(.plain)
                .help("Fit Page Width (⌘⌥0)")
            }
            .padding(.horizontal, 6)
            .frame(height: 30)
            .background(Capsule().fill(ReaderTheme.toolbarControlBackground))
            .overlay(Capsule().strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1))
            .fixedSize()

            // Page Pill
            Text("p. \(viewModel.currentPDFPageNumber) / \(max(1, viewModel.activePDFPageCount))")
                .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                .foregroundStyle(ReaderTheme.inkSecondary)
                .padding(.horizontal, 11)
                .frame(height: 28)
                .background(Capsule().fill(ReaderTheme.toolbarControlBackground))
                .overlay(Capsule().strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1))
                .fixedSize()

            // Paper-Tone Filter Menu (Original / Warm Sepia / Dimmed)
            Menu {
                ForEach(PDFPaperTone.allCases) { tone in
                    Button {
                        viewModel.settings.pdfPaperTone = tone
                    } label: {
                        HStack {
                            Text(tone.displayName)
                            if viewModel.settings.pdfPaperTone == tone {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                let isFiltered = viewModel.settings.pdfPaperTone != .original
                HStack(spacing: 6) {
                    Image(systemName: "circle.lefthalf.filled")
                        .font(.system(size: 13, weight: .medium))
                    if isFiltered {
                        Text(viewModel.settings.pdfPaperTone.shortLabel)
                            .font(ReaderTheme.Typography.labelMedium)
                    }
                }
                .foregroundStyle(isFiltered ? ReaderTheme.inkPrimary : ReaderTheme.inkSecondary)
                .padding(.horizontal, isFiltered ? 11 : 0)
                .frame(minWidth: 32, minHeight: 32)
                .frame(height: 32)
                .background(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .fill(isFiltered ? ReaderTheme.surfaceContainerHigh : ReaderTheme.toolbarControlBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .strokeBorder(isFiltered ? ReaderTheme.outline : ReaderTheme.outlineVariant, lineWidth: 1)
                )
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("PDF Paper Tone Filter (\(viewModel.settings.pdfPaperTone.displayName))")

            bookmarkToolbarButton
            ocrToolbarButton
            searchToolbarButton
            documentInfoButton
        }
    }

    private var cleanTextToolbarControls: some View {
        HStack(spacing: ReaderTheme.Spacing.gutterSM) {
            // Typography Comfort Popover ("Aa")
            Button {
                showingTypographyPopover.toggle()
            } label: {
                Text("Aa")
                    .font(.system(size: 14, weight: .semibold, design: .serif))
                    .foregroundStyle(showingTypographyPopover ? ReaderTheme.primaryHighlight : ReaderTheme.inkPrimary)
                    .padding(.horizontal, 10)
                    .frame(height: 32)
                    .background(
                        RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                            .fill(showingTypographyPopover ? ReaderTheme.badgeTextBackground : ReaderTheme.toolbarControlBackground)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                            .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .help("Typography & Reading Comfort")
            .popover(isPresented: $showingTypographyPopover, arrowEdge: .bottom) {
                typographyComfortPopover
                    .presentationBackground(ReaderTheme.surfaceContainerLowest)
            }

            bookmarkToolbarButton
            searchToolbarButton

            // Progress Pill ("5 / 6 · 83% · 1 min left") with stable minWidth so speed changes never jitter neighbors
            Text(viewModel.cleanTextToolbarProgressText)
                .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                .foregroundStyle(ReaderTheme.inkSecondary)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(minWidth: 148, minHeight: 30)
                .frame(height: 30)
                .background(Capsule().fill(ReaderTheme.toolbarControlBackground))
                .overlay(Capsule().strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1))
                .fixedSize()
        }
    }

    private var bookmarkToolbarButton: some View {
        let isBookmarked = viewModel.isCurrentSentenceBookmarked
        return Button {
            viewModel.toggleBookmarkForCurrentSentence()
        } label: {
            Image(systemName: isBookmarked ? "bookmark.fill" : "bookmark")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isBookmarked ? ReaderTheme.bookmarkAccent : ReaderTheme.inkSecondary)
                .frame(width: 32, height: 32)
                .background(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .fill(isBookmarked ? ReaderTheme.bookmarkCardFill : ReaderTheme.toolbarControlBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .strokeBorder(
                            isBookmarked ? ReaderTheme.bookmarkCardBorder : ReaderTheme.outlineVariant,
                            lineWidth: 1
                        )
                )
        }
        .buttonStyle(.plain)
        .help(isBookmarked ? "Remove Bookmark (⌘D)" : "Bookmark Sentence (⌘D)")
    }

    private var ocrToolbarButton: some View {
        let isActive = viewModel.activeDocumentHasOCR || viewModel.showingOCRPopover || viewModel.isRunningOCR
        return Button {
            viewModel.showingOCRPopover.toggle()
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "doc.text.viewfinder")
                    .font(.system(size: 12, weight: .medium))
                Text("OCR")
                    .font(ReaderTheme.Typography.labelMedium)
                Image(systemName: "chevron.down")
                    .font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(isActive ? ReaderTheme.badgeOCRText : ReaderTheme.inkSecondary)
            .padding(.horizontal, 9)
            .frame(height: 32)
            .background(
                RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                    .fill(isActive ? ReaderTheme.badgeOCRBackground : ReaderTheme.toolbarControlBackground)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                    .strokeBorder(
                        isActive ? ReaderTheme.badgeOCRText.opacity(0.32) : ReaderTheme.outlineVariant,
                        lineWidth: 1
                    )
            )
            .fixedSize()
        }
        .buttonStyle(.plain)
        .help("On-Device Apple Vision OCR")
        .popover(isPresented: $viewModel.showingOCRPopover, arrowEdge: .bottom) {
            PDFOCRPopoverView(
                layerSource: Binding(
                    get: { viewModel.ocrLayerSource },
                    set: { viewModel.setOCRLayerSource($0) }
                ),
                languageOption: $viewModel.ocrLanguageOption,
                recognizedPageCount: viewModel.cachedOCRPages.count,
                totalPageCount: viewModel.activePDFPageCount,
                currentPDFPageNumber: viewModel.currentPDFPageNumber,
                isCurrentPageRecognized: viewModel.isCurrentPDFPageRecognized,
                isRunningOCR: viewModel.isRunningOCR,
                onScanCurrentPage: {
                    viewModel.showingOCRPopover = false
                    viewModel.scanCurrentPDFPageWithOCR()
                },
                onScanAllPages: {
                    viewModel.showingOCRPopover = false
                    viewModel.scanAllPDFPagesWithOCR()
                },
                onCancelScan: {
                    viewModel.cancelOCRScan()
                },
                onClearCachedOCR: {
                    viewModel.showingOCRPopover = false
                    viewModel.clearCachedOCR()
                }
            )
            .presentationBackground(ReaderTheme.surfaceContainerLowest)
        }
    }

    private var searchToolbarButton: some View {
        let isPresented = viewModel.isSearchBarPresented
        return Button {
            if isPresented {
                viewModel.dismissSearchBar()
            } else {
                viewModel.presentSearchBar()
            }
        } label: {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(isPresented ? ReaderTheme.primaryHighlight : ReaderTheme.inkSecondary)
                .frame(width: 32, height: 32)
                .background(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .fill(isPresented ? ReaderTheme.badgeTextBackground : ReaderTheme.toolbarControlBackground)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .help("Find in Document (⌘F)")
    }

    private var documentInfoButton: some View {
        Button {
            showingDocumentInfoPopover.toggle()
        } label: {
            Image(systemName: "info.circle")
                .font(.system(size: 15, weight: .regular))
                .foregroundStyle(showingDocumentInfoPopover ? ReaderTheme.primaryHighlight : ReaderTheme.inkSecondary)
                .frame(width: 32, height: 32)
                .background(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .fill(showingDocumentInfoPopover ? ReaderTheme.surfaceContainerHigh : Color.clear)
                )
        }
        .buttonStyle(.plain)
        .help("Document info & progress")
        .popover(isPresented: $showingDocumentInfoPopover, arrowEdge: .bottom) {
            activeDocumentInfoPopover
                .presentationBackground(ReaderTheme.surfaceContainerLowest)
        }
    }

    private var typographyComfortPopover: some View {
        VStack(alignment: .leading, spacing: 14) {
            // FONT (Serif | Sans)
            VStack(alignment: .leading, spacing: 6) {
                Text("FONT")
                    .font(ReaderTheme.Typography.labelSmall)
                    .tracking(0.8)
                    .foregroundStyle(ReaderTheme.inkSecondary)

                HStack(spacing: 2) {
                    typefaceButton(title: "Serif", isSerif: true)
                    typefaceButton(title: "Sans", isSerif: false)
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
            }

            // SIZE (A− / A+)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("SIZE")
                        .font(ReaderTheme.Typography.labelSmall)
                        .tracking(0.8)
                        .foregroundStyle(ReaderTheme.inkSecondary)
                    Spacer()
                    Text("\(Int(viewModel.settings.cleanTextFontSize.rounded())) pt")
                        .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                        .foregroundStyle(ReaderTheme.inkCalmed)
                }

                HStack(spacing: 8) {
                    Button {
                        viewModel.settings.cleanTextFontSize -= 1
                    } label: {
                        Text("A−")
                            .font(.system(size: 13, weight: .medium, design: .serif))
                            .foregroundStyle(ReaderTheme.inkPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .background(
                                RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                                    .fill(ReaderTheme.surfaceContainerLow)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                                    .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Decrease Font Size")

                    Button {
                        viewModel.settings.cleanTextFontSize += 1
                    } label: {
                        Text("A+")
                            .font(.system(size: 15, weight: .semibold, design: .serif))
                            .foregroundStyle(ReaderTheme.inkPrimary)
                            .frame(maxWidth: .infinity)
                            .frame(height: 30)
                            .background(
                                RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                                    .fill(ReaderTheme.surfaceContainerLow)
                            )
                            .overlay(
                                RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                                    .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
                            )
                    }
                    .buttonStyle(.plain)
                    .help("Increase Font Size")
                }
            }

            // LINE SPACING (Compact | Normal | Relaxed)
            VStack(alignment: .leading, spacing: 6) {
                Text("LINE SPACING")
                    .font(ReaderTheme.Typography.labelSmall)
                    .tracking(0.8)
                    .foregroundStyle(ReaderTheme.inkSecondary)

                HStack(spacing: 2) {
                    lineSpacingChip("Compact", value: 6)
                    lineSpacingChip("Normal", value: 10)
                    lineSpacingChip("Relaxed", value: 15)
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
            }

            // PAGE THEME (Light | Warm | Dark)
            VStack(alignment: .leading, spacing: 6) {
                Text("PAGE THEME")
                    .font(ReaderTheme.Typography.labelSmall)
                    .tracking(0.8)
                    .foregroundStyle(ReaderTheme.inkSecondary)

                HStack(spacing: 8) {
                    ForEach(ReaderPageTheme.allCases) { theme in
                        let isSelected = viewModel.settings.readerPageTheme == theme
                        Button {
                            viewModel.settings.readerPageTheme = theme
                        } label: {
                            Text(theme.displayName)
                                .font(ReaderTheme.Typography.labelMedium)
                                .foregroundStyle(theme.swatchText)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 7)
                                .background(
                                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                                        .fill(theme.swatchFill)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                                        .strokeBorder(
                                            isSelected ? ReaderTheme.primary : ReaderTheme.outline,
                                            lineWidth: isSelected ? 2 : 1
                                        )
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 280)
        .background(ReaderTheme.surfaceContainerLowest)
    }

    private func typefaceButton(title: String, isSerif: Bool) -> some View {
        let isSelected = viewModel.settings.cleanTextUseSerif == isSerif
        return Button {
            viewModel.settings.cleanTextUseSerif = isSerif
        } label: {
            Text(title)
                .font(.system(size: 12.5, weight: .medium, design: isSerif ? .serif : .default))
                .foregroundStyle(isSelected ? ReaderTheme.inkPrimary : ReaderTheme.inkCalmed)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.sm, style: .continuous)
                        .fill(isSelected ? ReaderTheme.surfaceContainerLowest : Color.clear)
                )
        }
        .buttonStyle(.plain)
    }

    private func lineSpacingChip(_ label: String, value: Double) -> some View {
        let isSelected = abs(viewModel.settings.cleanTextLineSpacing - value) < 1.5
        return Button {
            viewModel.settings.cleanTextLineSpacing = value
        } label: {
            Text(label)
                .font(ReaderTheme.Typography.labelMedium)
                .foregroundStyle(isSelected ? ReaderTheme.inkPrimary : ReaderTheme.inkCalmed)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.sm, style: .continuous)
                        .fill(isSelected ? ReaderTheme.surfaceContainerLowest : Color.clear)
                )
        }
        .buttonStyle(.plain)
    }

    private var activeDocumentInfoPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(viewModel.activeTitle)
                .font(ReaderTheme.Typography.titleSmall)
                .foregroundStyle(ReaderTheme.inkPrimary)
                .lineLimit(3)

            Divider()

            infoPopoverRow("Language", viewModel.documentLanguage.displayName)
            infoPopoverRow("Engine", viewModel.activeBackendBadgeText)
            if viewModel.isViewingPDF {
                infoPopoverRow("Page", "\(viewModel.currentPDFPageNumber) / \(max(1, viewModel.activePDFPageCount))")
            }
            infoPopoverRow("Progress", "\(viewModel.progressPercentage)% · \(viewModel.progressReadout)")
            if viewModel.estimatedRemainingMinutes > 0 {
                infoPopoverRow("Remaining", "~\(viewModel.estimatedRemainingMinutes) min at \(PlayerCapsuleView.formattedSpeed(viewModel.settings.playbackSpeed))")
            }
        }
        .padding(14)
        .frame(width: 260)
        .background(ReaderTheme.surfaceContainerLowest)
    }

    private func infoPopoverRow(_ label: String, _ value: String) -> some View {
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

    private func triggerZoom(_ action: PDFZoomAction) {
        zoomCommandAction = action
        zoomCommandTrigger &+= 1
    }

    // MARK: - Main Reader Content

    @ViewBuilder
    private var readerContent: some View {
        if let pdfDoc = viewModel.activePDFDocument,
           let indexed = viewModel.indexedPDF,
           showsDetailDocument {
            PDFOverlayReaderView(
                pdfDocument: pdfDoc,
                indexedPDF: indexed,
                activeChunkIndex: viewModel.snapshot.activeChunkIndex,
                activeWordIndex: viewModel.snapshot.activeWordIndex,
                inFlightChunkIndex: viewModel.snapshot.inFlightChunkIndex,
                isPlaying: viewModel.snapshot.isPlaying,
                showProcessingCue: viewModel.settings.showProcessingHighlight,
                paperTone: viewModel.settings.pdfPaperTone,
                bookmarkSpanGroups: viewModel.bookmarkSpanGroups,
                searchMatchSpans: viewModel.searchMatchSpans,
                activeSearchMatchSpans: viewModel.activeSearchMatchSpans,
                autoScrollPaused: $viewModel.autoScrollPaused,
                scrollToActiveTrigger: viewModel.scrollToActiveTrigger,
                scrollToPageTrigger: viewModel.scrollToPDFPageTrigger,
                scrollToPageTarget: viewModel.scrollToPDFPageTarget,
                scrollToSpanTrigger: viewModel.scrollToSearchSpanTrigger,
                scrollToSpanTarget: viewModel.scrollToSearchSpanTarget,
                clearSelectionTrigger: clearPDFSelectionTrigger,
                zoomCommandTrigger: zoomCommandTrigger,
                zoomCommandAction: zoomCommandAction,
                onWordClick: { chunkIndex, wordIndex in
                    activePDFSelection = nil
                    viewModel.seek(toChunkIndex: chunkIndex, wordIndex: wordIndex, autoPlay: true)
                },
                onPageChanged: { pageNum in
                    if viewModel.currentPDFPageNumber != pageNum {
                        viewModel.currentPDFPageNumber = pageNum
                    }
                },
                onScaleChanged: { pct in
                    if viewModel.pdfScalePercentage != pct {
                        viewModel.pdfScalePercentage = pct
                    }
                },
                onSelectionChanged: { payload in
                    if activePDFSelection != payload {
                        activePDFSelection = payload
                    }
                }
            )
        } else if showsDetailDocument {
            CleanTextReaderView(
                title: viewModel.activeTitle,
                chunks: viewModel.chunks,
                chunkMetadata: viewModel.chunkMetadata,
                isEPUB: viewModel.isViewingEPUB,
                activeChunkIndex: viewModel.snapshot.activeChunkIndex,
                activeWordIndex: viewModel.snapshot.activeWordIndex,
                inFlightChunkIndex: viewModel.snapshot.inFlightChunkIndex,
                showProcessingCue: viewModel.settings.showProcessingHighlight,
                bookmarkedChunkIndices: viewModel.bookmarkedChunkIndices,
                searchMatches: viewModel.isSearchBarPresented ? viewModel.searchMatches : [],
                activeSearchMatchID: viewModel.isSearchBarPresented ? viewModel.activeSearchMatch?.id : nil,
                fontSize: CGFloat(viewModel.settings.cleanTextFontSize),
                useSerif: viewModel.settings.cleanTextUseSerif,
                lineSpacing: CGFloat(viewModel.settings.cleanTextLineSpacing),
                pageTheme: viewModel.settings.readerPageTheme,
                autoScrollPaused: $viewModel.autoScrollPaused,
                scrollToActiveTrigger: viewModel.scrollToActiveTrigger,
                scrollToChunkTrigger: viewModel.scrollToChunkTrigger,
                scrollToChunkTarget: viewModel.scrollToChunkTarget,
                onWordClick: { chunkIndex, wordIndex in
                    viewModel.seek(toChunkIndex: chunkIndex, wordIndex: wordIndex, autoPlay: true)
                },
                onToggleBookmarkChunk: { chunk in
                    if let existing = viewModel.activeDocumentBookmarks.first(where: { $0.chunkIndex == chunk.chunkIndex }) {
                        viewModel.deleteBookmark(existing)
                    } else {
                        _ = viewModel.createBookmark(
                            chunkIndex: chunk.chunkIndex,
                            startWordIndex: 0,
                            endWordIndex: max(0, chunk.words.count - 1),
                            quoteText: chunk.displayText
                        )
                    }
                },
                onAddNoteToChunk: { chunk in
                    if let existing = viewModel.activeDocumentBookmarks.first(where: { $0.chunkIndex == chunk.chunkIndex }) {
                        viewModel.editingBookmark = existing
                    } else if let created = viewModel.createBookmark(
                        chunkIndex: chunk.chunkIndex,
                        startWordIndex: 0,
                        endWordIndex: max(0, chunk.words.count - 1),
                        quoteText: chunk.displayText
                    ) {
                        viewModel.editingBookmark = created
                    }
                },
                onCopyChunk: { chunk in
                    viewModel.copyTextToPasteboard(chunk.displayText)
                }
            )
        } else if let session = viewModel.quickReadSession {
            quickReadActivePlaceholder(session: session)
        } else {
            emptyStateView
        }
    }

    private func quickReadActivePlaceholder(session: QuickReadSession) -> some View {
        VStack(spacing: 18) {
            ZStack {
                RoundedRectangle(cornerRadius: ReaderTheme.Radius.xxl, style: .continuous)
                    .fill(ReaderTheme.badgeQuickBackground)
                    .frame(width: 60, height: 60)
                Image(systemName: "bolt.horizontal.circle.fill")
                    .font(.system(size: 28, weight: .regular))
                    .foregroundStyle(ReaderTheme.badgeQuickText)
            }

            VStack(spacing: 6) {
                Text("Quarto Quick Read Active")
                    .font(ReaderTheme.Typography.displayMedium)
                    .foregroundStyle(ReaderTheme.inkPrimary)

                Text(session.sourceAppName.map { "Reading selection captured from \($0) in the floating Quarto Quick Read panel." }
                    ?? "Reading captured selection in the floating Quarto Quick Read panel.")
                    .font(ReaderTheme.Typography.bodyMedium)
                    .foregroundStyle(ReaderTheme.inkSecondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }

            HStack(spacing: 12) {
                Button(action: onShowQuickReadPanel) {
                    HStack(spacing: 6) {
                        Image(systemName: "macwindow")
                        Text("Show Quick Read")
                    }
                    .font(ReaderTheme.Typography.labelLarge)
                    .foregroundStyle(ReaderTheme.onPrimary)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(Capsule().fill(ReaderTheme.primary))
                }
                .buttonStyle(.plain)

                Button {
                    viewModel.saveQuickReadToLibrary()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.and.arrow.down")
                        Text("Save to Library")
                    }
                    .font(ReaderTheme.Typography.labelLarge)
                    .foregroundStyle(ReaderTheme.inkPrimary)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(Capsule().fill(ReaderTheme.surfaceContainerLowest))
                    .overlay(Capsule().strokeBorder(ReaderTheme.inkPrimary, lineWidth: 1))
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ReaderTheme.background)
    }

    // MARK: - Editorial Empty State (Screen 3A)

    private var emptyStateView: some View {
        VStack(spacing: ReaderTheme.Spacing.gutterXL) {
            VStack(spacing: 0) {
                Image("QuartoLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 46)
                    .accessibilityLabel("Quarto")
                    .padding(.bottom, ReaderTheme.Spacing.gutterMD)

                Text("Drop a PDF, EPUB, Markdown, or TXT file here, import from Finder, or paste English or German text to start listening offline.")
                    .font(ReaderTheme.Typography.bodyMedium)
                    .foregroundStyle(ReaderTheme.inkSecondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .frame(maxWidth: 380)
                    .padding(.bottom, ReaderTheme.Spacing.gutterXL)

                HStack(spacing: ReaderTheme.Spacing.gutterMD) {
                    Button(action: onImportPDFTap) {
                        HStack(spacing: 8) {
                            Image(systemName: "doc.badge.plus")
                                .font(.system(size: 14, weight: .medium))
                            Text("Import File…")
                                .font(ReaderTheme.Typography.labelLarge)
                        }
                        .foregroundStyle(ReaderTheme.onPrimary)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(ReaderTheme.primary))
                    }
                    .buttonStyle(.plain)

                    Button(action: onPasteTextTap) {
                        HStack(spacing: 8) {
                            Image(systemName: "doc.on.clipboard")
                                .font(.system(size: 14, weight: .medium))
                            Text("Paste Text")
                                .font(ReaderTheme.Typography.labelLarge)
                        }
                        .foregroundStyle(ReaderTheme.inkPrimary)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 10)
                        .background(Capsule().fill(ReaderTheme.toolbarControlBackground))
                        .overlay(Capsule().strokeBorder(ReaderTheme.inkPrimary, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }

                HStack(spacing: 6) {
                    Image(systemName: "doc.text.viewfinder")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ReaderTheme.badgeOCRText)
                    Text("Scanned PDFs use Apple Vision OCR on this Mac, offline.")
                        .font(ReaderTheme.Typography.labelMedium)
                        .foregroundStyle(ReaderTheme.inkSecondary)
                }
                .padding(.top, ReaderTheme.Spacing.gutterLG)
            }
            .padding(.horizontal, 40)
            .padding(.vertical, 48)
            .frame(maxWidth: 520)
            .background(
                RoundedRectangle(cornerRadius: ReaderTheme.Radius.xxl, style: .continuous)
                    .fill(ReaderTheme.surface)
                    .shadow(color: ReaderTheme.inkPrimary.opacity(0.06), radius: 16, y: 8)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ReaderTheme.Radius.xxl, style: .continuous)
                    .strokeBorder(ReaderTheme.outline, style: StrokeStyle(lineWidth: 2, dash: [7, 5]))
            )

            // Minimal Shortcut Hint Bar
            HStack(spacing: 12) {
                Text("\(viewModel.currentHotkeyShortcut.symbolDisplayString) Read selection anywhere")
                Text("·")
                Text("Space Play/Pause")
                Text("·")
                Text("← → Skip")
            }
            .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
            .foregroundStyle(ReaderTheme.inkSecondary)
        }
        .padding(ReaderTheme.Spacing.gutterXL)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(ReaderTheme.background)
    }

    // MARK: - Banners

    private var accessibilityPermissionBanner: some View {
        HStack(spacing: 10) {
            Image(systemName: "hand.raised.shield.fill")
                .foregroundStyle(ReaderTheme.amberHighlight)
            VStack(alignment: .leading, spacing: 2) {
                Text("Accessibility Permission Needed")
                    .font(ReaderTheme.Typography.titleSmall)
                    .foregroundStyle(ReaderTheme.inkPrimary)
                Text("Grant Quarto Accessibility access in System Settings so \(viewModel.currentHotkeyShortcut.symbolDisplayString) can read selected text from other apps.")
                    .font(ReaderTheme.Typography.labelMedium)
                    .foregroundStyle(ReaderTheme.inkSecondary)
            }
            Spacer()
            Button("Open System Settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
                    NSWorkspace.shared.open(url)
                }
            }
            .buttonStyle(.borderedProminent)
            .tint(ReaderTheme.primary)
            .controlSize(.small)

            Button("Quarto Settings") {
                onOpenSettings()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)

            Button {
                viewModel.showAccessibilityPermissionBanner = false
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(ReaderTheme.inkSecondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: ReaderTheme.Radius.lg))
        .frame(maxWidth: 720)
    }

    private func inlineErrorBanner(message: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(ReaderTheme.amberHighlight)
            Text(message)
                .font(ReaderTheme.Typography.bodyMedium)
                .foregroundStyle(ReaderTheme.inkPrimary)
                .lineLimit(3)
            Spacer()
            Button {
                viewModel.inlineErrorMessage = nil
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .foregroundStyle(ReaderTheme.inkSecondary)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .glassEffect(.regular, in: .rect(cornerRadius: ReaderTheme.Radius.lg))
        .frame(maxWidth: 640)
    }

    // MARK: - Drag & Drop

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

    // MARK: - In-App Keyboard Shortcuts

    private func installKeyboardMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            handleKeyDown(event)
        }
    }

    private func removeKeyboardMonitor() {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        guard let keyWindow = NSApp.keyWindow else { return event }
        // Ignore shortcuts when a sheet/modal is open.
        if keyWindow.attachedSheet != nil || keyWindow.isSheet {
            return event
        }
        guard viewModel.hasActiveContent else { return event }

        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let chars = (event.charactersIgnoringModifiers ?? "").lowercased()

        // Cmd + F -> Always open & immediately focus the in-document search input (even if another
        // text field or the search bar itself already has focus).
        if chars == "f" && modifiers == .command {
            viewModel.presentSearchBar()
            return nil
        }

        // Ignore remaining playback/navigation shortcuts while a text input has focus.
        if keyWindow.firstResponder is NSTextView {
            return event
        }

        // Escape -> Dismiss docked search bar or active PDF selection pill
        if event.keyCode == 53 && modifiers.isEmpty {
            if activePDFSelection != nil {
                clearPDFSelectionTrigger &+= 1
                activePDFSelection = nil
                return nil
            }
            if viewModel.isSearchBarPresented {
                viewModel.dismissSearchBar()
                return nil
            }
        }

        // Space -> Play / Pause
        if event.keyCode == 49 && modifiers.isEmpty {
            viewModel.togglePlayPause()
            return nil
        }

        // Left / Right Arrow -> Sentence navigation; Option + Left/Right -> Word navigation
        if event.keyCode == 123 {
            if modifiers.isEmpty {
                viewModel.previousSentence()
                return nil
            } else if modifiers == .option {
                viewModel.previousWord()
                return nil
            }
        }
        if event.keyCode == 124 {
            if modifiers.isEmpty {
                viewModel.nextSentence()
                return nil
            } else if modifiers == .option {
                viewModel.nextWord()
                return nil
            }
        }

        // Cmd + Plus / Minus -> Playback speed (+/- 0.25×)
        // Cmd + D -> Bookmark current sentence
        // Cmd + Option + Plus / Minus / 0 -> PDF zoom controls
        if modifiers == .command || modifiers == [.command, .shift] {
            if chars == "d" && modifiers == .command {
                viewModel.toggleBookmarkForCurrentSentence()
                return nil
            } else if chars == "+" || chars == "=" {
                viewModel.adjustSpeed(by: 0.25)
                return nil
            } else if chars == "-" || chars == "_" {
                viewModel.adjustSpeed(by: -0.25)
                return nil
            }
        } else if modifiers == [.command, .option] || modifiers == [.command, .option, .shift] {
            if viewModel.isViewingPDF {
                if chars == "+" || chars == "=" {
                    triggerZoom(.zoomIn)
                    return nil
                } else if chars == "-" || chars == "_" {
                    triggerZoom(.zoomOut)
                    return nil
                } else if chars == "0" {
                    triggerZoom(.fitWidth)
                    return nil
                }
            }
        }

        return event
    }
}
