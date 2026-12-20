import CoreGraphics
import Foundation
import Vision

/// Recognition language preference for on-device Apple Vision OCR.
enum OCRLanguageOption: String, CaseIterable, Identifiable, Sendable, Codable, Hashable {
    case auto = "Auto"
    case english = "EN"
    case german = "DE"

    var id: String { rawValue }

    var menuLabel: String {
        switch self {
        case .auto: "Auto (EN/DE)"
        case .english: "English"
        case .german: "German"
        }
    }

    var shortBadgeLabel: String {
        switch self {
        case .auto: "Auto EN/DE"
        case .english: "English"
        case .german: "German"
        }
    }

    /// Ordered BCP-47 language identifiers passed to `VNRecognizeTextRequest.recognitionLanguages`.
    func recognitionLanguages(documentHint: TextLanguage = .english) -> [String] {
        switch self {
        case .auto:
            return documentHint == .german ? ["de-DE", "en-US"] : ["en-US", "de-DE"]
        case .english:
            return ["en-US"]
        case .german:
            return ["de-DE"]
        }
    }
}

/// Active text layer used for TTS playback, highlighting, search, and click-to-seek on a PDF.
enum OCRTextLayerSource: String, CaseIterable, Identifiable, Sendable, Hashable {
    case visionOCR = "Vision OCR"
    case originalPDF = "Original PDF"

    var id: String { rawValue }
}

/// A single recognized word token with its exact 72-dpi PDF page-space bounding rectangle.
struct OCRWordBox: Sendable, Equatable, Hashable, Codable {
    let text: String
    let pageRect: CodableRect
}

/// A recognized visual line of text on a PDF page, preserving per-word page-space rectangles.
struct OCRLine: Sendable, Equatable, Hashable, Codable {
    let text: String
    let words: [OCRWordBox]
    let boundingBox: CodableRect
}

/// Cached Vision OCR recognition result for a single 0-based PDF page.
struct OCRPageResult: Sendable, Equatable, Hashable, Codable {
    let pageIndex: Int
    let text: String
    let lines: [OCRLine]
    let averageConfidence: Float
    let recognizedAt: Date

    init(
        pageIndex: Int,
        text: String,
        lines: [OCRLine],
        averageConfidence: Float,
        recognizedAt: Date = Date()
    ) {
        self.pageIndex = pageIndex
        self.text = text
        self.lines = lines
        self.averageConfidence = averageConfidence
        self.recognizedAt = recognizedAt
    }
}

/// Sidecar JSON document persisted in `~/Library/Application Support/<AppName>/OCR/`.
struct OCRDocumentCache: Sendable, Equatable, Codable {
    static let currentSchemaVersion = 1

    let schemaVersion: Int
    var languageOptionRaw: String
    var pages: [Int: OCRPageResult]
    var updatedAt: Date

    init(
        schemaVersion: Int = OCRDocumentCache.currentSchemaVersion,
        languageOptionRaw: String = OCRLanguageOption.auto.rawValue,
        pages: [Int: OCRPageResult] = [:],
        updatedAt: Date = Date()
    ) {
        self.schemaVersion = schemaVersion
        self.languageOptionRaw = languageOptionRaw
        self.pages = pages
        self.updatedAt = updatedAt
    }
}

/// Errors emitted while rasterizing PDF pages or running on-device Apple Vision OCR.
enum VisionOCRError: Error, LocalizedError, Sendable {
    case cannotOpenPDF
    case invalidPageIndex(Int)
    case pageRenderFailed(Int)
    case recognitionFailed(String)

    var errorDescription: String? {
        switch self {
        case .cannotOpenPDF:
            return "Could not open the PDF for on-device Vision OCR."
        case .invalidPageIndex(let idx):
            return "Page \(idx + 1) could not be found in the PDF."
        case .pageRenderFailed(let idx):
            return "Could not render page \(idx + 1) for Vision OCR."
        case .recognitionFailed(let detail):
            return "Apple Vision OCR failed: \(detail)"
        }
    }
}

/// Pure geometric conversion from Vision normalized bounding boxes (`[0, 1] × [0, 1]`,
/// bottom-left origin on the upright rendered page image) back to unrotated 72-dpi PDF
/// page coordinates, accounting for `.cropBox` / `.mediaBox` origin and `page.rotation`.
enum VisionOCRCoordinateMapper {
    /// Normalizes any PDF rotation angle into `{0, 90, 180, 270}` clockwise degrees.
    static func normalizedRotation(_ rawRotation: Int) -> Int {
        let mod = ((rawRotation % 360) + 360) % 360
        switch mod {
        case 90, 180, 270: return mod
        default: return 0
        }
    }

