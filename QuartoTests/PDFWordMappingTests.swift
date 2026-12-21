import AppKit
import CoreGraphics
import Foundation
import PDFKit
import Testing
@testable import Quarto

@Suite("PDFDocumentIndexer & Word Mapping")
struct PDFWordMappingTests {
    private let indexer = PDFDocumentIndexer()

    @Test("Merges hard PDF line wraps while preserving exact PDFPage.string UTF-16 ranges")
    func hardLineWraps() {
        let page0 = """
        The local neural engine
        reads every PDF page
        smoothly without pauses.
        """
        let indexed = indexer.indexPages([page0])
        let pageNS = page0 as NSString

        #expect(indexed.hasSelectableText)
        #expect(indexed.chunks.count == 1)
        #expect(indexed.chunks[0].spokenText == "The local neural engine reads every PDF page smoothly without pauses.")

        for word in indexed.chunks[0].words {
            #expect(word.pdfSpans.count == 1)
            let span = word.pdfSpans[0]
            #expect(span.pageIndex == 0)
            #expect(pageNS.substring(with: span.utf16Range) == word.text)
        }
    }

    @Test("Merges German and English end-of-line hyphenation while mapping both halves back to PDFPage.string")
    func endOfLineHyphenation() {
        let page0 = "Die Geschwindig-\nkeit der Entwick-\nlung ist bemer-\nkenswert.\n\nA compre-\nhensive test."
        let indexed = indexer.indexPages([page0])
        let pageNS = page0 as NSString

        #expect(indexed.chunks.count == 2)
        #expect(indexed.chunks[0].spokenText == "Die Geschwindigkeit der Entwicklung ist bemerkenswert.")
        #expect(indexed.chunks[1].spokenText == "A comprehensive test.")

        let geschwindigkeit = indexed.chunks[0].words.first { $0.text == "Geschwindigkeit" }
        #expect(geschwindigkeit != nil)
        #expect(geschwindigkeit?.pdfSpans.count == 2)
        #expect(pageNS.substring(with: geschwindigkeit!.pdfSpans[0].utf16Range) == "Geschwindig-")
        #expect(pageNS.substring(with: geschwindigkeit!.pdfSpans[1].utf16Range) == "keit")

        let entwicklung = indexed.chunks[0].words.first { $0.text == "Entwicklung" }
        #expect(entwicklung?.pdfSpans.count == 2)
        #expect(pageNS.substring(with: entwicklung!.pdfSpans[0].utf16Range) == "Entwick-")
        #expect(pageNS.substring(with: entwicklung!.pdfSpans[1].utf16Range) == "lung")

        let bemerkenswert = indexed.chunks[0].words.first { $0.text == "bemerkenswert" }
        #expect(bemerkenswert?.pdfSpans.count == 2)
        #expect(pageNS.substring(with: bemerkenswert!.pdfSpans[0].utf16Range) == "bemer-")
        // Trailing period must be excluded from the second half's highlight rect.
        #expect(pageNS.substring(with: bemerkenswert!.pdfSpans[1].utf16Range) == "kenswert")

        let comprehensive = indexed.chunks[1].words.first { $0.text == "comprehensive" }
        #expect(comprehensive?.pdfSpans.count == 2)
        #expect(pageNS.substring(with: comprehensive!.pdfSpans[0].utf16Range) == "compre-")
        #expect(pageNS.substring(with: comprehensive!.pdfSpans[1].utf16Range) == "hensive")
    }

    @Test("Handles soft hyphens, uppercase compounds, and German suspended compounds correctly")
    func specialHyphenCases() {
        let page0 = "Baden-\nWürttemberg nutzt Vor-\nund Nachname sowie Soft\u{00AD}\nhyphen."
        let indexed = indexer.indexPages([page0])

        #expect(indexed.chunks.count == 1)
        let words = indexed.chunks[0].words.map(\.text)
        #expect(words.contains("Baden-Württemberg"))
        #expect(words.contains("Vor-"))
        #expect(words.contains("und"))
        #expect(words.contains("Softhyphen"))
    }

