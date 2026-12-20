import Foundation

/// Errors emitted while unpacking or parsing an EPUB 2 / EPUB 3 archive.
enum EPUBParseError: Error, LocalizedError, Sendable {
    case archiveUnpackFailed(String)
    case missingContainerXML
    case missingOPFPackage
    case noReadableChapters

    var errorDescription: String? {
        switch self {
        case .archiveUnpackFailed(let detail):
            return "Could not unpack the EPUB archive: \(detail)"
        case .missingContainerXML:
            return "This EPUB is missing META-INF/container.xml and could not be read."
        case .missingOPFPackage:
            return "Could not locate the EPUB package manifest (OPF)."
        case .noReadableChapters:
            return "No readable text chapters were found inside this EPUB."
        }
    }
}

/// Fully parsed EPUB book ready for offline editorial reading, Chapters TOC navigation, and TTS playback.
struct ParsedEPUBDocument: Sendable {
    let title: String
    let author: String?
    let language: TextLanguage
    let totalChapters: Int
    let chunks: [TextChunk]
    let chunkMetadata: [Int: ChunkDisplayMetadata]
    let outline: [OutlineNode]
    /// Maps 0-based spine chapter index -> chunk range inside `chunks`.
    let chapterChunkRanges: [Int: Range<Int>]
}

/// Native, dependency-free EPUB 2 & EPUB 3 parser.
/// Unpacks `.epub` archives into a temporary directory via `/usr/bin/unzip`, reads
/// `META-INF/container.xml`, OPF metadata/manifest/spine, EPUB 3 `nav` / EPUB 2 `toc.ncx`,
/// and extracts clean structured prose from XHTML chapters without leaving temp files behind.
struct EPUBParser: Sendable {
    private let chunker: TextChunker

    init(chunker: TextChunker = TextChunker()) {
        self.chunker = chunker
    }

    func parse(epubURL: URL) throws -> ParsedEPUBDocument {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("Quarto-EPUB-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer {
            try? FileManager.default.removeItem(at: tempRoot)
        }

        try unzipArchive(at: epubURL, to: tempRoot)
        return try parseExtractedDirectory(at: tempRoot, fallbackTitle: epubURL.deletingPathExtension().lastPathComponent)
    }

