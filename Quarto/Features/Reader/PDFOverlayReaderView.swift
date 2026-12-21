import AppKit
import PDFKit
import SwiftUI

/// Zoom commands triggered from the compact Liquid Glass PDF utility pill or keyboard shortcuts.
enum PDFZoomAction: Equatable, Sendable {
    case zoomIn
    case zoomOut
    case fitWidth
}

/// Active dragged text selection on a PDF page, mapped to the owning `TextChunk` and word range
/// so the micro-selection pill can Bookmark, Add Note, Start Here, or Copy seamlessly.
struct PDFSelectionPayload: Equatable, Sendable {
    let selectedText: String
    let chunkIndex: Int
    let startWordIndex: Int
    let endWordIndex: Int
    let pageIndex: Int
    /// Top-left-origin SwiftUI point inside `PDFOverlayReaderView` above the selected text.
    let anchorPoint: CGPoint
}

/// Direct PDF reader wrapping `PDFKit.PDFView` with a synced, non-destructive coordinate overlay
/// (`PDFHighlightOverlayView`), optional paper-tone filter (`PDFPaperToneOverlayView`),
/// click-any-word seeking (preserving normal drag-selection), and centered auto-scroll.
/// All utility controls live in the unified top toolbar—leaving ZERO floating overlays on the PDF.
struct PDFOverlayReaderView: View {
    let pdfDocument: PDFDocument
    let indexedPDF: IndexedPDFDocument
    let activeChunkIndex: Int
    let activeWordIndex: Int
    let inFlightChunkIndex: Int?
    let isPlaying: Bool
    let showProcessingCue: Bool
    let paperTone: PDFPaperTone
    let bookmarkSpanGroups: [[PDFWordSpan]]
    let searchMatchSpans: [PDFWordSpan]
    let activeSearchMatchSpans: [PDFWordSpan]
    @Binding var autoScrollPaused: Bool
    let scrollToActiveTrigger: Int
    let scrollToPageTrigger: Int
    let scrollToPageTarget: Int?
    let scrollToSpanTrigger: Int
    let scrollToSpanTarget: PDFWordSpan?
    let clearSelectionTrigger: Int
    let zoomCommandTrigger: Int
    let zoomCommandAction: PDFZoomAction?
    let onWordClick: (Int, Int) -> Void
    let onPageChanged: (Int) -> Void
    let onScaleChanged: (Int) -> Void
    let onSelectionChanged: (PDFSelectionPayload?) -> Void

    private var activeSentenceSpans: [PDFWordSpan] {
        guard activeChunkIndex >= 0, activeChunkIndex < indexedPDF.chunks.count else { return [] }
        return indexedPDF.chunks[activeChunkIndex].pdfSpans
    }

    private var activeWordSpans: [PDFWordSpan] {
        guard activeChunkIndex >= 0, activeChunkIndex < indexedPDF.chunks.count else { return [] }
        let words = indexedPDF.chunks[activeChunkIndex].words
        guard activeWordIndex >= 0, activeWordIndex < words.count else { return [] }
        return words[activeWordIndex].pdfSpans
    }

    private var processingChunkSpans: [PDFWordSpan] {
        guard let inFlightChunkIndex,
              inFlightChunkIndex != activeChunkIndex,
              inFlightChunkIndex >= 0,
              inFlightChunkIndex < indexedPDF.chunks.count else {
            return []
        }
        return indexedPDF.chunks[inFlightChunkIndex].pdfSpans
    }

