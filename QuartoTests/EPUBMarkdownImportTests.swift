import Foundation
import Testing
@testable import Quarto

struct EPUBMarkdownImportTests {

    @Test("Markdown parser strips syntax for TTS while preserving H1-H3 outline and inline style runs")
    func markdownStripsSyntaxAndBuildsOutlineAndInlineRuns() {
        let sampleMarkdown = """
        # Editorial Architecture

        Local reading uses **offline voices** and *natural rhythm* with `CoreML` execution.

        ## Chapter One

        Visit [Apple Books](https://apple.com) for inspiration.

        ### Deep Dive

        > Quiet focus improves comprehension across long essays.

        ---

        - First key insight with **bold focus**.
        - Second bullet item.
        """

        let parsed = MarkdownParser().parse(sampleMarkdown)

        #expect(parsed.title == "Editorial Architecture")
        #expect(!parsed.chunks.isEmpty)
        #expect(parsed.outline.count == 1)
        #expect(parsed.outline.first?.title == "Editorial Architecture")
        #expect(parsed.outline.first?.children.count == 1)
        #expect(parsed.outline.first?.children.first?.title == "Chapter One")
        #expect(parsed.outline.first?.children.first?.children.first?.title == "Deep Dive")

        // Ensure spoken text has no raw Markdown syntax tokens or horizontal rule artifacts.
        let combinedSpoken = parsed.chunks.map(\.spokenText).joined(separator: " ")
        #expect(!combinedSpoken.contains("**"))
        #expect(!combinedSpoken.contains("https://apple.com"))
        #expect(!combinedSpoken.contains("---"))
        #expect(!combinedSpoken.contains("##"))
        #expect(combinedSpoken.contains("offline voices"))
        #expect(combinedSpoken.contains("Apple Books"))

        // Verify inline style runs map to the exact substrings inside the chunk's clean displayText.
        let styledChunk = parsed.chunks.first { $0.displayText.contains("offline voices") }
        #expect(styledChunk != nil)
        if let styledChunk, let meta = parsed.chunkMetadata[styledChunk.chunkIndex] {
            let nsText = styledChunk.displayText as NSString
            let extracted = meta.inlineRuns.map { run -> (InlineStyleKind, String) in
                let slice = nsText.substring(with: NSRange(location: run.range.location, length: run.range.length))
                return (run.kind, slice)
            }
            #expect(extracted.contains { $0.0 == .bold && $0.1 == "offline voices" })
            #expect(extracted.contains { $0.0 == .italic && $0.1 == "natural rhythm" })
            #expect(extracted.contains { $0.0 == .code && $0.1 == "CoreML" })
        }

        // Verify blockquote and list item block styles are recorded.
        let quoteChunk = parsed.chunks.first { $0.displayText.contains("Quiet focus") }
        #expect(quoteChunk.flatMap { parsed.chunkMetadata[$0.chunkIndex]?.blockStyle } == .blockquote)

        let listChunk = parsed.chunks.first { $0.displayText.contains("First key insight") }
        #expect(listChunk.flatMap { parsed.chunkMetadata[$0.chunkIndex]?.blockStyle } == .listItem)
    }

    @Test("EPUB 3 archive unpacks cleanly, respects dc:language DE, parses nav TOC, and decodes entities")
    func epub3ZippedArchiveParsesGermanLanguageChaptersAndNavTOC() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("Quarto-EPUB3Test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let bookDir = tempRoot.appendingPathComponent("book", isDirectory: true)
        let epubURL = tempRoot.appendingPathComponent("der-prozess.epub")
        try buildSampleEPUB3Directory(at: bookDir)
        try zipDirectory(bookDir, to: epubURL)

        let parsed = try EPUBParser().parse(epubURL: epubURL)

        #expect(parsed.title == "Der Prozess")
        #expect(parsed.author == "Franz Kafka")
        #expect(parsed.language == .german)
        #expect(parsed.totalChapters == 2)
        #expect(parsed.chapterChunkRanges.count == 2)
        #expect(parsed.outline.count == 2)
        #expect(parsed.outline[0].title == "Verhaftung")
        #expect(parsed.outline[1].title == "Erste Untersuchung")
        #expect(parsed.outline[0].chunkIndex == 0)
        #expect((parsed.outline[1].chunkIndex ?? 0) > 0)

        let fullText = parsed.chunks.map(\.displayText).joined(separator: " ")
        #expect(fullText.contains("abgegriffene"))
        #expect(fullText.contains("Bücher"))
        #expect(fullText.contains("„Darf ich diese Bücher ansehen?“"))
        #expect(!fullText.contains("<em>"))
        #expect(!fullText.contains("&uuml;"))

        // Verify italic run inside chapter 1.
        let italicChunk = parsed.chunks.first { $0.displayText.contains("abgegriffene") }
        #expect(italicChunk != nil)
        if let italicChunk, let meta = parsed.chunkMetadata[italicChunk.chunkIndex] {
            let nsText = italicChunk.displayText as NSString
            let italicSlices = meta.inlineRuns
                .filter { $0.kind == .italic }
                .map { nsText.substring(with: NSRange(location: $0.range.location, length: $0.range.length)) }
            #expect(italicSlices.contains("abgegriffene"))
        }
    }