    /// Parses an already-extracted EPUB directory (useful for both `parse(epubURL:)` and unit tests).
    func parseExtractedDirectory(at rootURL: URL, fallbackTitle: String = "Untitled Book") throws -> ParsedEPUBDocument {
        let containerURL = rootURL.appendingPathComponent("META-INF/container.xml")
        guard FileManager.default.fileExists(atPath: containerURL.path),
              let containerData = try? Data(contentsOf: containerURL),
              let opfRelativePath = ContainerXMLParser.parseRootfilePath(from: containerData) else {
            throw EPUBParseError.missingContainerXML
        }

        let opfURL = rootURL.appendingPathComponent(opfRelativePath)
        guard FileManager.default.fileExists(atPath: opfURL.path),
              let opfData = try? Data(contentsOf: opfURL) else {
            throw EPUBParseError.missingOPFPackage
        }

        let opfDirectory = opfURL.deletingLastPathComponent()
        let package = OPFXMLParser.parse(from: opfData)

        // Resolve TOC entries from EPUB 3 nav or EPUB 2 NCX.
        var tocTitleByNormalizedHref: [String: String] = [:]
        var rawTOCNodes: [RawTOCNode] = []

        if let navItem = package.manifest.values.first(where: { $0.properties.contains("nav") }) {
            let navURL = opfDirectory.appendingPathComponent(navItem.href)
            if let navData = try? Data(contentsOf: navURL) {
                rawTOCNodes = NavXHTMLParser.parseTOC(
                    from: navData,
                    baseDirectory: navURL.deletingLastPathComponent(),
                    opfDirectory: opfDirectory
                )
            }
        }

        if rawTOCNodes.isEmpty {
            let ncxItem: OPFManifestItem? = {
                if let tocID = package.spineTOCID, let item = package.manifest[tocID] {
                    return item
                }
                return package.manifest.values.first(where: {
                    $0.mediaType.lowercased().contains("ncx") || $0.href.lowercased().hasSuffix(".ncx")
                })
            }()

            if let ncxItem {
                let ncxURL = opfDirectory.appendingPathComponent(ncxItem.href)
                if let ncxData = try? Data(contentsOf: ncxURL) {
                    rawTOCNodes = NCXXMLParser.parseTOC(
                        from: ncxData,
                        baseDirectory: ncxURL.deletingLastPathComponent(),
                        opfDirectory: opfDirectory
                    )
                }
            }
        }

        func collectTitles(_ nodes: [RawTOCNode]) {
            for node in nodes {
                if !node.normalizedHref.isEmpty && tocTitleByNormalizedHref[node.normalizedHref] == nil {
                    tocTitleByNormalizedHref[node.normalizedHref] = node.title
                }
                collectTitles(node.children)
            }
        }
        collectTitles(rawTOCNodes)

        // Extract structured blocks for each readable spine chapter.
        struct ChapterExtract {
            let chapterIndex: Int
            let title: String
            let normalizedHref: String
            let blocks: [StructuredBlock]
        }

        var chapterExtracts: [ChapterExtract] = []
        var hrefToChapterIndex: [String: Int] = [:]

        for itemRef in package.spine where itemRef.isLinear {
            guard let manifestItem = package.manifest[itemRef.idref] else { continue }
            // Skip nav documents or non-HTML spine entries.
            if manifestItem.properties.contains("nav") && package.spine.count > 1 {
                continue
            }
            let lowerMedia = manifestItem.mediaType.lowercased()
            let lowerHref = manifestItem.href.lowercased()
            let isHTML = lowerMedia.contains("html") || lowerMedia.contains("xml")
                || lowerHref.hasSuffix(".xhtml") || lowerHref.hasSuffix(".html") || lowerHref.hasSuffix(".htm")
            guard isHTML else { continue }

            let chapterURL = opfDirectory.appendingPathComponent(manifestItem.href)
            guard let chapterData = try? Data(contentsOf: chapterURL) else { continue }
            let htmlString = decodeTextData(chapterData)
            let normalizedHref = normalizeRelativePath(chapterURL, relativeTo: opfDirectory)

            let parsedBlocks = XHTMLContentExtractor.extractBlocks(from: htmlString)
            guard !parsedBlocks.isEmpty else { continue }

            let chapterIdx = chapterExtracts.count
            let headingFromHTML = parsedBlocks.first(where: {
                $0.style == .heading1 || $0.style == .heading2 || $0.style == .heading3
            })?.text

            let resolvedChapterTitle = tocTitleByNormalizedHref[normalizedHref]
                ?? headingFromHTML
                ?? "Chapter \(chapterIdx + 1)"

            // Avoid duplicating the chapter title if the first HTML block already equals it.
            let taggedBlocks = parsedBlocks.map { block in
                StructuredBlock(
                    style: block.style,
                    text: block.text,
                    inlineRuns: block.inlineRuns,
                    chapterIndex: chapterIdx,
                    chapterTitle: resolvedChapterTitle
                )
            }

            chapterExtracts.append(
                ChapterExtract(
                    chapterIndex: chapterIdx,
                    title: resolvedChapterTitle,
                    normalizedHref: normalizedHref,
                    blocks: taggedBlocks
                )
            )
            hrefToChapterIndex[normalizedHref] = chapterIdx
        }

        guard !chapterExtracts.isEmpty else {
            throw EPUBParseError.noReadableChapters
        }

        var allBlocks: [StructuredBlock] = []
        var chapterBlockRanges: [Int: Range<Int>] = [:]
        for chapter in chapterExtracts {
            let start = allBlocks.count
            allBlocks.append(contentsOf: chapter.blocks)
            chapterBlockRanges[chapter.chapterIndex] = start..<allBlocks.count
        }

        let built = StructuredChunkBuilder.build(from: allBlocks, chunker: chunker)
        guard !built.chunks.isEmpty else {
            throw EPUBParseError.noReadableChapters
        }

        // Compute per-chapter chunk ranges.
        var chapterChunkRanges: [Int: Range<Int>] = [:]
        for chapter in chapterExtracts {
            guard let blockRange = chapterBlockRanges[chapter.chapterIndex] else { continue }
            let chapterChunkIndices = blockRange.compactMap { built.blockFirstChunkIndex[$0] }
            guard let firstChunk = chapterChunkIndices.min() else { continue }
            // Find end chunk by scanning forward until metadata leaves this chapter.
            var endChunk = firstChunk + 1
            while endChunk < built.chunks.count,
                  built.metadata[endChunk]?.chapterIndex == chapter.chapterIndex {
                endChunk += 1
            }
            chapterChunkRanges[chapter.chapterIndex] = firstChunk..<endChunk
        }

        // Build OutlineNode tree from TOC (falling back to linear chapter list).
        let outline: [OutlineNode]
        if !rawTOCNodes.isEmpty {
            let mapped = mapTOCNodes(
                rawTOCNodes,
                hrefToChapterIndex: hrefToChapterIndex,
                chapterChunkRanges: chapterChunkRanges,
                level: 0,
                prefix: "epub"
            )
            outline = mapped.isEmpty ? linearChapterOutline(chapters: chapterExtracts.map { ($0.chapterIndex, $0.title) }, chapterChunkRanges: chapterChunkRanges) : mapped
        } else {
            outline = linearChapterOutline(
                chapters: chapterExtracts.map { ($0.chapterIndex, $0.title) },
                chapterChunkRanges: chapterChunkRanges
            )
        }

        let sampleText = allBlocks.prefix(40).map(\.text).joined(separator: " ")
        let resolvedLanguage = resolveLanguage(opfLanguageCode: package.languageCode, fallbackText: sampleText)
        let resolvedTitle = package.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? fallbackTitle.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            ?? "Untitled Book"

        return ParsedEPUBDocument(
            title: resolvedTitle,
            author: package.author?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            language: resolvedLanguage,
            totalChapters: chapterExtracts.count,
            chunks: built.chunks,
            chunkMetadata: built.metadata,
            outline: outline,
            chapterChunkRanges: chapterChunkRanges
        )
    }