    var body: some View {
        PDFKitRepresentableView(
            pdfDocument: pdfDocument,
            indexedPDF: indexedPDF,
            activeSentenceSpans: activeSentenceSpans,
            activeWordSpans: activeWordSpans,
            processingChunkSpans: processingChunkSpans,
            bookmarkSpanGroups: bookmarkSpanGroups,
            searchMatchSpans: searchMatchSpans,
            activeSearchMatchSpans: activeSearchMatchSpans,
            showProcessingCue: showProcessingCue,
            paperTone: paperTone,
            autoScrollPaused: autoScrollPaused,
            scrollToActiveTrigger: scrollToActiveTrigger,
            scrollToPageTrigger: scrollToPageTrigger,
            scrollToPageTarget: scrollToPageTarget,
            scrollToSpanTrigger: scrollToSpanTrigger,
            scrollToSpanTarget: scrollToSpanTarget,
            clearSelectionTrigger: clearSelectionTrigger,
            zoomTrigger: zoomCommandTrigger,
            zoomAction: zoomCommandAction,
            onWordClick: onWordClick,
            onManualScroll: {
                if !autoScrollPaused {
                    autoScrollPaused = true
                }
            },
            onPageChanged: onPageChanged,
            onScaleChanged: onScaleChanged,
            onSelectionChanged: onSelectionChanged
        )
        .background(ReaderTheme.background)
        .ignoresSafeArea(.container, edges: .bottom)
        .clipped()
    }
}

// MARK: - AppKit PDFView Bridge

/// Clipping host container for `InteractivePDFView`, `PDFPaperToneOverlayView`, and `PDFHighlightOverlayView`
/// that strictly enforces `clipsToBounds = true` and `layer?.masksToBounds = true` across layout updates.
@MainActor
private final class ClippedPDFContainerView: NSView {
    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        enforceClipping()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        enforceClipping()
    }

    override func layout() {
        super.layout()
        enforceClipping()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        enforceClipping()
    }

    private func enforceClipping() {
        clipsToBounds = true
        wantsLayer = true
        layer?.masksToBounds = true
    }
}

/// Custom `PDFView` subclass that detects single-click word taps (while leaving drag text-selection intact)
/// and reports manual scroll wheel gestures to pause auto-scroll.
@MainActor
private final class InteractivePDFView: PDFView {
    /// Invoked on a short single click on a page; returns `true` if a word hit was matched.
    var onPagePointClick: ((PDFPage, Int, CGPoint) -> Bool)?
    var onUserScrollWheel: (() -> Void)?
    var isProgrammaticScrolling: Bool = false

    private var pendingClickDownPoint: NSPoint?
    private var pendingClickDragged: Bool = false

    override func mouseDown(with event: NSEvent) {
        let downPoint = convert(event.locationInWindow, from: nil)
        let isSingleClick = event.clickCount == 1
        let modifierFlags = event.modifierFlags.intersection([.shift, .command, .option, .control])

        if isSingleClick && modifierFlags.isEmpty {
            pendingClickDownPoint = downPoint
            pendingClickDragged = false
        } else {
            pendingClickDownPoint = nil
            pendingClickDragged = false
        }

        super.mouseDown(with: event)

        // AppKit's `PDFView.mouseDown` often runs its own tracking loop through `.leftMouseUp`.
        // If mouseUp was already consumed inside `super.mouseDown`, resolve the click right now;
        // otherwise `mouseUp(with:)` will resolve it once the mouse button is released.
        if let endEvent = window?.currentEvent, endEvent.type == .leftMouseUp {
            finishClickIfEligible(upEvent: endEvent)
        }
    }

    override func mouseDragged(with event: NSEvent) {
        if let downPoint = pendingClickDownPoint {
            let dragPoint = convert(event.locationInWindow, from: nil)
            if hypot(dragPoint.x - downPoint.x, dragPoint.y - downPoint.y) > 4.0 {
                pendingClickDragged = true
            }
        }
        super.mouseDragged(with: event)
    }

    override func mouseUp(with event: NSEvent) {
        super.mouseUp(with: event)
        finishClickIfEligible(upEvent: event)
    }

    private func finishClickIfEligible(upEvent: NSEvent) {
        guard let downPoint = pendingClickDownPoint else { return }
        let wasDragged = pendingClickDragged
        pendingClickDownPoint = nil
        pendingClickDragged = false

        guard !wasDragged else { return }

        let upPoint = convert(upEvent.locationInWindow, from: nil)
        let dragDistance = hypot(upPoint.x - downPoint.x, upPoint.y - downPoint.y)

        // Preserve native PDFView drag-selection: only trigger click-to-jump on a short click
        // (<= 4 pt movement) with no active drag selection.
        let hasActiveSelection = !(currentSelection?.string?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty ?? true)
        guard dragDistance <= 4.0 && !hasActiveSelection else { return }

        guard let page = page(for: downPoint, nearest: false),
              let document = document else {
            return
        }

        let pageIndex = document.index(for: page)
        guard pageIndex != NSNotFound else { return }

        let pagePoint = convert(downPoint, to: page)
        if onPagePointClick?(page, pageIndex, pagePoint) == true {
            clearSelection()
        }
    }