    @Test("Supports hyphenated words spanning across a page break and binary-search hit testing")
    func crossPageHyphenationAndLookup() {
        let page0 = "Die Zusammenar-"
        let page1 = "beit funktioniert."
        let indexed = indexer.indexPages([page0, page1])

        #expect(indexed.chunks.count == 1)
        #expect(indexed.chunks[0].spokenText == "Die Zusammenarbeit funktioniert.")

        let mergedWord = indexed.chunks[0].words[1]
        #expect(mergedWord.text == "Zusammenarbeit")
        #expect(mergedWord.pdfSpans.count == 2)
        #expect(mergedWord.pdfSpans[0].pageIndex == 0)
        #expect((page0 as NSString).substring(with: mergedWord.pdfSpans[0].utf16Range) == "Zusammenar-")
        #expect(mergedWord.pdfSpans[1].pageIndex == 1)
        #expect((page1 as NSString).substring(with: mergedWord.pdfSpans[1].utf16Range) == "beit")

        // Clicking either half on page 0 or page 1 resolves to the exact same (chunkIndex, wordIndex).
        let hitPage0 = indexed.locateWord(pageIndex: 0, characterIndex: mergedWord.pdfSpans[0].location + 2)
        let hitPage1 = indexed.locateWord(pageIndex: 1, characterIndex: mergedWord.pdfSpans[1].location + 1)
        #expect(hitPage0?.chunkIndex == 0 && hitPage0?.wordIndex == 1)
        #expect(hitPage1?.chunkIndex == 0 && hitPage1?.wordIndex == 1)
    }

    @Test("Indexes a real CoreGraphics-rendered PDFDocument and resolves PDFPage selections")
    func realPDFDocumentIndexing() throws {
        let pdfData = try makeSinglePagePDF(text: "Hello from PDFKit. Second sentence here.")
        let document = try #require(PDFDocument(data: pdfData))
        let indexed = indexer.index(document: document)

        #expect(indexed.pageCount == 1)
        #expect(indexed.hasSelectableText)
        #expect(indexed.chunks.count >= 2)

        let page = try #require(document.page(at: 0))
        let pageString = try #require(page.string) as NSString

        for chunk in indexed.chunks {
            for word in chunk.words {
                for span in word.pdfSpans {
                    #expect(span.pageIndex == 0)
                    #expect(span.endLocation <= pageString.length)
                    let selection = page.selection(for: span.utf16Range)
                    #expect(selection != nil)
                    #expect(pageString.substring(with: span.utf16Range) == word.text)
                }
            }
        }
    }