    // MARK: - Helpers

    private func unzipArchive(at sourceURL: URL, to destinationURL: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-qq", "-o", sourceURL.path, "-d", destinationURL.path]

        let errorPipe = Pipe()
        process.standardError = errorPipe
        process.standardOutput = Pipe()

        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            throw EPUBParseError.archiveUnpackFailed(error.localizedDescription)
        }

        guard process.terminationStatus == 0 || process.terminationStatus == 1 else {
            let errData = errorPipe.fileHandleForReading.readDataToEndOfFile()
            let errMsg = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                ?? "unzip exited with status \(process.terminationStatus)"
            throw EPUBParseError.archiveUnpackFailed(errMsg)
        }
    }

    private func resolveLanguage(opfLanguageCode: String?, fallbackText: String) -> TextLanguage {
        if let raw = opfLanguageCode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
           !raw.isEmpty {
            if raw.hasPrefix("de") {
                return .german
            }
            if raw.hasPrefix("en") {
                return .english
            }
        }
        return LanguageDetector.detect(fallbackText)
    }

    private func mapTOCNodes(
        _ rawNodes: [RawTOCNode],
        hrefToChapterIndex: [String: Int],
        chapterChunkRanges: [Int: Range<Int>],
        level: Int,
        prefix: String
    ) -> [OutlineNode] {
        var result: [OutlineNode] = []
        for (idx, raw) in rawNodes.enumerated() {
            let nodeID = "\(prefix).\(idx)"
            let children = mapTOCNodes(
                raw.children,
                hrefToChapterIndex: hrefToChapterIndex,
                chapterChunkRanges: chapterChunkRanges,
                level: level + 1,
                prefix: nodeID
            )
            let chapterIdx = hrefToChapterIndex[raw.normalizedHref]
            let chunkIdx = chapterIdx.flatMap { chapterChunkRanges[$0]?.lowerBound }
                ?? children.first?.chunkIndex

            guard chunkIdx != nil || !children.isEmpty else { continue }
            result.append(
                OutlineNode(
                    id: nodeID,
                    title: raw.title,
                    level: level,
                    pageIndex: nil,
                    chunkIndex: chunkIdx,
                    chapterIndex: chapterIdx,
                    children: children
                )
            )
        }
        return result
    }

    private func linearChapterOutline(
        chapters: [(index: Int, title: String)],
        chapterChunkRanges: [Int: Range<Int>]
    ) -> [OutlineNode] {
        chapters.compactMap { chapter in
            guard let chunkStart = chapterChunkRanges[chapter.index]?.lowerBound else { return nil }
            return OutlineNode(
                id: "epub.ch.\(chapter.index)",
                title: chapter.title,
                level: 0,
                pageIndex: nil,
                chunkIndex: chunkStart,
                chapterIndex: chapter.index
            )
        }
    }

    private func decodeTextData(_ data: Data) -> String {
        if let utf8 = String(data: data, encoding: .utf8) { return utf8 }
        if let utf16 = String(data: data, encoding: .utf16) { return utf16 }
        if let latin1 = String(data: data, encoding: .isoLatin1) { return latin1 }
        return String(decoding: data, as: UTF8.self)
    }
}

