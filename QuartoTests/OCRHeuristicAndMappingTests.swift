import AppKit
import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import Quarto

@Suite("Vision OCR Heuristics, Mapping & Caching")
struct OCRHeuristicAndMappingTests {

    // MARK: - Scanned & Broken Text Layer Heuristics

    @Test("Scanned page and document heuristics separate image-only PDFs from clean prose")
    func scannedHeuristicsDetectImageOnlyPages() {
        #expect(OCRTextQualityHeuristic.isLikelyScannedPage(""))
        #expect(OCRTextQualityHeuristic.isLikelyScannedPage("   \n\t 12 "))
        #expect(!OCRTextQualityHeuristic.isLikelyScannedPage(
            "Quarto converts scanned books into private offline audio."
        ))
        #expect(!OCRTextQualityHeuristic.isLikelyScannedPage(
            "Die lokale Sprachsynthese funktioniert vollständig ohne Cloud-Dienste."
        ))

        #expect(OCRTextQualityHeuristic.isLikelyScannedDocument(["", "   ", "4"]))
        #expect(!OCRTextQualityHeuristic.isLikelyScannedDocument([
            "Chapter One introduces the quiet architecture of offline reading tools.",
            "Every chapter stays local on Apple Silicon with instant word highlighting."
        ]))
    }

    @Test("Broken text layer heuristic flags space-split letters and replacement glyphs without false positives")
    func brokenTextLayerHeuristicPrecision() {
        let spaceSplit = "T h e   q u i c k   b r o w n   f o x   j u m p s   o v e r   t h e   l a z y   d o g   i n   t h e   f o r e s t ."
        #expect(OCRTextQualityHeuristic.isLikelyBrokenTextLayer(spaceSplit))

        let corruptedGlyphs = "Normal text \u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD} with broken \u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD}\u{FFFD} font encoding."
        #expect(OCRTextQualityHeuristic.isLikelyBrokenTextLayer(corruptedGlyphs))

        let cleanEnglish = "I read a book in a quiet room by the window while rain tapped softly on the glass."
        #expect(!OCRTextQualityHeuristic.isLikelyBrokenTextLayer(cleanEnglish))

        let cleanGerman = "Über den Dächern von München begann ein ruhiger Morgen mit klarer Luft und warmem Licht."
        #expect(!OCRTextQualityHeuristic.isLikelyBrokenTextLayer(cleanGerman))
    }

    // MARK: - Vision Normalized Rect -> 72-dpi PDF Page Space Mapping

    @Test("Vision coordinate mapper handles 0, 90, 180, 270 degree rotations and cropBox offsets")
    func visionCoordinateMapperHandlesRotationsAndCropBox() {
        let cropBox = CGRect(x: 20, y: 40, width: 600, height: 800)
        let visionRect = CGRect(x: 0.1, y: 0.2, width: 0.3, height: 0.1) // u in [0.1, 0.4], v in [0.2, 0.3]

        let r0 = VisionOCRCoordinateMapper.pdfPageRect(
            fromVisionNormalizedRect: visionRect,
            cropBox: cropBox,
            rotation: 0
        )
        #expect(abs(r0.minX - 80) < 0.01)
        #expect(abs(r0.minY - 200) < 0.01)
        #expect(abs(r0.width - 180) < 0.01)
        #expect(abs(r0.height - 80) < 0.01)

        // 90° CW: x = ox + (1 - v) * W, y = oy + u * H
        let r90 = VisionOCRCoordinateMapper.pdfPageRect(
            fromVisionNormalizedRect: visionRect,
            cropBox: cropBox,
            rotation: 90
        )
        #expect(abs(r90.minX - (20 + 0.7 * 600)) < 0.01)
        #expect(abs(r90.maxX - (20 + 0.8 * 600)) < 0.01)
        #expect(abs(r90.minY - (40 + 0.1 * 800)) < 0.01)
        #expect(abs(r90.maxY - (40 + 0.4 * 800)) < 0.01)

        // 180°: x = ox + (1 - u) * W, y = oy + (1 - v) * H
        let r180 = VisionOCRCoordinateMapper.pdfPageRect(
            fromVisionNormalizedRect: visionRect,
            cropBox: cropBox,
            rotation: 180
        )
        #expect(abs(r180.minX - (20 + 0.6 * 600)) < 0.01)
        #expect(abs(r180.maxX - (20 + 0.9 * 600)) < 0.01)
        #expect(abs(r180.minY - (40 + 0.7 * 800)) < 0.01)
        #expect(abs(r180.maxY - (40 + 0.8 * 800)) < 0.01)

        // 270° CW: x = ox + v * W, y = oy + (1 - u) * H
        let r270 = VisionOCRCoordinateMapper.pdfPageRect(
            fromVisionNormalizedRect: visionRect,
            cropBox: cropBox,
            rotation: 270
        )
        #expect(abs(r270.minX - (20 + 0.2 * 600)) < 0.01)
        #expect(abs(r270.maxX - (20 + 0.3 * 600)) < 0.01)
        #expect(abs(r270.minY - (40 + 0.6 * 800)) < 0.01)
        #expect(abs(r270.maxY - (40 + 0.9 * 800)) < 0.01)

        // Upright dimensions swap on 90° and 270°.
        #expect(VisionOCRCoordinateMapper.uprightPageSize(cropBox: cropBox, rotation: 0) == CGSize(width: 600, height: 800))
        #expect(VisionOCRCoordinateMapper.uprightPageSize(cropBox: cropBox, rotation: 90) == CGSize(width: 800, height: 600))
        #expect(VisionOCRCoordinateMapper.uprightPageSize(cropBox: cropBox, rotation: 270) == CGSize(width: 800, height: 600))
    }

    // MARK: - Hybrid Indexing, Hyphenation & Hit-Testing

    @Test("Hybrid indexer preserves OCR word rects, merges hyphenation, and hit-tests click-to-seek")
    func hybridIndexerOCRWordsAndHitTesting() {
        let line1Words = [
            OCRWordBox(text: "Clear", pageRect: CodableRect(x: 72, y: 700, width: 42, height: 14)),
            OCRWordBox(text: "repre-", pageRect: CodableRect(x: 120, y: 700, width: 48, height: 14))
        ]
        let line2Words = [
            OCRWordBox(text: "sentation", pageRect: CodableRect(x: 72, y: 682, width: 64, height: 14)),
            OCRWordBox(text: "matters.", pageRect: CodableRect(x: 142, y: 682, width: 54, height: 14))
        ]
        let ocrPage = OCRPageResult(
            pageIndex: 0,
            text: "Clear repre-\nsentation matters.",
            lines: [
                OCRLine(
                    text: "Clear repre-",
                    words: line1Words,
                    boundingBox: CodableRect(x: 72, y: 700, width: 96, height: 14)
                ),
                OCRLine(
                    text: "sentation matters.",
                    words: line2Words,
                    boundingBox: CodableRect(x: 72, y: 682, width: 124, height: 14)
                )
            ],
            averageConfidence: 0.96
        )

        let indexed = PDFDocumentIndexer().indexHybridPages(
            nativePageStrings: [""],
            ocrPages: [0: ocrPage],
            preferOCRForPages: [0]
        )

        #expect(indexed.hasSelectableText)
        #expect(indexed.chunks.count == 1)

        let chunk = indexed.chunks[0]
        #expect(chunk.displayText == "Clear representation matters.")
        #expect(chunk.words.map(\.text) == ["Clear", "representation", "matters"])
        // Hyphenated word carries both line-segment OCR page rects.
        #expect(chunk.words[1].pdfSpans.count == 2)
        #expect(chunk.words[1].pdfSpans[0].ocrPageRect == CodableRect(x: 120, y: 700, width: 48, height: 14))
        #expect(chunk.words[1].pdfSpans[1].ocrPageRect == CodableRect(x: 72, y: 682, width: 64, height: 14))

        // Hit-test directly against a synthetic blank PDFPage (no native text layer at all).
        let blankPage = PDFPage()
        let hitRects = indexed.buildPageHitRects(for: blankPage, pageIndex: 0)
        #expect(hitRects.count == 4)

        let hitWord1 = indexed.hitTestWord(at: CGPoint(x: 135, y: 707), in: hitRects)
        #expect(hitWord1?.chunkIndex == 0)
        #expect(hitWord1?.wordIndex == 1)

        let hitWord2 = indexed.hitTestWord(at: CGPoint(x: 165, y: 689), in: hitRects)
        #expect(hitWord2?.chunkIndex == 0)
        #expect(hitWord2?.wordIndex == 2)

        // Switching preferOCRForPages off reverts cleanly to the empty original PDF layer.
        let reverted = PDFDocumentIndexer().indexHybridPages(
            nativePageStrings: [""],
            ocrPages: [0: ocrPage],
            preferOCRForPages: []
        )
        #expect(!reverted.hasSelectableText)
    }

    // MARK: - Sidecar JSON Persistence

    @Test("OCRSidecarStore saves, reloads, and deletes OCR JSON sidecars cleanly")
    func ocrSidecarStoreRoundTrip() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuartoOCRStoreTest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = OCRSidecarStore(ocrDirectory: tempDir)
        let pdfFilename = "12345678-scanned.pdf"

        let page0 = OCRPageResult(
            pageIndex: 0,
            text: "Hello local vision.",
            lines: [
                OCRLine(
                    text: "Hello local vision.",
                    words: [
                        OCRWordBox(text: "Hello", pageRect: CodableRect(x: 50, y: 700, width: 40, height: 14)),
                        OCRWordBox(text: "local", pageRect: CodableRect(x: 96, y: 700, width: 38, height: 14)),
                        OCRWordBox(text: "vision.", pageRect: CodableRect(x: 140, y: 700, width: 48, height: 14))
                    ],
                    boundingBox: CodableRect(x: 50, y: 700, width: 138, height: 14)
                )
            ],
            averageConfidence: 0.94,
            recognizedAt: Date(timeIntervalSince1970: 1_750_000_000)
        )

        let cache = OCRDocumentCache(
            languageOptionRaw: OCRLanguageOption.german.rawValue,
            pages: [0: page0],
            updatedAt: Date(timeIntervalSince1970: 1_750_000_000)
        )

        try store.saveCache(cache, forPDFRelativeFilename: pdfFilename)
        let reloaded = store.loadCache(forPDFRelativeFilename: pdfFilename)
        #expect(reloaded == cache)

        store.deleteCache(forPDFRelativeFilename: pdfFilename)
        #expect(store.loadCache(forPDFRelativeFilename: pdfFilename) == nil)
    }

    // MARK: - End-to-End Real Apple Vision Recognition on an Image-Only PDF

    @Test("VisionOCRService recognizes text and page rects from a rasterized image-only PDF")
    func visionOCRRecognizesImageOnlyPDF() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("QuartoVisionE2E-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let pdfURL = tempDir.appendingPathComponent("scanned-sample.pdf")
        try Self.createRasterizedImageOnlyPDF(
            lines: [
                "Quarto converts scanned pages offline.",
                "Die Bibliothek speichert alles sicher lokal."
            ],
            outputURL: pdfURL
        )

        // Confirm the PDF has zero embedded PDF text (truly image-only).
        let pdfDoc = try #require(PDFDocument(url: pdfURL))
        let rawText = pdfDoc.page(at: 0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        #expect(rawText.isEmpty)

        // Run real on-device Apple Vision OCR.
        let service = VisionOCRService()
        let result = try await service.recognizePage(
            pdfURL: pdfURL,
            pageIndex: 0,
            languageOption: .auto,
            documentLanguageHint: .english
        )

        #expect(!result.lines.isEmpty)
        let normalizedText = result.text.lowercased()
        #expect(normalizedText.contains("quarto"))
        #expect(normalizedText.contains("scanned"))
        #expect(normalizedText.contains("bibliothek"))

        // Every recognized word rect must lie inside the 612x792 PDF page bounds.
        let allWords = result.lines.flatMap(\.words)
        #expect(!allWords.isEmpty)
        for word in allWords {
            let rect = word.pageRect.cgRect
            #expect(rect.width > 0 && rect.height > 0)
            #expect(rect.minX >= 0 && rect.maxX <= 612.5)
            #expect(rect.minY >= 0 && rect.maxY <= 792.5)
        }

        // Indexing the Vision result makes it immediately playable and hit-testable.
        let indexed = PDFDocumentIndexer().indexHybridPages(
            nativePageStrings: [rawText],
            ocrPages: [0: result],
            preferOCRForPages: [0]
        )
        #expect(indexed.hasSelectableText)
        #expect(!indexed.chunks.isEmpty)
        let firstSpanRect = try #require(indexed.chunks.first?.words.first?.pdfSpans.first?.ocrPageRect?.cgRect)
        let page0 = try #require(pdfDoc.page(at: 0))
        let hitRects = indexed.buildPageHitRects(for: page0, pageIndex: 0)
        let hit = indexed.hitTestWord(
            at: CGPoint(x: firstSpanRect.midX, y: firstSpanRect.midY),
            in: hitRects
        )
        #expect(hit?.chunkIndex == 0)
        #expect(hit?.wordIndex == 0)
    }

    /// Renders text lines into a raster bitmap (`CGImage`) and embeds ONLY that bitmap into a
    /// 612×792 PDF page so the resulting file has zero PDF text operators (authentic scanned PDF).
    private static func createRasterizedImageOnlyPDF(lines: [String], outputURL: URL) throws {
        let pixelWidth = 1224
        let pixelHeight = 1584
        let bitmapRep = try #require(
            NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelWidth,
                pixelsHigh: pixelHeight,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            )
        )

        let nsContext = try #require(NSGraphicsContext(bitmapImageRep: bitmapRep))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = nsContext
        NSColor.white.setFill()
        NSRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight).fill()

        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 44, weight: .regular),
            .foregroundColor: NSColor.black
        ]
        for (idx, line) in lines.enumerated() {
            let y = CGFloat(pixelHeight - 240 - idx * 96)
            (line as NSString).draw(at: NSPoint(x: 110, y: y), withAttributes: attributes)
        }
        NSGraphicsContext.restoreGraphicsState()

        let rasterImage = try #require(bitmapRep.cgImage)

        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        let pdfContext = try #require(CGContext(outputURL as CFURL, mediaBox: &mediaBox, nil))
        pdfContext.beginPDFPage(nil)
        pdfContext.draw(rasterImage, in: mediaBox)
        pdfContext.endPDFPage()
        pdfContext.closePDF()
    }
}
