import AppKit
import PDFKit

/// Transparent, non-destructive AppKit overlay positioned over `PDFView` that renders:
/// 1. A subtle neutral tint + dotted underline on the upcoming chunk currently `synthesizing` (toggleable)
/// 2. Soft sage washes + left-margin ribbon marks for saved bookmarks
/// 3. Butter-gold fills for all in-document search matches + bordered bright gold for the active match
/// 4. A soft translucent slate-blue highlight across all lines of the active sentence
/// 5. A crisp, brighter apricot-amber rounded pill highlight around the active spoken word
///
/// Never mutates `PDFDocument` or adds `PDFAnnotation` objects.
@MainActor
final class PDFHighlightOverlayView: NSView {
    weak var pdfView: PDFView?

    var activeSentenceSpans: [PDFWordSpan] = [] {
        didSet {
            if activeSentenceSpans != oldValue {
                needsDisplay = true
            }
        }
    }

    var activeWordSpans: [PDFWordSpan] = [] {
        didSet {
            if activeWordSpans != oldValue {
                needsDisplay = true
            }
        }
    }

    var processingChunkSpans: [PDFWordSpan] = [] {
        didSet {
            if processingChunkSpans != oldValue {
                needsDisplay = true
            }
        }
    }

    var showProcessingCue: Bool = true {
        didSet {
            if showProcessingCue != oldValue {
                needsDisplay = true
            }
        }
    }

    /// One `[PDFWordSpan]` group per saved bookmark so each bookmark gets its own sage wash
    /// and a crisp left-margin ribbon icon beside its first line.
    var bookmarkSpanGroups: [[PDFWordSpan]] = [] {
        didSet {
            if bookmarkSpanGroups != oldValue {
                needsDisplay = true
            }
        }
    }

    /// All in-document search matches on PDF pages (butter-gold wash).
    var searchMatchSpans: [PDFWordSpan] = [] {
        didSet {
            if searchMatchSpans != oldValue {
                needsDisplay = true
            }
        }
    }