    override func scrollWheel(with event: NSEvent) {
        if !isProgrammaticScrolling && (abs(event.scrollingDeltaY) > 0.5 || abs(event.scrollingDeltaX) > 0.5) {
            onUserScrollWheel?()
        }
        super.scrollWheel(with: event)
    }
}

@MainActor
private struct PDFKitRepresentableView: NSViewRepresentable {
    let pdfDocument: PDFDocument
    let indexedPDF: IndexedPDFDocument
    let activeSentenceSpans: [PDFWordSpan]
    let activeWordSpans: [PDFWordSpan]
    let processingChunkSpans: [PDFWordSpan]
    let bookmarkSpanGroups: [[PDFWordSpan]]
    let searchMatchSpans: [PDFWordSpan]
    let activeSearchMatchSpans: [PDFWordSpan]
    let showProcessingCue: Bool
    let paperTone: PDFPaperTone
    let autoScrollPaused: Bool
    let scrollToActiveTrigger: Int
    let scrollToPageTrigger: Int
    let scrollToPageTarget: Int?
    let scrollToSpanTrigger: Int
    let scrollToSpanTarget: PDFWordSpan?
    let clearSelectionTrigger: Int
    let zoomTrigger: Int
    let zoomAction: PDFZoomAction?
    let onWordClick: (Int, Int) -> Void
    let onManualScroll: () -> Void
    let onPageChanged: (Int) -> Void
    let onScaleChanged: (Int) -> Void
    let onSelectionChanged: (PDFSelectionPayload?) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            indexedPDF: indexedPDF,
            onWordClick: onWordClick,
            onManualScroll: onManualScroll,
            onPageChanged: onPageChanged,
            onScaleChanged: onScaleChanged,
            onSelectionChanged: onSelectionChanged
        )
    }

    func makeNSView(context: Context) -> NSView {
        let container = ClippedPDFContainerView(frame: .zero)

        let pdfView = InteractivePDFView(frame: container.bounds)
        pdfView.autoresizingMask = [.width, .height]
        pdfView.clipsToBounds = true
        pdfView.wantsLayer = true
        pdfView.layer?.masksToBounds = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.displaysPageBreaks = true
        pdfView.pageBreakMargins = NSEdgeInsets(
            top: ReaderTheme.Spacing.pageV,
            left: ReaderTheme.Spacing.pageH,
            bottom: ReaderTheme.Spacing.pageV + 12,
            right: ReaderTheme.Spacing.pageH
        )
        pdfView.pageShadowsEnabled = true
        pdfView.autoScales = true
        pdfView.backgroundColor = ReaderTheme.AppKitColors.deskBackground
        pdfView.postsFrameChangedNotifications = true
        pdfView.document = pdfDocument

        let paperToneView = PDFPaperToneOverlayView(frame: container.bounds)
        paperToneView.autoresizingMask = [.width, .height]
        paperToneView.clipsToBounds = true
        paperToneView.layer?.masksToBounds = true
        paperToneView.pdfView = pdfView
        paperToneView.paperTone = paperTone

        let overlayView = PDFHighlightOverlayView(frame: container.bounds)
        overlayView.autoresizingMask = [.width, .height]
        overlayView.clipsToBounds = true
        overlayView.layer?.masksToBounds = true
        overlayView.pdfView = pdfView

        container.addSubview(pdfView)
        container.addSubview(paperToneView)
        container.addSubview(overlayView)

        context.coordinator.attach(pdfView: pdfView, paperToneView: paperToneView, overlayView: overlayView)
        return container
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        nsView.clipsToBounds = true
        nsView.layer?.masksToBounds = true

        let coordinator = context.coordinator
        if coordinator.indexedPDF != indexedPDF {
            coordinator.indexedPDF = indexedPDF
            coordinator.clearHitRectCache()
        }
        coordinator.onWordClick = onWordClick
        coordinator.onManualScroll = onManualScroll
        coordinator.onPageChanged = onPageChanged
        coordinator.onScaleChanged = onScaleChanged
        coordinator.onSelectionChanged = onSelectionChanged

        guard let pdfView = coordinator.pdfView,
              let paperToneView = coordinator.paperToneView,
              let overlayView = coordinator.overlayView else { return }

        pdfView.clipsToBounds = true
        pdfView.layer?.masksToBounds = true
        pdfView.backgroundColor = ReaderTheme.AppKitColors.deskBackground

        if pdfView.document !== pdfDocument {
            pdfView.document = pdfDocument
            pdfView.autoScales = true
            coordinator.clearHitRectCache()
            coordinator.reattachScrollObservers()
            coordinator.reportCurrentPage()
            coordinator.reportScalePercentage()
            coordinator.reportCurrentSelection()
        }

        paperToneView.paperTone = paperTone
        overlayView.activeSentenceSpans = activeSentenceSpans
        overlayView.activeWordSpans = activeWordSpans
        overlayView.processingChunkSpans = processingChunkSpans
        overlayView.bookmarkSpanGroups = bookmarkSpanGroups
        overlayView.searchMatchSpans = searchMatchSpans
        overlayView.activeSearchMatchSpans = activeSearchMatchSpans
        overlayView.showProcessingCue = showProcessingCue

        // Clear native PDF text selection if requested (e.g., after acting on the selection pill).
        if clearSelectionTrigger != coordinator.lastHandledClearSelectionTrigger {
            coordinator.lastHandledClearSelectionTrigger = clearSelectionTrigger
            pdfView.clearSelection()
            onSelectionChanged(nil)
        }

        // Apply requested zoom action.
        if zoomTrigger != coordinator.lastHandledZoomTrigger {
            coordinator.lastHandledZoomTrigger = zoomTrigger
            if let zoomAction {
                coordinator.applyZoom(zoomAction)
            }
        }

        // Explicit chapter / page jump from Chapters TOC.
        if scrollToPageTrigger != coordinator.lastHandledPageScrollTrigger {
            coordinator.lastHandledPageScrollTrigger = scrollToPageTrigger
            if let targetPage = scrollToPageTarget {
                coordinator.scrollToPage(index: targetPage)
            }
        }

        // Explicit span jump from Search match or Bookmark card.
        if scrollToSpanTrigger != coordinator.lastHandledSpanScrollTrigger {
            coordinator.lastHandledSpanScrollTrigger = scrollToSpanTrigger
            if let targetSpan = scrollToSpanTarget {
                coordinator.scrollToSpan(targetSpan, forceCenter: true)
            }
        }

        // Scroll active word into the center of the viewport unless manual scrolling paused auto-scroll.
        let forceCenter = scrollToActiveTrigger != coordinator.lastHandledScrollTrigger
        if forceCenter {
            coordinator.lastHandledScrollTrigger = scrollToActiveTrigger
        }

        let targetSpan = activeWordSpans.first ?? activeSentenceSpans.first
        let spanChanged = targetSpan != coordinator.lastScrolledSpan
        if forceCenter || (!autoScrollPaused && spanChanged) {
            if let targetSpan {
                coordinator.scrollToSpan(targetSpan, forceCenter: forceCenter)
                coordinator.lastScrolledSpan = targetSpan
            }
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator {
        var indexedPDF: IndexedPDFDocument
        var onWordClick: (Int, Int) -> Void
        var onManualScroll: () -> Void
        var onPageChanged: (Int) -> Void
        var onScaleChanged: (Int) -> Void
        var onSelectionChanged: (PDFSelectionPayload?) -> Void

        weak var pdfView: InteractivePDFView?
        weak var paperToneView: PDFPaperToneOverlayView?
        weak var overlayView: PDFHighlightOverlayView?

        var lastHandledZoomTrigger: Int = 0
        var lastHandledScrollTrigger: Int = 0
        var lastHandledPageScrollTrigger: Int = 0
        var lastHandledSpanScrollTrigger: Int = 0
        var lastHandledClearSelectionTrigger: Int = 0
        var lastScrolledSpan: PDFWordSpan?

        private var observerTokens: [NSObjectProtocol] = []
        private var clearProgrammaticScrollTask: Task<Void, Never>?
        private var pageHitRectCache: [Int: [PDFWordHitRect]] = [:]

        init(
            indexedPDF: IndexedPDFDocument,
            onWordClick: @escaping (Int, Int) -> Void,
            onManualScroll: @escaping () -> Void,
            onPageChanged: @escaping (Int) -> Void,
            onScaleChanged: @escaping (Int) -> Void,
            onSelectionChanged: @escaping (PDFSelectionPayload?) -> Void
        ) {
            self.indexedPDF = indexedPDF
            self.onWordClick = onWordClick
            self.onManualScroll = onManualScroll
            self.onPageChanged = onPageChanged
            self.onScaleChanged = onScaleChanged
            self.onSelectionChanged = onSelectionChanged
        }

        func clearHitRectCache() {
            pageHitRectCache.removeAll()
        }

        func attach(
            pdfView: InteractivePDFView,
            paperToneView: PDFPaperToneOverlayView,
            overlayView: PDFHighlightOverlayView
        ) {
            self.pdfView = pdfView
            self.paperToneView = paperToneView
            self.overlayView = overlayView

            pdfView.onPagePointClick = { [weak self] page, pageIndex, pagePoint in
                guard let self else { return false }
                let hitRects = self.hitRects(for: page, pageIndex: pageIndex)

                guard let hit = self.indexedPDF.hitTestWord(at: pagePoint, in: hitRects) else {
                    return false
                }

                #if DEBUG
                print("[PDFClickSeek] page=\(pageIndex) chunk=\(hit.chunkIndex) word=\(hit.wordIndex) text=\"\(hit.wordText)\"")
                #endif

                self.onWordClick(hit.chunkIndex, hit.wordIndex)
                return true
            }

            pdfView.onUserScrollWheel = { [weak self] in
                self?.onManualScroll()
            }

            reattachScrollObservers()
            reportCurrentPage()
            reportScalePercentage()
        }

        private func hitRects(for page: PDFPage, pageIndex: Int) -> [PDFWordHitRect] {
            if let cached = pageHitRectCache[pageIndex] {
                return cached
            }
            let built = indexedPDF.buildPageHitRects(for: page, pageIndex: pageIndex)
            pageHitRectCache[pageIndex] = built
            return built
        }

        func reattachScrollObservers() {
            detachObserversOnly()
            guard let pdfView else { return }

            let center = NotificationCenter.default

            let redrawNames: [Notification.Name] = [
                .PDFViewScaleChanged,
                .PDFViewPageChanged,
                .PDFViewVisiblePagesChanged,
                NSView.frameDidChangeNotification
            ]

            for name in redrawNames {
                let token = center.addObserver(forName: name, object: pdfView, queue: .main) { [weak self] _ in
                    Task { @MainActor in
                        self?.paperToneView?.needsDisplay = true
                        self?.overlayView?.needsDisplay = true
                        self?.reportCurrentPage()
                        self?.reportScalePercentage()
                        self?.reportCurrentSelection()
                    }
                }
                observerTokens.append(token)
            }

            let selectionToken = center.addObserver(
                forName: .PDFViewSelectionChanged,
                object: pdfView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.reportCurrentSelection()
                }
            }
            observerTokens.append(selectionToken)

            if let scrollView = findEnclosingScrollView(in: pdfView) {
                let clipView = scrollView.contentView
                clipView.postsBoundsChangedNotifications = true

                let boundsToken = center.addObserver(
                    forName: NSView.boundsDidChangeNotification,
                    object: clipView,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        self?.paperToneView?.needsDisplay = true
                        self?.overlayView?.needsDisplay = true
                        self?.reportCurrentPage()
                        self?.reportCurrentSelection()
                    }
                }
                observerTokens.append(boundsToken)

                let liveScrollToken = center.addObserver(
                    forName: NSScrollView.willStartLiveScrollNotification,
                    object: scrollView,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in
                        guard let self, let pdfView = self.pdfView else { return }
                        if !pdfView.isProgrammaticScrolling {
                            self.onManualScroll()
                        }
                    }
                }
                observerTokens.append(liveScrollToken)
            }
        }

        func detach() {
            clearProgrammaticScrollTask?.cancel()
            clearProgrammaticScrollTask = nil
            detachObserversOnly()
        }

        func applyZoom(_ action: PDFZoomAction) {
            guard let pdfView else { return }
            switch action {
            case .zoomIn:
                pdfView.autoScales = false
                pdfView.scaleFactor = min(pdfView.maxScaleFactor, pdfView.scaleFactor * 1.15)
            case .zoomOut:
                pdfView.autoScales = false
                pdfView.scaleFactor = max(pdfView.minScaleFactor, pdfView.scaleFactor / 1.15)
            case .fitWidth:
                pdfView.autoScales = true
            }
            paperToneView?.needsDisplay = true
            overlayView?.needsDisplay = true
            reportScalePercentage()
            reportCurrentSelection()
        }

        func scrollToPage(index pageIndex: Int) {
            guard let pdfView,
                  let document = pdfView.document,
                  pageIndex >= 0,
                  pageIndex < document.pageCount,
                  let page = document.page(at: pageIndex) else {
                return
            }

            pdfView.isProgrammaticScrolling = true
            let pageBounds = page.bounds(for: .cropBox)
            let topDestination = PDFDestination(page: page, at: CGPoint(x: pageBounds.minX, y: pageBounds.maxY))
            pdfView.go(to: topDestination)
            paperToneView?.needsDisplay = true
            overlayView?.needsDisplay = true
            reportCurrentPage()

            clearProgrammaticScrollTask?.cancel()
            clearProgrammaticScrollTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(320))
                guard !Task.isCancelled else { return }
                self?.pdfView?.isProgrammaticScrolling = false
            }
        }

        func reportCurrentSelection() {
            guard let pdfView,
                  let document = pdfView.document,
                  let selection = pdfView.currentSelection,
                  let rawSelected = selection.string?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawSelected.isEmpty,
                  let page = selection.pages.first else {
                onSelectionChanged(nil)
                return
            }

            let pageIndex = document.index(for: page)
            guard pageIndex != NSNotFound else {
                onSelectionChanged(nil)
                return
            }

            let pageRect = selection.bounds(for: page)
            guard !pageRect.isEmpty else {
                onSelectionChanged(nil)
                return
            }

            // Convert AppKit bottom-left view coordinates to SwiftUI top-left container coordinates.
            let rectInPDFView = pdfView.convert(pageRect, from: page)
            let containerHeight = pdfView.bounds.height
            let anchorX = max(170, min(pdfView.bounds.width - 170, rectInPDFView.midX))
            let topEdgeInSwiftUI = containerHeight - rectInPDFView.maxY
            let anchorY = max(28, min(containerHeight - 100, topEdgeInSwiftUI - 24))

            // Resolve chunk & word range using hit rects on the page (handles both single-word and multi-word drags).
            let rects = hitRects(for: page, pageIndex: pageIndex)
            let overlapping = rects.filter { $0.rect.intersects(pageRect.insetBy(dx: -2, dy: -2)) }
            let resolvedChunkIndex: Int
            let resolvedStartWord: Int
            let resolvedEndWord: Int

            if let firstHit = overlapping.first {
                resolvedChunkIndex = firstHit.chunkIndex
                let sameChunk = overlapping.filter { $0.chunkIndex == resolvedChunkIndex }
                resolvedStartWord = sameChunk.map(\.wordIndex).min() ?? firstHit.wordIndex
                resolvedEndWord = sameChunk.map(\.wordIndex).max() ?? firstHit.wordIndex
            } else if let fallbackHit = indexedPDF.hitTestWord(
                at: CGPoint(x: pageRect.midX, y: pageRect.midY),
                in: rects
            ) {
                resolvedChunkIndex = fallbackHit.chunkIndex
                resolvedStartWord = fallbackHit.wordIndex
                resolvedEndWord = fallbackHit.wordIndex
            } else if let firstOnPage = indexedPDF.chunks.firstIndex(where: { $0.pdfSpans.contains { $0.pageIndex == pageIndex } }) {
                resolvedChunkIndex = firstOnPage
                resolvedStartWord = 0
                resolvedEndWord = max(0, indexedPDF.chunks[firstOnPage].words.count - 1)
            } else {
                onSelectionChanged(nil)
                return
            }

            let cleanedText = rawSelected
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")

            onSelectionChanged(
                PDFSelectionPayload(
                    selectedText: cleanedText,
                    chunkIndex: resolvedChunkIndex,
                    startWordIndex: resolvedStartWord,
                    endWordIndex: resolvedEndWord,
                    pageIndex: pageIndex,
                    anchorPoint: CGPoint(x: anchorX, y: anchorY)
                )
            )
        }

        func reportCurrentPage() {
            guard let pdfView,
                  let document = pdfView.document,
                  let currentPage = pdfView.currentPage else { return }
            let idx = document.index(for: currentPage)
            if idx != NSNotFound {
                onPageChanged(idx + 1)
            }
        }

        func reportScalePercentage() {
            guard let pdfView else { return }
            let pct = max(25, min(500, Int((pdfView.scaleFactor * 100).rounded())))
            onScaleChanged(pct)
        }

        func scrollToSpan(_ span: PDFWordSpan, forceCenter: Bool) {
            guard let pdfView,
                  let document = pdfView.document,
                  let page = document.page(at: span.pageIndex),
                  let scrollView = findEnclosingScrollView(in: pdfView),
                  let documentView = scrollView.documentView else {
                return
            }

            let pageRect: CGRect
            if let ocrRect = span.ocrPageRect?.cgRect, !ocrRect.isEmpty {
                pageRect = ocrRect
            } else if let selection = page.selection(for: span.utf16Range) {
                pageRect = selection.bounds(for: page)
            } else {
                return
            }

            let clipView = scrollView.contentView
            guard !pageRect.isEmpty else { return }

            let rectInPDFView = pdfView.convert(pageRect, from: page)
            let rectInDocView = pdfView.convert(rectInPDFView, to: documentView)
            let visibleRect = clipView.documentVisibleRect

            // Keep active line smoothly centered: only scroll when leaving the central 36% comfort band
            // (or immediately when the user clicks "Return to playback").
            let comfortInset = visibleRect.height * 0.32
            let comfortBand = NSRect(
                x: visibleRect.minX,
                y: visibleRect.minY + comfortInset,
                width: visibleRect.width,
                height: max(20, visibleRect.height - comfortInset * 2)
            )
            if !forceCenter && comfortBand.contains(NSPoint(x: visibleRect.midX, y: rectInDocView.midY)) {
                return
            }

            let desiredY = rectInDocView.midY - (visibleRect.height * 0.5)
            let maxY = max(0, documentView.bounds.height - visibleRect.height)
            let clampedY = max(0, min(desiredY, maxY))
            let targetOrigin = NSPoint(x: visibleRect.origin.x, y: clampedY)

            pdfView.isProgrammaticScrolling = true
            NSAnimationContext.runAnimationGroup { context in
                context.duration = forceCenter ? 0.25 : 0.22
                context.allowsImplicitAnimation = true
                clipView.animator().setBoundsOrigin(targetOrigin)
            }
            scrollView.reflectScrolledClipView(clipView)
            paperToneView?.needsDisplay = true
            overlayView?.needsDisplay = true

            clearProgrammaticScrollTask?.cancel()
            clearProgrammaticScrollTask = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(320))
                guard !Task.isCancelled else { return }
                self?.pdfView?.isProgrammaticScrolling = false
            }
        }

        private func detachObserversOnly() {
            let center = NotificationCenter.default
            for token in observerTokens {
                center.removeObserver(token)
            }
            observerTokens.removeAll()
        }

        private func findEnclosingScrollView(in pdfView: PDFView) -> NSScrollView? {
            if let direct = pdfView.subviews.first(where: { $0 is NSScrollView }) as? NSScrollView {
                return direct
            }
            for subview in pdfView.subviews {
                if let nested = subview.subviews.first(where: { $0 is NSScrollView }) as? NSScrollView {
                    return nested
                }
            }
            return nil
        }
    }
}