    /// Maps a Vision bottom-left normalized bounding rect (`u, v` in `0...1` on the upright page)
    /// into unrotated 72-dpi PDF page coordinates inside `cropBox`.
    static func pdfPageRect(
        fromVisionNormalizedRect visionRect: CGRect,
        cropBox: CGRect,
        rotation: Int
    ) -> CGRect {
        let minU = max(0, min(1, visionRect.minX))
        let maxU = max(minU, min(1, visionRect.maxX))
        let minV = max(0, min(1, visionRect.minY))
        let maxV = max(minV, min(1, visionRect.maxY))

        let ox = cropBox.origin.x
        let oy = cropBox.origin.y
        let width = cropBox.size.width
        let height = cropBox.size.height

        func mapPoint(u: CGFloat, v: CGFloat) -> CGPoint {
            switch normalizedRotation(rotation) {
            case 90:
                // Page rotated 90° CW to appear upright:
                // upright u (left->right) maps to unrotated y (bottom->top),
                // upright v (bottom->top) maps to unrotated x (right->left).
                return CGPoint(
                    x: ox + (1.0 - v) * width,
                    y: oy + u * height
                )
            case 180:
                return CGPoint(
                    x: ox + (1.0 - u) * width,
                    y: oy + (1.0 - v) * height
                )
            case 270:
                // Page rotated 270° CW (90° CCW) to appear upright:
                // upright u (left->right) maps to unrotated y (top->bottom),
                // upright v (bottom->top) maps to unrotated x (left->right).
                return CGPoint(
                    x: ox + v * width,
                    y: oy + (1.0 - u) * height
                )
            default:
                return CGPoint(
                    x: ox + u * width,
                    y: oy + v * height
                )
            }
        }

        let corners = [
            mapPoint(u: minU, v: minV),
            mapPoint(u: maxU, v: minV),
            mapPoint(u: minU, v: maxV),
            mapPoint(u: maxU, v: maxV)
        ]

        let xs = corners.map(\.x)
        let ys = corners.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(),
              let minY = ys.min(), let maxY = ys.max() else {
            return .zero
        }

        return CGRect(
            x: minX,
            y: minY,
            width: max(0, maxX - minX),
            height: max(0, maxY - minY)
        )
    }

    /// Returns the upright display dimensions (in points) for a PDF page after applying `rotation`.
    static func uprightPageSize(cropBox: CGRect, rotation: Int) -> CGSize {
        switch normalizedRotation(rotation) {
        case 90, 270:
            return CGSize(width: cropBox.height, height: cropBox.width)
        default:
            return CGSize(width: cropBox.width, height: cropBox.height)
        }
    }
}

/// Heuristics distinguishing image-only/scanned PDFs and broken/split embedded text layers
/// from clean digital PDF text layers.
enum OCRTextQualityHeuristic {
    /// Minimum alphanumeric characters for a page to be considered to have a selectable text layer.
    static let minimumAlphanumericPerPage = 20

    /// Returns `true` when a PDF page contains no meaningful embedded selectable text.
    static func isLikelyScannedPage(_ pageText: String) -> Bool {
        let alnumCount = pageText.unicodeScalars.reduce(into: 0) { count, scalar in
            if CharacterSet.alphanumerics.contains(scalar) {
                count += 1
            }
        }
        return alnumCount < minimumAlphanumericPerPage
    }

    /// Returns `true` when the entire PDF appears to be scanned / image-only.
    static func isLikelyScannedDocument(_ pageStrings: [String]) -> Bool {
        guard !pageStrings.isEmpty else { return false }
        var totalAlnum = 0
        for pageText in pageStrings {
            for scalar in pageText.unicodeScalars where CharacterSet.alphanumerics.contains(scalar) {
                totalAlnum += 1
            }
        }
        if totalAlnum < minimumAlphanumericPerPage {
            return true
        }
        let averagePerPage = Double(totalAlnum) / Double(pageStrings.count)
        return averagePerPage < 15.0
    }

    /// Returns `true` when an embedded PDF text layer looks severely fragmented
    /// (e.g., letter-by-letter spacing `"T h e   q u i c k"` or corrupted glyph encoding `\u{FFFD}`).
    static func isLikelyBrokenTextLayer(_ pageText: String) -> Bool {
        let trimmed = pageText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }

        var nonWhitespaceCount = 0
        var corruptedGlyphCount = 0
        var alnumCount = 0

        for scalar in trimmed.unicodeScalars {
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                continue
            }
            nonWhitespaceCount += 1
            if CharacterSet.alphanumerics.contains(scalar) {
                alnumCount += 1
            }
            // Unicode replacement character or Private Use Area garbled CID glyphs.
            if scalar.value == 0xFFFD || (scalar.value >= 0xE000 && scalar.value <= 0xF8FF) {
                corruptedGlyphCount += 1
            }
        }

        guard alnumCount >= 25, nonWhitespaceCount > 0 else { return false }

        let corruptedRatio = Double(corruptedGlyphCount) / Double(nonWhitespaceCount)
        if corruptedRatio > 0.08 {
            return true
        }

        let rawTokens = trimmed.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        let letterTokens = rawTokens.compactMap { token -> Int? in
            let letters = token.unicodeScalars.filter { CharacterSet.letters.contains($0) }
            return letters.isEmpty ? nil : letters.count
        }
        guard letterTokens.count >= 12 else { return false }

        let singleLetterCount = letterTokens.filter { $0 == 1 }.count
        let singleLetterRatio = Double(singleLetterCount) / Double(letterTokens.count)
        if singleLetterRatio > 0.42 {
            return true
        }

        let avgLetterLength = Double(letterTokens.reduce(0, +)) / Double(letterTokens.count)
        if letterTokens.count >= 20 && avgLetterLength < 2.1 {
            return true
        }

        return false
    }
}

/// Manages JSON sidecar cache files in `~/Library/Application Support/<AppName>/OCR/`.
struct OCRSidecarStore: Sendable {
    let ocrDirectory: URL

    init(ocrDirectory: URL? = nil) {
        if let ocrDirectory {
            self.ocrDirectory = ocrDirectory
        } else {
            let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? FileManager.default.temporaryDirectory
            let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Quarto"
            self.ocrDirectory = appSupport
                .appendingPathComponent(appName, isDirectory: true)
                .appendingPathComponent("OCR", isDirectory: true)
        }
    }

    func sidecarURL(forPDFRelativeFilename pdfRelativeFilename: String) -> URL {
        let stem = (pdfRelativeFilename as NSString).deletingPathExtension
        let safeStem = stem.isEmpty ? pdfRelativeFilename : stem
        return ocrDirectory.appendingPathComponent("\(safeStem).ocr.json", isDirectory: false)
    }

    func loadCache(forPDFRelativeFilename pdfRelativeFilename: String) -> OCRDocumentCache? {
        let url = sidecarURL(forPDFRelativeFilename: pdfRelativeFilename)
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url) else {
            return nil
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let cache = try? decoder.decode(OCRDocumentCache.self, from: data),
              cache.schemaVersion == OCRDocumentCache.currentSchemaVersion else {
            return nil
        }
        return cache
    }