    /// Currently focused search match (stronger butter-gold fill + bronze border).
    var activeSearchMatchSpans: [PDFWordSpan] = [] {
        didSet {
            if activeSearchMatchSpans != oldValue {
                needsDisplay = true
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureLayer()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureLayer()
    }

    private func configureLayer() {
        clipsToBounds = true
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    /// Pass all pointer and scroll events straight through to the underlying `PDFView`.
    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override var isOpaque: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        guard let pdfView, let document = pdfView.document else { return }
        guard let context = NSGraphicsContext.current?.cgContext else { return }

        let visiblePageIndices = Set(pdfView.visiblePages.map { document.index(for: $0) })
        guard !visiblePageIndices.isEmpty else { return }

        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: bounds)

        // 1. Subtle lookahead / processing chunk indicator (optional, toggleable).
        if showProcessingCue, !processingChunkSpans.isEmpty {
            let rects = resolvedOverlayRects(
                for: processingChunkSpans,
                in: pdfView,
                document: document,
                visiblePageIndices: visiblePageIndices,
                coalesceAdjacentWordsOnLine: true
            )
            drawProcessingCue(rects: rects, in: context)
        }

        // 2. Saved bookmarks (sage highlight wash + left-margin ribbon icon).
        if !bookmarkSpanGroups.isEmpty {
            for group in bookmarkSpanGroups {
                guard !group.isEmpty else { continue }
                let rects = resolvedOverlayRects(
                    for: group,
                    in: pdfView,
                    document: document,
                    visiblePageIndices: visiblePageIndices,
                    coalesceAdjacentWordsOnLine: true
                )
                guard !rects.isEmpty else { continue }
                drawBookmarkHighlight(rects: rects, in: context)
            }
        }

        // 3. In-document search matches (butter-gold fill).
        if !searchMatchSpans.isEmpty {
            let rects = resolvedOverlayRects(
                for: searchMatchSpans,
                in: pdfView,
                document: document,
                visiblePageIndices: visiblePageIndices,
                coalesceAdjacentWordsOnLine: false
            )
            drawSearchMatchHighlights(rects: rects, isActive: false, in: context)
        }

        // 4. Active sentence soft translucent slate-blue fill.
        if !activeSentenceSpans.isEmpty {
            let rects = resolvedOverlayRects(
                for: activeSentenceSpans,
                in: pdfView,
                document: document,
                visiblePageIndices: visiblePageIndices,
                coalesceAdjacentWordsOnLine: true
            )
            drawSentenceHighlight(rects: rects, in: context)
        }

        // 5. Currently focused search match (stronger butter-gold + bronze border).
        if !activeSearchMatchSpans.isEmpty {
            let rects = resolvedOverlayRects(
                for: activeSearchMatchSpans,
                in: pdfView,
                document: document,
                visiblePageIndices: visiblePageIndices,
                coalesceAdjacentWordsOnLine: false
            )
            drawSearchMatchHighlights(rects: rects, isActive: true, in: context)
        }

        // 6. Active word crisp apricot-amber rounded pill highlight (always topmost).
        if !activeWordSpans.isEmpty {
            let rects = resolvedOverlayRects(
                for: activeWordSpans,
                in: pdfView,
                document: document,
                visiblePageIndices: visiblePageIndices,
                coalesceAdjacentWordsOnLine: false
            )
            drawWordHighlight(rects: rects, in: context)
        }
    }

    // MARK: - Coordinate Conversion & Line Coalescing

    private func resolvedOverlayRects(
        for spans: [PDFWordSpan],
        in pdfView: PDFView,
        document: PDFDocument,
        visiblePageIndices: Set<Int>,
        coalesceAdjacentWordsOnLine: Bool
    ) -> [CGRect] {
        var spansByPage: [Int: [PDFWordSpan]] = [:]
        for span in spans where visiblePageIndices.contains(span.pageIndex) {
            spansByPage[span.pageIndex, default: []].append(span)
        }

        var result: [CGRect] = []
        for (pageIndex, pageSpans) in spansByPage {
            guard let page = document.page(at: pageIndex) else { continue }
            var pageViewRects: [CGRect] = []

            for span in pageSpans {
                // Apple Vision OCR spans carry explicit 72-dpi PDF page-space rects directly.
                if let ocrRect = span.ocrPageRect?.cgRect,
                   !ocrRect.isEmpty && ocrRect.width > 0.5 && ocrRect.height > 0.5 {
                    let converted = pdfView.convert(ocrRect, from: page)
                    pageViewRects.append(convert(converted, from: pdfView))
                    continue
                }

                guard let selection = page.selection(for: span.utf16Range) else { continue }
                let lineSelections = selection.selectionsByLine()
                if lineSelections.isEmpty {
                    let raw = selection.bounds(for: page)
                    if !raw.isEmpty && raw.width > 0.5 && raw.height > 0.5 {
                        let converted = pdfView.convert(raw, from: page)
                        pageViewRects.append(convert(converted, from: pdfView))
                    }
                } else {
                    for lineSelection in lineSelections {
                        let raw = lineSelection.bounds(for: page)
                        guard !raw.isEmpty && raw.width > 0.5 && raw.height > 0.5 else { continue }
                        let converted = pdfView.convert(raw, from: page)
                        pageViewRects.append(convert(converted, from: pdfView))
                    }
                }
            }

            if coalesceAdjacentWordsOnLine {
                result.append(contentsOf: Self.coalesceLineRects(pageViewRects))
            } else {
                result.append(contentsOf: pageViewRects)
            }
        }

        return result
    }

    /// Merges adjacent word rects that share the same visual line without bridging across
    /// multi-column gutters.
    private static func coalesceLineRects(_ rects: [CGRect]) -> [CGRect] {
        guard rects.count > 1 else { return rects }

        // Sort top-to-bottom (higher midY first in AppKit non-flipped coordinates), then left-to-right.
        let sorted = rects.sorted { lhs, rhs in
            let lineTolerance = max(lhs.height, rhs.height) * 0.45
            if abs(lhs.midY - rhs.midY) > lineTolerance {
                return lhs.midY > rhs.midY
            }
            return lhs.minX < rhs.minX
        }

        var merged: [CGRect] = []
        for rect in sorted {
            guard let last = merged.last else {
                merged.append(rect)
                continue
            }

            let lineTolerance = max(last.height, rect.height) * 0.5
            let sameLine = abs(last.midY - rect.midY) <= lineTolerance
            let horizontalGap = rect.minX - last.maxX
            // Avoid joining across wide multi-column gaps while seamlessly bridging normal spaces.
            let maxWordGap = max(last.height, rect.height) * 1.35

            if sameLine && horizontalGap >= -4 && horizontalGap <= maxWordGap {
                merged[merged.count - 1] = last.union(rect)
            } else {
                merged.append(rect)
            }
        }
        return merged
    }

    // MARK: - Drawing

    private func drawProcessingCue(rects: [CGRect], in context: CGContext) {
        let fillColor = ReaderTheme.AppKitColors.pdfLookaheadFill.cgColor
        let strokeColor = ReaderTheme.AppKitColors.pdfLookaheadDash.cgColor

        context.saveGState()
        for rect in rects {
            let expanded = rect.insetBy(dx: -2, dy: -1)
            let radius = min(4, expanded.height * 0.25)
            let path = CGPath(roundedRect: expanded, cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.setFillColor(fillColor)
            context.addPath(path)
            context.fillPath()

            // Subtle slate-blue dotted underline along the baseline.
            context.setStrokeColor(strokeColor)
            context.setLineWidth(1.5)
            context.setLineDash(phase: 0, lengths: [2.5, 2.5])
            context.move(to: CGPoint(x: expanded.minX + 2, y: expanded.minY + 0.5))
            context.addLine(to: CGPoint(x: expanded.maxX - 2, y: expanded.minY + 0.5))
            context.strokePath()
        }
        context.restoreGState()
    }

    private func drawSentenceHighlight(rects: [CGRect], in context: CGContext) {
        let fillColor = ReaderTheme.AppKitColors.pdfSentenceWash.cgColor
        context.saveGState()
        context.setFillColor(fillColor)
        for rect in rects {
            let expanded = rect.insetBy(dx: -2.5, dy: -1.5)
            let radius = min(5, expanded.height * 0.3)
            let path = CGPath(roundedRect: expanded, cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.addPath(path)
            context.fillPath()
        }
        context.restoreGState()
    }

    private func drawWordHighlight(rects: [CGRect], in context: CGContext) {
        let fillColor = ReaderTheme.AppKitColors.pdfWordPillFill.cgColor
        let borderColor = ReaderTheme.AppKitColors.pdfWordPillBorder.cgColor
        context.saveGState()
        for rect in rects {
            let expanded = rect.insetBy(dx: -3.0, dy: -1.5)
            let radius = min(4, expanded.height * 0.3)
            let path = CGPath(roundedRect: expanded, cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.setFillColor(fillColor)
            context.addPath(path)
            context.fillPath()

            context.setStrokeColor(borderColor)
            context.setLineWidth(0.75)
            context.addPath(path)
            context.strokePath()
        }
        context.restoreGState()
    }

    private func drawBookmarkHighlight(rects: [CGRect], in context: CGContext) {
        let washColor = ReaderTheme.AppKitColors.pdfBookmarkWash.cgColor
        let ribbonColor = ReaderTheme.AppKitColors.pdfBookmarkRibbon.cgColor

        context.saveGState()
        context.setFillColor(washColor)
        for rect in rects {
            let expanded = rect.insetBy(dx: -2.5, dy: -1.5)
            let radius = min(5, expanded.height * 0.3)
            let path = CGPath(roundedRect: expanded, cornerWidth: radius, cornerHeight: radius, transform: nil)
            context.addPath(path)
            context.fillPath()
        }

        // Draw a crisp sage ribbon bookmark icon in the left margin beside the top-most line.
        if let firstLine = rects.max(by: { $0.midY < $1.midY }) {
            let ribbonWidth: CGFloat = 8.5
            let ribbonHeight: CGFloat = 12.0
            let ribbonX = firstLine.minX - ribbonWidth - 8.0
            let ribbonY = firstLine.midY - (ribbonHeight * 0.5)
            let notchDepth: CGFloat = 3.2

            let ribbonPath = CGMutablePath()
            ribbonPath.move(to: CGPoint(x: ribbonX, y: ribbonY + ribbonHeight))
            ribbonPath.addLine(to: CGPoint(x: ribbonX + ribbonWidth, y: ribbonY + ribbonHeight))
            ribbonPath.addLine(to: CGPoint(x: ribbonX + ribbonWidth, y: ribbonY))
            ribbonPath.addLine(to: CGPoint(x: ribbonX + ribbonWidth * 0.5, y: ribbonY + notchDepth))
            ribbonPath.addLine(to: CGPoint(x: ribbonX, y: ribbonY))
            ribbonPath.closeSubpath()

            context.setFillColor(ribbonColor)
            context.addPath(ribbonPath)
            context.fillPath()
        }
        context.restoreGState()
    }

    private func drawSearchMatchHighlights(rects: [CGRect], isActive: Bool, in context: CGContext) {
        let fillColor = (isActive
            ? ReaderTheme.AppKitColors.pdfSearchMatchActiveFill
            : ReaderTheme.AppKitColors.pdfSearchMatchFill).cgColor
        let borderColor = ReaderTheme.AppKitColors.pdfSearchMatchActiveBorder.cgColor

        context.saveGState()
        for rect in rects {
            let expanded = rect.insetBy(dx: isActive ? -2.5 : -1.5, dy: -1.0)
            let radius = min(3.5, expanded.height * 0.28)
            let path = CGPath(roundedRect: expanded, cornerWidth: radius, cornerHeight: radius, transform: nil)

            context.setFillColor(fillColor)
            context.addPath(path)
            context.fillPath()

            if isActive {
                context.setStrokeColor(borderColor)
                context.setLineWidth(1.1)
                context.addPath(path)
                context.strokePath()
            }
        }
        context.restoreGState()
    }
}

/// Non-destructive, strictly bounded paper-tone tint overlay positioned between `PDFView`
/// and `PDFHighlightOverlayView` that applies an optional Warm Sepia (`#EFE5CF`) or Dimmed (`#D8D4CC`)
/// tint strictly to visible PDF page rects inside the clipped viewport while leaving the surrounding
/// warm desk, scrollbars, sidebar, and top toolbar untouched and passing all pointer events through.
@MainActor
final class PDFPaperToneOverlayView: NSView {
    weak var pdfView: PDFView?

    var paperTone: PDFPaperTone = .original {
        didSet {
            if paperTone != oldValue {
                isHidden = (paperTone == .original)
                needsDisplay = true
            }
        }
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        configureLayer()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        configureLayer()
    }

    private func configureLayer() {
        clipsToBounds = true
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.clear.cgColor
        // Avoid `CALayer.compositingFilter = CIFilter(...)`: on macOS Retina + SwiftUI hosting
        // views, Core Image layer compositing filters can mis-scale and bleed past container bounds.
        layer?.compositingFilter = nil
        isHidden = (paperTone == .original)
    }

    override func layout() {
        super.layout()
        clipsToBounds = true
        layer?.masksToBounds = true
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override var isOpaque: Bool { false }

    /// Intersects candidate PDF page rects (in overlay coordinates) with `viewportBounds` so tinted
    /// fills never widen past page bounds or overflow above/below/outside the clipped reader pane.
    static func clippedPageRects(_ pageRects: [CGRect], to viewportBounds: CGRect) -> [CGRect] {
        guard !viewportBounds.isNull, !viewportBounds.isEmpty else { return [] }
        return pageRects.compactMap { rect in
            guard !rect.isNull, !rect.isEmpty else { return nil }
            let clipped = rect.intersection(viewportBounds)
            guard !clipped.isNull, !clipped.isEmpty else { return nil }
            return clipped
        }
    }

    private func visibleViewportClipRect(for pdfView: PDFView) -> CGRect {
        let baseBounds = bounds
        guard !baseBounds.isEmpty else { return .zero }

        // Restrict drawing to the PDF scroll view's content clip view when present so classic
        // scrollbars stay untinted and nothing ever extends outside the PDF viewport.
        if let scrollView = Self.findEnclosingScrollView(in: pdfView) {
            let clipRectInSelf = convert(scrollView.contentView.bounds, from: scrollView.contentView)
            let intersected = baseBounds.intersection(clipRectInSelf)
            if !intersected.isNull && !intersected.isEmpty {
                return intersected
            }
        }
        return baseBounds
    }

    private static func findEnclosingScrollView(in pdfView: PDFView) -> NSScrollView? {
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

    override func draw(_ dirtyRect: NSRect) {
        guard let tintColor = paperTone.overlayTintNSColor,
              let pdfView,
              let context = NSGraphicsContext.current?.cgContext else {
            return
        }

        let visiblePages = pdfView.visiblePages
        guard !visiblePages.isEmpty else { return }

        let viewportClip = visibleViewportClipRect(for: pdfView)
        guard !viewportClip.isEmpty else { return }

        let pageRects: [CGRect] = visiblePages.compactMap { page in
            let pageBounds = page.bounds(for: pdfView.displayBox)
            guard !pageBounds.isEmpty else { return nil }
            let rectInPDFView = pdfView.convert(pageBounds, from: page)
            return convert(rectInPDFView, from: pdfView)
        }
        let clippedRects = Self.clippedPageRects(pageRects, to: viewportClip)
        guard !clippedRects.isEmpty else { return }

        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: viewportClip)
        context.setFillColor(tintColor.cgColor)
        for rect in clippedRects {
            context.fill(rect)
        }
    }
}