    @Test("EPUB 2 toc.ncx produces nested OutlineNode tree and chapter chunk ranges")
    func epub2NCXOutlineAndNestedChildren() throws {
        let bookDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("Quarto-EPUB2Test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: bookDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: bookDir) }

        let metaInf = bookDir.appendingPathComponent("META-INF", isDirectory: true)
        let ops = bookDir.appendingPathComponent("OPS", isDirectory: true)
        try FileManager.default.createDirectory(at: metaInf, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: ops, withIntermediateDirectories: true)

        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OPS/book.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """.write(to: metaInf.appendingPathComponent("container.xml"), atomically: true, encoding: .utf8)

        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <package version="2.0" xmlns="http://www.idpf.org/2007/opf">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>Essays on Quiet Software</dc:title>
            <dc:language>en-US</dc:language>
          </metadata>
          <manifest>
            <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
            <item id="ch1" href="part1.xhtml" media-type="application/xhtml+xml"/>
            <item id="ch2" href="part2.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine toc="ncx">
            <itemref idref="ch1"/>
            <itemref idref="ch2"/>
          </spine>
        </package>
        """.write(to: ops.appendingPathComponent("book.opf"), atomically: true, encoding: .utf8)

        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
          <navMap>
            <navPoint id="np1" playOrder="1">
              <navLabel><text>Part One</text></navLabel>
              <content src="part1.xhtml"/>
              <navPoint id="np2" playOrder="2">
                <navLabel><text>Section 1.1</text></navLabel>
                <content src="part2.xhtml"/>
              </navPoint>
            </navPoint>
          </navMap>
        </ncx>
        """.write(to: ops.appendingPathComponent("toc.ncx"), atomically: true, encoding: .utf8)

        try """
        <html xmlns="http://www.w3.org/1999/xhtml"><body>
          <h1>Part One</h1>
          <p>Calm interfaces respect attention and keep tools unobtrusive.</p>
        </body></html>
        """.write(to: ops.appendingPathComponent("part1.xhtml"), atomically: true, encoding: .utf8)

        try """
        <html xmlns="http://www.w3.org/1999/xhtml"><body>
          <h2>Section 1.1</h2>
          <p>Offline neural narration works reliably without cloud latency.</p>
        </body></html>
        """.write(to: ops.appendingPathComponent("part2.xhtml"), atomically: true, encoding: .utf8)

        let parsed = try EPUBParser().parseExtractedDirectory(at: bookDir)

        #expect(parsed.title == "Essays on Quiet Software")
        #expect(parsed.language == .english)
        #expect(parsed.totalChapters == 2)
        #expect(parsed.outline.count == 1)
        #expect(parsed.outline.first?.title == "Part One")
        #expect(parsed.outline.first?.children.count == 1)
        #expect(parsed.outline.first?.children.first?.title == "Section 1.1")
    }

    @Test("TextFileImporter copies EPUB, Markdown, and Latin-1 TXT to local storage and deletes cleanly")
    func textFileImporterStoresAndCleansUpFiles() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("Quarto-ImporterTest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let epubsDir = tempRoot.appendingPathComponent("EPUBs", isDirectory: true)
        let textsDir = tempRoot.appendingPathComponent("Texts", isDirectory: true)
        let importer = TextFileImporter(epubsDirectory: epubsDir, textsDirectory: textsDir)

        // 1. Markdown import
        let mdURL = tempRoot.appendingPathComponent("notes.md")
        try "# Morning Notes\n\nFocus on **clarity** and speed.".write(to: mdURL, atomically: true, encoding: .utf8)
        let mdResult = try importer.importTextFile(from: mdURL)
        #expect(mdResult.sourceType == .markdown)
        #expect(mdResult.title == "Morning Notes")
        #expect(mdResult.totalChunks >= 2)
        #expect(importer.loadStoredText(relativeFilename: mdResult.relativeFilename)?.contains("clarity") == true)

        importer.deleteTextFile(relativeFilename: mdResult.relativeFilename)
        #expect(importer.loadStoredText(relativeFilename: mdResult.relativeFilename) == nil)

        // 2. ISO-Latin-1 German .txt import fallback
        let txtURL = tempRoot.appendingPathComponent("brief.txt")
        let germanText = "Über die ruhige Straße führte der Weg nach München."
        let latin1Data = try #require(germanText.data(using: .isoLatin1))
        try latin1Data.write(to: txtURL)
        let txtResult = try importer.importTextFile(from: txtURL)
        #expect(txtResult.sourceType == .txt)
        #expect(txtResult.title == "brief")
        #expect(txtResult.rawText.contains("München"))
        #expect(txtResult.rawText.contains("Straße"))

        importer.deleteTextFile(relativeFilename: txtResult.relativeFilename)
        #expect(!FileManager.default.fileExists(atPath: importer.textFileURL(forRelativeFilename: txtResult.relativeFilename).path))

        // 3. EPUB import & delete
        let bookDir = tempRoot.appendingPathComponent("epub-src", isDirectory: true)
        let epubURL = tempRoot.appendingPathComponent("book.epub")
        try buildSampleEPUB3Directory(at: bookDir)
        try zipDirectory(bookDir, to: epubURL)

        let epubResult = try importer.importEPUB(from: epubURL)
        #expect(epubResult.title == "Der Prozess")
        #expect(epubResult.language == .german)
        #expect(epubResult.totalChapters == 2)
        let storedEPUB = importer.epubFileURL(forRelativeFilename: epubResult.relativeFilename)
        #expect(FileManager.default.fileExists(atPath: storedEPUB.path))

        importer.deleteEPUB(relativeFilename: epubResult.relativeFilename)
        #expect(!FileManager.default.fileExists(atPath: storedEPUB.path))
    }

    // MARK: - Test Fixture Helpers

    private func buildSampleEPUB3Directory(at bookDir: URL) throws {
        let metaInf = bookDir.appendingPathComponent("META-INF", isDirectory: true)
        let oebps = bookDir.appendingPathComponent("OEBPS", isDirectory: true)
        try FileManager.default.createDirectory(at: metaInf, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: oebps, withIntermediateDirectories: true)

        try "application/epub+zip".write(
            to: bookDir.appendingPathComponent("mimetype"),
            atomically: true,
            encoding: .utf8
        )

        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
          <rootfiles>
            <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
          </rootfiles>
        </container>
        """.write(to: metaInf.appendingPathComponent("container.xml"), atomically: true, encoding: .utf8)

        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <package version="3.0" xmlns="http://www.idpf.org/2007/opf">
          <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
            <dc:title>Der Prozess</dc:title>
            <dc:creator>Franz Kafka</dc:creator>
            <dc:language>de-DE</dc:language>
          </metadata>
          <manifest>
            <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
            <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
            <item id="ch2" href="ch2.xhtml" media-type="application/xhtml+xml"/>
          </manifest>
          <spine>
            <itemref idref="ch1"/>
            <itemref idref="ch2"/>
          </spine>
        </package>
        """.write(to: oebps.appendingPathComponent("content.opf"), atomically: true, encoding: .utf8)

        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
          <body>
            <nav epub:type="toc">
              <ol>
                <li><a href="ch1.xhtml">Verhaftung</a></li>
                <li><a href="ch2.xhtml">Erste Untersuchung</a></li>
              </ol>
            </nav>
          </body>
        </html>
        """.write(to: oebps.appendingPathComponent("nav.xhtml"), atomically: true, encoding: .utf8)

        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
          <body>
            <h1>Verhaftung</h1>
            <p>Auf dem langen Tisch lagen nur einige <em>abgegriffene</em> B&uuml;cher, deren Seiten vergilbt waren.</p>
            <p>&bdquo;Darf ich diese B&uuml;cher ansehen?&ldquo; fragte K. ruhig.</p>
          </body>
        </html>
        """.write(to: oebps.appendingPathComponent("ch1.xhtml"), atomically: true, encoding: .utf8)

        try """
        <?xml version="1.0" encoding="UTF-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml">
          <body>
            <h1>Erste Untersuchung</h1>
            <p>Am Sonntagmorgen machte sich K. auf den Weg in die Vorstadt.</p>
          </body>
        </html>
        """.write(to: oebps.appendingPathComponent("ch2.xhtml"), atomically: true, encoding: .utf8)
    }

    private func zipDirectory(_ sourceDir: URL, to archiveURL: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        process.currentDirectoryURL = sourceDir
        process.arguments = ["-q", "-r", archiveURL.path, "."]
        let errorPipe = Pipe()
        process.standardError = errorPipe
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }
}