    func saveCache(_ cache: OCRDocumentCache, forPDFRelativeFilename pdfRelativeFilename: String) throws {
        try FileManager.default.createDirectory(at: ocrDirectory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(cache)
        let url = sidecarURL(forPDFRelativeFilename: pdfRelativeFilename)
        try data.write(to: url, options: .atomic)
    }

    func deleteCache(forPDFRelativeFilename pdfRelativeFilename: String?) {
        guard let pdfRelativeFilename, !pdfRelativeFilename.isEmpty else { return }
        let url = sidecarURL(forPDFRelativeFilename: pdfRelativeFilename)
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

/// Off-main actor running on-device Apple Vision text recognition (`VNRecognizeTextRequest`)
/// over rasterized PDF pages (`~240 DPI`) with cooperative cancellation between pages.
actor VisionOCRService {
    /// Target rasterization DPI (200–300 DPI range balances crisp diacritics & fast M4 inference).
    static let targetDPI: CGFloat = 240.0
    /// Hard pixel cap on longest rendered edge to prevent oversized poster PDFs from spiking RAM.
    static let maxRenderedEdgePixels: CGFloat = 3600.0

    /// Recognizes a single 0-based page of a PDF file on disk.
    func recognizePage(
        pdfURL: URL,
        pageIndex: Int,
        languageOption: OCRLanguageOption,
        documentLanguageHint: TextLanguage = .english
    ) throws -> OCRPageResult {
        try Self.recognizeSinglePage(
            pdfURL: pdfURL,
            pageIndex: pageIndex,
            languageOption: languageOption,
            documentLanguageHint: documentLanguageHint
        )
    }

    /// Recognizes an ordered list of 0-based PDF pages, invoking `onPageComplete` after each page
    /// so UI progress and incremental caching stay responsive. Checks task cancellation between every page.
    func recognizePages(
        pdfURL: URL,
        pageIndices: [Int],
        languageOption: OCRLanguageOption,
        documentLanguageHint: TextLanguage = .english,
        onPageComplete: @Sendable (OCRPageResult, Int, Int) async -> Void
    ) async throws -> [OCRPageResult] {
        guard !pageIndices.isEmpty else { return [] }

        var results: [OCRPageResult] = []
        results.reserveCapacity(pageIndices.count)
        let total = pageIndices.count

        for (stepIdx, pageIndex) in pageIndices.enumerated() {
            try Task.checkCancellation()

            let pageResult = try Self.recognizeSinglePage(
                pdfURL: pdfURL,
                pageIndex: pageIndex,
                languageOption: languageOption,
                documentLanguageHint: documentLanguageHint
            )

            results.append(pageResult)
            await onPageComplete(pageResult, stepIdx + 1, total)
        }

        return results
    }

    // MARK: - Off-Main PDF Page Rasterization & Vision Execution

    private static func recognizeSinglePage(
        pdfURL: URL,
        pageIndex: Int,
        languageOption: OCRLanguageOption,
        documentLanguageHint: TextLanguage
    ) throws -> OCRPageResult {
        try autoreleasepool {
            try Task.checkCancellation()
            guard let cgDocument = CGPDFDocument(pdfURL as CFURL) else {
                throw VisionOCRError.cannotOpenPDF
            }
            guard let cgPage = cgDocument.page(at: pageIndex + 1) else {
                throw VisionOCRError.invalidPageIndex(pageIndex)
            }

            let (image, cropBox, rotation) = try renderPageToCGImage(cgPage: cgPage, pageIndex: pageIndex)
            try Task.checkCancellation()
            return try performVisionRecognition(
                on: image,
                pageIndex: pageIndex,
                cropBox: cropBox,
                rotation: rotation,
                languageOption: languageOption,
                documentLanguageHint: documentLanguageHint
            )
        }
    }

    private static func renderPageToCGImage(
        cgPage: CGPDFPage,
        pageIndex: Int
    ) throws -> (image: CGImage, cropBox: CGRect, rotation: Int) {
        let rawCrop = cgPage.getBoxRect(.cropBox)
        let rawMedia = cgPage.getBoxRect(.mediaBox)
        let cropBox = (!rawCrop.isEmpty && rawCrop.width > 1 && rawCrop.height > 1) ? rawCrop : rawMedia
        guard !cropBox.isEmpty && cropBox.width > 1 && cropBox.height > 1 else {
            throw VisionOCRError.pageRenderFailed(pageIndex)
        }

        let rotation = VisionOCRCoordinateMapper.normalizedRotation(Int(cgPage.rotationAngle))
        let uprightSize = VisionOCRCoordinateMapper.uprightPageSize(cropBox: cropBox, rotation: rotation)

        let dpiScale = Self.targetDPI / 72.0
        let maxDimension = max(uprightSize.width, uprightSize.height)
        let cappedScale = min(dpiScale, Self.maxRenderedEdgePixels / max(1, maxDimension))
        let scale = max(1.0, cappedScale)

        let pixelWidth = max(1, Int((uprightSize.width * scale).rounded()))
        let pixelHeight = max(1, Int((uprightSize.height * scale).rounded()))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard let context = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            throw VisionOCRError.pageRenderFailed(pageIndex)
        }

        // Fill crisp white paper background so transparent scanned PDFs have high contrast for Vision.
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        context.interpolationQuality = .high

        let targetRect = CGRect(x: 0, y: 0, width: CGFloat(pixelWidth), height: CGFloat(pixelHeight))
        // `getDrawingTransform(.cropBox, rect:rotate:0, preserveAspectRatio:true)` automatically
        // honors `cgPage.rotationAngle` so the resulting CGImage is always upright for Vision.
        let transform = cgPage.getDrawingTransform(
            .cropBox,
            rect: targetRect,
            rotate: 0,
            preserveAspectRatio: true
        )
        context.concatenate(transform)
        context.drawPDFPage(cgPage)

        guard let cgImage = context.makeImage() else {
            throw VisionOCRError.pageRenderFailed(pageIndex)
        }

        return (cgImage, cropBox, rotation)
    }

    private static func performVisionRecognition(
        on cgImage: CGImage,
        pageIndex: Int,
        cropBox: CGRect,
        rotation: Int,
        languageOption: OCRLanguageOption,
        documentLanguageHint: TextLanguage
    ) throws -> OCRPageResult {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.recognitionLanguages = languageOption.recognitionLanguages(documentHint: documentLanguageHint)
        request.automaticallyDetectsLanguage = (languageOption == .auto)

        let handler = VNImageRequestHandler(cgImage: cgImage, orientation: .up, options: [:])
        do {
            try handler.perform([request])
        } catch {
            throw VisionOCRError.recognitionFailed(error.localizedDescription)
        }

        let observations = request.results ?? []
        let ordered = Self.sortObservationsInReadingOrder(observations)

        var lines: [OCRLine] = []
        lines.reserveCapacity(ordered.count)
        var confidenceSum: Float = 0
        var confidenceCount = 0

        for observation in ordered {
            guard let candidate = observation.topCandidates(1).first else { continue }
            let trimmedLine = candidate.string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedLine.isEmpty else { continue }

            confidenceSum += candidate.confidence
            confidenceCount += 1

            let linePageRect = VisionOCRCoordinateMapper.pdfPageRect(
                fromVisionNormalizedRect: observation.boundingBox,
                cropBox: cropBox,
                rotation: rotation
            )
            let wordBoxes = Self.extractWordBoxes(
                from: candidate,
                fallbackVisionRect: observation.boundingBox,
                cropBox: cropBox,
                rotation: rotation
            )
            guard !wordBoxes.isEmpty else { continue }

            lines.append(
                OCRLine(
                    text: wordBoxes.map(\.text).joined(separator: " "),
                    words: wordBoxes,
                    boundingBox: CodableRect(linePageRect)
                )
            )
        }

        let joinedText = lines.map(\.text).joined(separator: "\n")
        let avgConfidence = confidenceCount > 0 ? (confidenceSum / Float(confidenceCount)) : 0

        return OCRPageResult(
            pageIndex: pageIndex,
            text: joinedText,
            lines: lines,
            averageConfidence: avgConfidence
        )
    }

    /// Extracts whitespace-delimited words from a Vision candidate and computes each word's
    /// exact PDF page-space rectangle via `VNRecognizedText.boundingBox(for:)`.
    private static func extractWordBoxes(
        from candidate: VNRecognizedText,
        fallbackVisionRect: CGRect,
        cropBox: CGRect,
        rotation: Int
    ) -> [OCRWordBox] {
        let string = candidate.string
        var boxes: [OCRWordBox] = []

        var index = string.startIndex
        while index < string.endIndex {
            while index < string.endIndex && string[index].isWhitespace {
                index = string.index(after: index)
            }
            guard index < string.endIndex else { break }

            let wordStart = index
            while index < string.endIndex && !string[index].isWhitespace {
                index = string.index(after: index)
            }
            let wordRange = wordStart..<index
            let wordText = String(string[wordRange])

            let visionRect: CGRect
            if let rectObservation = try? candidate.boundingBox(for: wordRange) {
                visionRect = rectObservation.boundingBox
            } else {
                visionRect = fallbackVisionRect
            }

            let pageRect = VisionOCRCoordinateMapper.pdfPageRect(
                fromVisionNormalizedRect: visionRect,
                cropBox: cropBox,
                rotation: rotation
            )
            boxes.append(OCRWordBox(text: wordText, pageRect: CodableRect(pageRect)))
        }

        return boxes
    }

    /// Orders Vision line observations top-to-bottom (higher Vision `midY` first),
    /// then left-to-right for items sharing the same visual line band.
    private static func sortObservationsInReadingOrder(
        _ observations: [VNRecognizedTextObservation]
    ) -> [VNRecognizedTextObservation] {
        observations.sorted { lhs, rhs in
            let lineTolerance = max(lhs.boundingBox.height, rhs.boundingBox.height) * 0.55
            if abs(lhs.boundingBox.midY - rhs.boundingBox.midY) > lineTolerance {
                return lhs.boundingBox.midY > rhs.boundingBox.midY
            }
            return lhs.boundingBox.minX < rhs.boundingBox.minX
        }
    }
}