// MARK: - Path Normalization

private func normalizeRelativePath(_ fileURL: URL, relativeTo baseDirectory: URL) -> String {
    let resolvedFile = fileURL.standardizedFileURL.path
    let resolvedBase = baseDirectory.standardizedFileURL.path
    let prefix = resolvedBase.hasSuffix("/") ? resolvedBase : resolvedBase + "/"
    if resolvedFile.hasPrefix(prefix) {
        return String(resolvedFile.dropFirst(prefix.count))
    }
    return fileURL.lastPathComponent
}

private func stripFragmentAndDecode(_ href: String) -> String {
    let withoutFragment = href.components(separatedBy: "#").first ?? href
    return withoutFragment.removingPercentEncoding ?? withoutFragment
}

// MARK: - Container XML Parser

private final class ContainerXMLParser: NSObject, XMLParserDelegate {
    private var rootfilePath: String?

    static func parseRootfilePath(from data: Data) -> String? {
        let delegate = ContainerXMLParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.rootfilePath
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let localName = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        if localName == "rootfile", rootfilePath == nil, let fullPath = attributeDict["full-path"] {
            rootfilePath = fullPath
        }
    }
}

// MARK: - OPF XML Parser

private struct OPFManifestItem {
    let id: String
    let href: String
    let mediaType: String
    let properties: Set<String>
}

private struct OPFSpineRef {
    let idref: String
    let isLinear: Bool
}

private struct OPFPackage {
    var title: String?
    var author: String?
    var languageCode: String?
    var spineTOCID: String?
    var manifest: [String: OPFManifestItem] = [:]
    var spine: [OPFSpineRef] = []
}

private final class OPFXMLParser: NSObject, XMLParserDelegate {
    private var package = OPFPackage()
    private var currentElement: String = ""
    private var textBuffer: String = ""

    static func parse(from data: Data) -> OPFPackage {
        let delegate = OPFXMLParser()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.package
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        currentElement = local
        textBuffer = ""

        switch local {
        case "item":
            guard let id = attributeDict["id"], let href = attributeDict["href"] else { return }
            let decodedHref = href.removingPercentEncoding ?? href
            let mediaType = attributeDict["media-type"] ?? ""
            let rawProps = attributeDict["properties"] ?? ""
            let props = Set(rawProps.split(separator: " ").map { String($0).lowercased() })
            package.manifest[id] = OPFManifestItem(
                id: id,
                href: decodedHref,
                mediaType: mediaType,
                properties: props
            )
        case "spine":
            package.spineTOCID = attributeDict["toc"]
        case "itemref":
            guard let idref = attributeDict["idref"] else { return }
            let linearAttr = (attributeDict["linear"] ?? "yes").lowercased()
            package.spine.append(OPFSpineRef(idref: idref, isLinear: linearAttr != "no"))
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        textBuffer.append(string)
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        let trimmed = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            switch local {
            case "title":
                if package.title == nil { package.title = trimmed }
            case "creator":
                if package.author == nil { package.author = trimmed }
            case "language":
                if package.languageCode == nil { package.languageCode = trimmed }
            default:
                break
            }
        }
        currentElement = ""
        textBuffer = ""
    }
}