    @Test("Hit-testing the center of paragraph 2 word 0 resolves strictly to paragraph 2, never paragraph 1")
    func hitTestFirstWordOfParagraphTwo() throws {
        let (page, indexed, hitRects) = try makeTwoParagraphHyphenatedPDF()

        let paragraphOneChunk = try #require(
            indexed.chunks.first(where: { $0.words.first?.text == "Alpha" })
        )
        let paragraphTwoChunk = try #require(
            indexed.chunks.first(where: { $0.words.first?.text == "Second" })
        )
        #expect(paragraphTwoChunk.chunkIndex > paragraphOneChunk.chunkIndex)

        let p1LastSpan = try #require(paragraphOneChunk.words.last?.pdfSpans.last)
        let p1LastRect = try #require(page.selection(for: p1LastSpan.utf16Range)).bounds(for: page)

        let firstWord = try #require(paragraphTwoChunk.words.first)
        let span = try #require(firstWord.pdfSpans.first)
        let selection = try #require(page.selection(for: span.utf16Range))
        let wordRect = selection.bounds(for: page)
        let center = CGPoint(x: wordRect.midX, y: wordRect.midY)

        // Verify paragraph 2 is visually separated below paragraph 1 on the rendered PDF page.
        #expect(p1LastRect.minY - wordRect.maxY > 40.0)

        let hit = indexed.hitTestWord(at: center, in: hitRects)
        #expect(hit != nil)
        #expect(hit?.chunkIndex == paragraphTwoChunk.chunkIndex)
        #expect(hit?.chunkIndex != paragraphOneChunk.chunkIndex)
        #expect(hit?.wordIndex == 0)
        #expect(hit?.wordText == "Second")
    }

    @Test("Hit-testing word centers across start, middle, and end of multiple lines resolves exact (chunkIndex, wordIndex)")
    func hitTestWordsAcrossMultipleLines() throws {
        let (page, indexed, hitRects) = try makeTwoParagraphHyphenatedPDF()

        let targetWords = ["Alpha", "comprehension", "smoothly", "Second", "paragraph", "accurately"]
        for target in targetWords {
            var foundLocation: (chunkIndex: Int, word: WordSpan)?
            for chunk in indexed.chunks {
                if let match = chunk.words.first(where: { $0.text == target }) {
                    foundLocation = (chunk.chunkIndex, match)
                    break
                }
            }
            let expected = try #require(foundLocation, "Expected word '\(target)' in indexed PDF")

            for span in expected.word.pdfSpans {
                let selection = try #require(page.selection(for: span.utf16Range))
                let rect = selection.bounds(for: page)
                let center = CGPoint(x: rect.midX, y: rect.midY)

                let hit = indexed.hitTestWord(at: center, in: hitRects)
                #expect(hit?.chunkIndex == expected.chunkIndex)
                #expect(hit?.wordIndex == expected.word.wordIndex)
                #expect(hit?.wordText == target)
            }
        }
    }

    @Test("Hit-testing either segment of a hyphenated word across two lines resolves to the same word")
    func hitTestHyphenatedWordBothSegments() throws {
        let (page, indexed, hitRects) = try makeTwoParagraphHyphenatedPDF()

        var hyphenatedEntry: (chunkIndex: Int, word: WordSpan)?
        for chunk in indexed.chunks {
            if let word = chunk.words.first(where: { $0.text == "comprehension" }) {
                hyphenatedEntry = (chunk.chunkIndex, word)
                break
            }
        }
        let expected = try #require(hyphenatedEntry)
        #expect(expected.word.pdfSpans.count == 2)

        let firstHalfRect = try #require(page.selection(for: expected.word.pdfSpans[0].utf16Range)).bounds(for: page)
        let secondHalfRect = try #require(page.selection(for: expected.word.pdfSpans[1].utf16Range)).bounds(for: page)

        // Confirm the two segments truly lie on different visual lines.
        #expect(abs(firstHalfRect.midY - secondHalfRect.midY) > 6.0)

        let hitFirst = indexed.hitTestWord(
            at: CGPoint(x: firstHalfRect.midX, y: firstHalfRect.midY),
            in: hitRects
        )
        let hitSecond = indexed.hitTestWord(
            at: CGPoint(x: secondHalfRect.midX, y: secondHalfRect.midY),
            in: hitRects
        )

        #expect(hitFirst?.chunkIndex == expected.chunkIndex)
        #expect(hitFirst?.wordIndex == expected.word.wordIndex)
        #expect(hitSecond?.chunkIndex == expected.chunkIndex)
        #expect(hitSecond?.wordIndex == expected.word.wordIndex)
    }

    @Test("Clicking slightly to the left of a paragraph start never jumps backward into the previous paragraph")
    func clickLeftOfParagraphStartNeverWrapsBackward() throws {
        let (page, indexed, hitRects) = try makeTwoParagraphHyphenatedPDF()

        let paragraphTwoChunk = try #require(
            indexed.chunks.first(where: { $0.words.first?.text == "Second" })
        )
        let firstWord = try #require(paragraphTwoChunk.words.first)
        let span = try #require(firstWord.pdfSpans.first)
        let firstWordRect = try #require(page.selection(for: span.utf16Range)).bounds(for: page)

        for leftOffset: CGFloat in [2.0, 6.0, 14.0] {
            let pointLeftOfStart = CGPoint(x: firstWordRect.minX - leftOffset, y: firstWordRect.midY)
            let hit = indexed.hitTestWord(at: pointLeftOfStart, in: hitRects)
            // Must never wrap backward into paragraph 1.
            if let hit {
                #expect(hit.chunkIndex >= paragraphTwoChunk.chunkIndex)
            } else {
                #expect(hit == nil)
            }
        }
    }

    private func makeTwoParagraphHyphenatedPDF() throws -> (PDFPage, IndexedPDFDocument, [PDFWordHitRect]) {
        let lines: [(String, CGFloat)] = [
            // Paragraph 1 (lines at y = 700, 680) with end-of-line hyphenation ("compre-" / "hension").
            ("Alpha beta gamma delta compre-", 700),
            ("hension reads every line smoothly.", 680),
            // Large paragraph break gap (~90 pt) so PDFKit emits a blank line / paragraph break.
            (" ", 645),
            // Paragraph 2 (lines at y = 600, 580).
            ("Second paragraph begins right here", 600),
            ("and maps every clicked word accurately.", 580)
        ]

        let pdfData = try makeMultiLineSinglePagePDF(lines: lines)
        let document = try #require(PDFDocument(data: pdfData))
        let page = try #require(document.page(at: 0))
        let indexed = indexer.index(document: document)
        let hitRects = indexed.buildPageHitRects(for: page, pageIndex: 0)
        return (page, indexed, hitRects)
    }

    private func makeSinglePagePDF(text: String) throws -> Data {
        try makeMultiLineSinglePagePDF(lines: [(text, 700)])
    }

    private func makeMultiLineSinglePagePDF(lines: [(String, CGFloat)]) throws -> Data {
        let data = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let consumer = CGDataConsumer(data: data as CFMutableData),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
        else {
            throw NSError(domain: "PDFTest", code: 1)
        }

        context.beginPDFPage(nil)
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        let attributes: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font
        ]
        for (lineText, yPosition) in lines {
            let attrString = NSAttributedString(string: lineText, attributes: attributes)
            let line = CTLineCreateWithAttributedString(attrString)
            context.textPosition = CGPoint(x: 72, y: yPosition)
            CTLineDraw(line, context)
        }
        context.endPDFPage()
        context.closePDF()

        return data as Data
    }

    @Test("PDFPaperToneOverlayView strictly clips scrolled 143% page rects to viewport without Core Image compositing filter")
    @MainActor
    func paperToneOverlayBoundsAndClipping() throws {
        let viewport = CGRect(x: 0, y: 0, width: 964, height: 768)
        // Simulated 143% zoomed US Letter page scrolled down so top extends 240pt above the top toolbar edge.
        let scrolledPageRect = CGRect(x: 56, y: -96, width: 852, height: 1104)
        let offscreenPageRect = CGRect(x: 56, y: 800, width: 852, height: 1104)

        let clipped = PDFPaperToneOverlayView.clippedPageRects(
            [scrolledPageRect, offscreenPageRect],
            to: viewport
        )
        #expect(clipped.count == 1)
        let rect = try #require(clipped.first)
        #expect(rect.minX == 56)
        #expect(rect.width == 852)
        #expect(rect.minY >= viewport.minY)
        #expect(rect.maxY <= viewport.maxY)
        #expect(viewport.contains(rect))

        // Overlay view must enforce bounds clipping and never attach a CALayer compositingFilter.
        let overlay = PDFPaperToneOverlayView(frame: viewport)
        #expect(overlay.clipsToBounds)
        #expect(overlay.layer?.masksToBounds == true)
        #expect(overlay.layer?.compositingFilter == nil)
        #expect(overlay.isHidden)

        for tone in [PDFPaperTone.warmSepia, .dimmed] {
            overlay.paperTone = tone
            #expect(!overlay.isHidden)
            #expect(overlay.clipsToBounds)
            #expect(overlay.layer?.masksToBounds == true)
            #expect(overlay.layer?.compositingFilter == nil)

            // Verify source-over alpha tint matches target RGB on white paper (#EFE5CF / #D8D4CC).
            let tint = try #require(tone.overlayTintNSColor?.usingColorSpace(.sRGB))
            let target = try #require(tone.overlayNSColor?.usingColorSpace(.sRGB))
            let a = tint.alphaComponent
            let outR = tint.redComponent * a + (1 - a)
            let outG = tint.greenComponent * a + (1 - a)
            let outB = tint.blueComponent * a + (1 - a)
            #expect(abs(outR - target.redComponent) < 0.005)
            #expect(abs(outG - target.greenComponent) < 0.005)
            #expect(abs(outB - target.blueComponent) < 0.005)
        }

        overlay.paperTone = .original
        #expect(overlay.isHidden)
        #expect(PDFPaperTone.original.overlayTintNSColor == nil)
    }
}