// MARK: - Raw TOC Node + EPUB 3 Nav & EPUB 2 NCX Parsers

private struct RawTOCNode {
    let title: String
    let normalizedHref: String
    var children: [RawTOCNode]
}

private final class NCXXMLParser: NSObject, XMLParserDelegate {
    private let baseDirectory: URL
    private let opfDirectory: URL

    private final class MutableNavPoint {
        var title: String = ""
        var href: String = ""
        var children: [MutableNavPoint] = []

        func freeze() -> RawTOCNode {
            RawTOCNode(title: title, normalizedHref: href, children: children.map { $0.freeze() })
        }
    }

    private var roots: [MutableNavPoint] = []
    private var stack: [MutableNavPoint] = []
    private var insideNavLabelText = false
    private var textBuffer = ""

    init(baseDirectory: URL, opfDirectory: URL) {
        self.baseDirectory = baseDirectory
        self.opfDirectory = opfDirectory
    }

    static func parseTOC(from data: Data, baseDirectory: URL, opfDirectory: URL) -> [RawTOCNode] {
        let delegate = NCXXMLParser(baseDirectory: baseDirectory, opfDirectory: opfDirectory)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.roots.map { $0.freeze() }
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        switch local {
        case "navpoint":
            let node = MutableNavPoint()
            if let parent = stack.last {
                parent.children.append(node)
            } else {
                roots.append(node)
            }
            stack.append(node)
        case "text":
            insideNavLabelText = true
            textBuffer = ""
        case "content":
            if let src = attributeDict["src"], let current = stack.last {
                let clean = stripFragmentAndDecode(src)
                let resolvedURL = baseDirectory.appendingPathComponent(clean)
                current.href = normalizeRelativePath(resolvedURL, relativeTo: opfDirectory)
            }
        default:
            break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideNavLabelText {
            textBuffer.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        switch local {
        case "text":
            let cleaned = textBuffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty, let current = stack.last, current.title.isEmpty {
                current.title = cleaned
            }
            insideNavLabelText = false
            textBuffer = ""
        case "navpoint":
            _ = stack.popLast()
        default:
            break
        }
    }
}

private final class NavXHTMLParser: NSObject, XMLParserDelegate {
    private let baseDirectory: URL
    private let opfDirectory: URL

    private final class MutableEntry {
        var title: String = ""
        var href: String = ""
        var children: [MutableEntry] = []

        func freeze() -> RawTOCNode? {
            let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
            let frozenChildren = children.compactMap { $0.freeze() }
            guard !trimmed.isEmpty || !frozenChildren.isEmpty else { return nil }
            return RawTOCNode(
                title: trimmed.isEmpty ? "Section" : trimmed,
                normalizedHref: href,
                children: frozenChildren
            )
        }
    }

    private var insideTOCNav = false
    private var navDepth = 0
    private var foundAnyTOCNav = false
    private var roots: [MutableEntry] = []
    private var liStack: [MutableEntry] = []
    private var insideAnchor = false
    private var anchorBuffer = ""

    init(baseDirectory: URL, opfDirectory: URL) {
        self.baseDirectory = baseDirectory
        self.opfDirectory = opfDirectory
    }

    static func parseTOC(from data: Data, baseDirectory: URL, opfDirectory: URL) -> [RawTOCNode] {
        let delegate = NavXHTMLParser(baseDirectory: baseDirectory, opfDirectory: opfDirectory)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.roots.compactMap { $0.freeze() }
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        if local == "nav" {
            let epubType = (attributeDict["epub:type"] ?? attributeDict["type"] ?? "").lowercased()
            let role = (attributeDict["role"] ?? "").lowercased()
            if !foundAnyTOCNav && (epubType.contains("toc") || role.contains("doc-toc")) {
                insideTOCNav = true
                foundAnyTOCNav = true
                navDepth = 1
            } else if insideTOCNav {
                navDepth += 1
            }
            return
        }

        guard insideTOCNav else { return }

        if local == "li" {
            let entry = MutableEntry()
            if let parent = liStack.last {
                parent.children.append(entry)
            } else {
                roots.append(entry)
            }
            liStack.append(entry)
        } else if local == "a", let current = liStack.last {
            insideAnchor = true
            anchorBuffer = ""
            if let href = attributeDict["href"], current.href.isEmpty {
                let clean = stripFragmentAndDecode(href)
                let resolvedURL = baseDirectory.appendingPathComponent(clean)
                current.href = normalizeRelativePath(resolvedURL, relativeTo: opfDirectory)
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if insideTOCNav && insideAnchor {
            anchorBuffer.append(string)
        }
    }

    func parser(
        _ parser: XMLParser,
        didEndElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?
    ) {
        let local = elementName.components(separatedBy: ":").last?.lowercased() ?? elementName.lowercased()
        if local == "nav", insideTOCNav {
            navDepth -= 1
            if navDepth <= 0 {
                insideTOCNav = false
            }
            return
        }

        guard insideTOCNav else { return }

        if local == "a", insideAnchor {
            let cleaned = anchorBuffer
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if !cleaned.isEmpty, let current = liStack.last, current.title.isEmpty {
                current.title = cleaned
            }
            insideAnchor = false
            anchorBuffer = ""
        } else if local == "li" {
            _ = liStack.popLast()
        }
    }
}

// MARK: - HTML-Tolerant XHTML Block & Inline Extractor

enum XHTMLContentExtractor {
    private static let blockTags: Set<String> = [
        "h1", "h2", "h3", "h4", "h5", "h6",
        "p", "blockquote", "li", "pre", "div", "section", "article", "header", "dt", "dd"
    ]

    private static let ignoredSubtreeTags: Set<String> = [
        "head", "title", "style", "script", "noscript", "svg", "nav"
    ]

    static func extractBlocks(from html: String) -> [StructuredBlock] {
        var blocks: [StructuredBlock] = []

        var currentText = ""
        var currentRuns: [InlineStyleRun] = []
        var currentStyle: ReadingBlockStyle = .paragraph

        var ignoredDepth = 0
        var activeInlineStack: [(kind: InlineStyleKind, startUTF16: Int)] = []

        func flushCurrentBlock() {
            let trimmed = currentText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                currentText = ""
                currentRuns = []
                return
            }

            // Collapse runs of internal whitespace (except in code blocks) while adjusting inline run offsets cleanly.
            let finalized: (text: String, runs: [InlineStyleRun])
            if currentStyle == .codeBlock {
                finalized = (trimmed, [])
            } else {
                finalized = collapseWhitespacePreservingRuns(text: currentText, runs: currentRuns)
            }

            if !finalized.text.isEmpty {
                blocks.append(
                    StructuredBlock(
                        style: currentStyle,
                        text: finalized.text,
                        inlineRuns: finalized.runs
                    )
                )
            }
            currentText = ""
            currentRuns = []
            activeInlineStack.removeAll()
        }

        let chars = Array(html)
        let count = chars.count
        var i = 0

        while i < count {
            if chars[i] == "<" {
                // HTML comment <!-- ... -->
                if i + 3 < count && chars[i + 1] == "!" && chars[i + 2] == "-" && chars[i + 3] == "-" {
                    if let endComment = findCommentEnd(chars, from: i + 4) {
                        i = endComment
                        continue
                    }
                }

                // Locate closing '>'
                guard let closeGT = findTagEnd(chars, from: i + 1) else {
                    break
                }

                let rawTag = String(chars[(i + 1)..<closeGT]).trimmingCharacters(in: .whitespacesAndNewlines)
                i = closeGT + 1

                guard !rawTag.isEmpty, !rawTag.hasPrefix("!"), !rawTag.hasPrefix("?") else {
                    continue
                }

                let isClosing = rawTag.hasPrefix("/")
                let isSelfClosing = rawTag.hasSuffix("/")
                let tagBody = rawTag
                    .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    .trimmingCharacters(in: .whitespaces)
                let tagName = (tagBody.split(whereSeparator: { $0.isWhitespace || $0 == "/" }).first.map(String.init) ?? "")
                    .components(separatedBy: ":").last?
                    .lowercased() ?? ""

                guard !tagName.isEmpty else { continue }

                if ignoredSubtreeTags.contains(tagName) {
                    if !isSelfClosing {
                        if isClosing {
                            ignoredDepth = max(0, ignoredDepth - 1)
                        } else {
                            ignoredDepth += 1
                        }
                    }
                    continue
                }

                guard ignoredDepth == 0 else { continue }

                if tagName == "br" {
                    if !currentText.isEmpty && !currentText.hasSuffix(" ") {
                        currentText.append(" ")
                    }
                    continue
                }

                if blockTags.contains(tagName) {
                    if isClosing {
                        flushCurrentBlock()
                        currentStyle = .paragraph
                    } else if !isSelfClosing {
                        flushCurrentBlock()
                        currentStyle = styleForTag(tagName)
                    }
                    continue
                }

                // Inline emphasis tags
                if let inlineKind = inlineStyleForTag(tagName), !isSelfClosing {
                    if isClosing {
                        if let matchIdx = activeInlineStack.lastIndex(where: { $0.kind == inlineKind }) {
                            let startOffset = activeInlineStack[matchIdx].startUTF16
                            activeInlineStack.remove(at: matchIdx)
                            let length = currentText.utf16.count - startOffset
                            if length > 0 {
                                currentRuns.append(
                                    InlineStyleRun(
                                        range: UTF16Range(location: startOffset, length: length),
                                        kind: inlineKind
                                    )
                                )
                            }
                        }
                    } else {
                        activeInlineStack.append((kind: inlineKind, startUTF16: currentText.utf16.count))
                    }
                }
            } else {
                // Collect raw text until next '<'
                let textStart = i
                while i < count && chars[i] != "<" {
                    i += 1
                }
                guard ignoredDepth == 0 else { continue }
                let segment = String(chars[textStart..<i])
                let decoded = decodeHTMLEntities(segment)
                currentText.append(decoded)
            }
        }

        flushCurrentBlock()
        return blocks
    }

    private static func styleForTag(_ tag: String) -> ReadingBlockStyle {
        switch tag {
        case "h1": .heading1
        case "h2": .heading2
        case "h3", "h4", "h5", "h6": .heading3
        case "blockquote": .blockquote
        case "li": .listItem
        case "pre": .codeBlock
        default: .paragraph
        }
    }

    private static func inlineStyleForTag(_ tag: String) -> InlineStyleKind? {
        switch tag {
        case "strong", "b": .bold
        case "em", "i", "cite": .italic
        case "code", "tt", "kbd": .code
        default: nil
        }
    }

    private static func findCommentEnd(_ chars: [Character], from start: Int) -> Int? {
        var idx = start
        while idx + 2 < chars.count {
            if chars[idx] == "-" && chars[idx + 1] == "-" && chars[idx + 2] == ">" {
                return idx + 3
            }
            idx += 1
        }
        return chars.count
    }

    private static func findTagEnd(_ chars: [Character], from start: Int) -> Int? {
        var idx = start
        var quote: Character?
        while idx < chars.count {
            let ch = chars[idx]
            if let activeQuote = quote {
                if ch == activeQuote { quote = nil }
            } else {
                if ch == "\"" || ch == "'" {
                    quote = ch
                } else if ch == ">" {
                    return idx
                }
            }
            idx += 1
        }
        return nil
    }

    private static func collapseWhitespacePreservingRuns(
        text: String,
        runs: [InlineStyleRun]
    ) -> (text: String, runs: [InlineStyleRun]) {
        let utf16 = Array(text.utf16)
        guard !utf16.isEmpty else { return ("", []) }

        // Build UTF-16 index mapping from original offsets -> collapsed offsets.
        var offsetMap = [Int](repeating: 0, count: utf16.count + 1)
        var collapsedUnits: [UInt16] = []
        collapsedUnits.reserveCapacity(utf16.count)

        var lastWasSpace = true // trims leading whitespace automatically
        for idx in 0..<utf16.count {
            offsetMap[idx] = collapsedUnits.count
            let unit = utf16[idx]
            let isWhitespace = unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D || unit == 0xA0
            if isWhitespace {
                if !lastWasSpace {
                    collapsedUnits.append(0x20)
                    lastWasSpace = true
                }
            } else {
                collapsedUnits.append(unit)
                lastWasSpace = false
            }
        }
        // Trim trailing space if present.
        if collapsedUnits.last == 0x20 {
            collapsedUnits.removeLast()
        }
        offsetMap[utf16.count] = collapsedUnits.count

        let collapsedString = String(utf16CodeUnits: collapsedUnits, count: collapsedUnits.count)
        let maxLen = collapsedUnits.count
        var mappedRuns: [InlineStyleRun] = []
        for run in runs {
            let origStart = max(0, min(run.range.location, utf16.count))
            let origEnd = max(origStart, min(run.range.endLocation, utf16.count))
            let newStart = min(maxLen, offsetMap[origStart])
            let newEnd = min(maxLen, offsetMap[origEnd])
            if newEnd > newStart {
                mappedRuns.append(
                    InlineStyleRun(
                        range: UTF16Range(location: newStart, length: newEnd - newStart),
                        kind: run.kind
                    )
                )
            }
        }
        return (collapsedString, mappedRuns)
    }

    static func decodeHTMLEntities(_ input: String) -> String {
        guard input.contains("&") else { return input }

        let namedEntities: [String: String] = [
            "amp": "&",
            "lt": "<",
            "gt": ">",
            "quot": "\"",
            "apos": "'",
            "nbsp": " ",
            "mdash": "—",
            "ndash": "–",
            "hellip": "…",
            "lsquo": "‘",
            "rsquo": "’",
            "ldquo": "“",
            "rdquo": "”",
            "bdquo": "„",
            "sbquo": "‚",
            "laquo": "«",
            "raquo": "»",
            "shy": "",
            "copy": "©",
            "auml": "ä", "ouml": "ö", "uuml": "ü",
            "Auml": "Ä", "Ouml": "Ö", "Uuml": "Ü",
            "szlig": "ß"
        ]

        let chars = Array(input)
        let count = chars.count
        var result = ""
        result.reserveCapacity(count)
        var i = 0

        while i < count {
            if chars[i] == "&" {
                var semi = i + 1
                let limit = min(count, i + 12)
                while semi < limit && chars[semi] != ";" && chars[semi] != "&" {
                    semi += 1
                }
                if semi < limit && chars[semi] == ";" {
                    let entity = String(chars[(i + 1)..<semi])
                    if let replacement = namedEntities[entity] {
                        result.append(replacement)
                        i = semi + 1
                        continue
                    } else if entity.hasPrefix("#x") || entity.hasPrefix("#X"),
                              let codePoint = UInt32(entity.dropFirst(2), radix: 16),
                              let scalar = UnicodeScalar(codePoint) {
                        result.append(Character(scalar))
                        i = semi + 1
                        continue
                    } else if entity.hasPrefix("#"),
                              let codePoint = UInt32(entity.dropFirst(1), radix: 10),
                              let scalar = UnicodeScalar(codePoint) {
                        result.append(Character(scalar))
                        i = semi + 1
                        continue
                    }
                }
            }
            result.append(chars[i])
            i += 1
        }
        return result
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
