import Foundation
import PDFKit

/// Hierarchical table-of-contents node extracted from a PDF outline (`PDFDocument.outlineRoot`),
/// Markdown headings, or EPUB navigation (`nav` / `toc.ncx`).
struct OutlineNode: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let level: Int
    /// 0-based PDF page index, when backed by a PDF document.
    let pageIndex: Int?
    /// 0-based `TextChunk` index, when backed by a Markdown/EPUB/text document.
    let chunkIndex: Int?
    /// 0-based EPUB chapter index, when backed by an EPUB spine.
    let chapterIndex: Int?
    let children: [OutlineNode]

    init(
        id: String,
        title: String,
        level: Int,
        pageIndex: Int? = nil,
        chunkIndex: Int? = nil,
        chapterIndex: Int? = nil,
        children: [OutlineNode] = []
    ) {
        self.id = id
        self.title = title
        self.level = level
        self.pageIndex = pageIndex
        self.chunkIndex = chunkIndex
        self.chapterIndex = chapterIndex
        self.children = children
    }

    /// Right-aligned compact location label rendered in `.monospacedDigit()` in the Chapters tab.
    var locationLabel: String? {
        if let pageIndex {
            return "p. \(pageIndex + 1)"
        }
        if let chapterIndex {
            return "Ch. \(chapterIndex + 1)"
        }
        if let chunkIndex {
            return "§\(chunkIndex + 1)"
        }
        return nil
    }

    /// Flattens this node and all descendants in pre-order traversal.
    func flattened() -> [OutlineNode] {
        var result: [OutlineNode] = [self]
        for child in children {
            result.append(contentsOf: child.flattened())
        }
        return result
    }

    /// Filters a tree by `query`, keeping any node that matches or has a matching descendant.
    static func filtered(_ nodes: [OutlineNode], matching query: String) -> [OutlineNode] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nodes }

        var result: [OutlineNode] = []
        for node in nodes {
            let matchingChildren = filtered(node.children, matching: trimmed)
            let selfMatches = node.title.localizedCaseInsensitiveContains(trimmed)
            if selfMatches || !matchingChildren.isEmpty {
                result.append(
                    OutlineNode(
                        id: node.id,
                        title: node.title,
                        level: node.level,
                        pageIndex: node.pageIndex,
                        chunkIndex: node.chunkIndex,
                        chapterIndex: node.chapterIndex,
                        children: selfMatches && matchingChildren.isEmpty ? node.children : matchingChildren
                    )
                )
            }
        }
        return result
    }

    /// Resolves the deepest outline node whose location is at or before the current reading position.
    static func activeNode(
        in nodes: [OutlineNode],
        currentPageIndex: Int? = nil,
        currentChunkIndex: Int? = nil
    ) -> OutlineNode? {
        let flat = nodes.flatMap { $0.flattened() }
        guard !flat.isEmpty else { return nil }

        if let currentPageIndex {
            var best: OutlineNode?
            for node in flat {
                guard let nodePage = node.pageIndex else { continue }
                if nodePage <= currentPageIndex {
                    best = node
                }
            }
            if let best { return best }
        }

        if let currentChunkIndex {
            var best: OutlineNode?
            for node in flat {
                guard let nodeChunk = node.chunkIndex else { continue }
                if nodeChunk <= currentChunkIndex {
                    best = node
                }
            }
            if let best { return best }
        }

        return nil
    }
}

/// Extracts structured `OutlineNode` trees from PDFs and Markdown/plain-text heading streams.
enum DocumentOutlineExtractor {

    /// Recursively reads `PDFDocument.outlineRoot` into a `Sendable` `OutlineNode` tree.
    @MainActor
    static func extractPDFOutline(from pdfDocument: PDFDocument) -> [OutlineNode] {
        guard let root = pdfDocument.outlineRoot else { return [] }
        return extractPDFChildren(of: root, in: pdfDocument, level: 0, pathPrefix: "pdf")
    }

    @MainActor
    private static func extractPDFChildren(
        of parent: PDFOutline,
        in pdfDocument: PDFDocument,
        level: Int,
        pathPrefix: String
    ) -> [OutlineNode] {
        let count = parent.numberOfChildren
        guard count > 0 else { return [] }

        var nodes: [OutlineNode] = []
        nodes.reserveCapacity(count)

        for idx in 0..<count {
            guard let child = parent.child(at: idx) else { continue }
            let rawTitle = (child.label ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let nodeID = "\(pathPrefix).\(idx)"
            let pageIndex = resolvePageIndex(for: child, in: pdfDocument)
            let grandchildren = extractPDFChildren(
                of: child,
                in: pdfDocument,
                level: level + 1,
                pathPrefix: nodeID
            )

            guard !rawTitle.isEmpty || !grandchildren.isEmpty else { continue }

            nodes.append(
                OutlineNode(
                    id: nodeID,
                    title: rawTitle.isEmpty ? "Untitled Section" : rawTitle,
                    level: level,
                    pageIndex: pageIndex,
                    children: grandchildren
                )
            )
        }
        return nodes
    }

    @MainActor
    private static func resolvePageIndex(for outline: PDFOutline, in pdfDocument: PDFDocument) -> Int? {
        if let destinationPage = outline.destination?.page {
            let idx = pdfDocument.index(for: destinationPage)
            if idx != NSNotFound { return idx }
        }
        if let goTo = outline.action as? PDFActionGoTo,
           let actionPage = goTo.destination.page {
            let idx = pdfDocument.index(for: actionPage)
            if idx != NSNotFound { return idx }
        }
        return nil
    }

    /// Extracts ATX Markdown headings (`#`, `##`, `###`) from raw text and links each heading
    /// to its first matching `TextChunk` index. Used for Markdown documents and heading-structured notes.
    static func extractMarkdownHeadings(from rawText: String, chunks: [TextChunk]) -> [OutlineNode] {
        guard !rawText.isEmpty, !chunks.isEmpty else { return [] }

        let lines = rawText.components(separatedBy: .newlines)
        var rawHeadings: [(title: String, level: Int, chunkIndex: Int)] = []
        var searchStartChunk = 0

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("#") else { continue }

            var hashCount = 0
            for ch in trimmed {
                if ch == "#" {
                    hashCount += 1
                } else {
                    break
                }
            }
            guard hashCount >= 1, hashCount <= 3 else { continue }

            let afterHashes = trimmed.dropFirst(hashCount)
            guard afterHashes.first == " " || afterHashes.first == "\t" else { continue }

            let headingTitle = afterHashes
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !headingTitle.isEmpty else { continue }

            // Find the first chunk from searchStartChunk onward whose text contains the heading title.
            var matchedChunk = searchStartChunk
            for idx in searchStartChunk..<chunks.count {
                if chunks[idx].displayText.localizedCaseInsensitiveContains(headingTitle) {
                    matchedChunk = idx
                    searchStartChunk = idx
                    break
                }
            }

            rawHeadings.append((title: headingTitle, level: hashCount - 1, chunkIndex: matchedChunk))
        }

        return buildTree(from: rawHeadings)
    }

    /// Converts a flat sequence of `(title, level, chunkIndex)` headings into a nested tree.
    static func buildTree(from entries: [(title: String, level: Int, chunkIndex: Int)]) -> [OutlineNode] {
        guard !entries.isEmpty else { return [] }

        func buildSlice(start: Int, end: Int, prefix: String) -> [OutlineNode] {
            var nodes: [OutlineNode] = []
            var idx = start
            var sibling = 0

            while idx < end {
                let entry = entries[idx]
                let nodeID = "\(prefix).\(sibling)"
                sibling += 1

                var nextIdx = idx + 1
                while nextIdx < end && entries[nextIdx].level > entry.level {
                    nextIdx += 1
                }

                let children = buildSlice(
                    start: idx + 1,
                    end: nextIdx,
                    prefix: nodeID
                )

                nodes.append(
                    OutlineNode(
                        id: nodeID,
                        title: entry.title,
                        level: max(0, entry.level),
                        chunkIndex: entry.chunkIndex,
                        children: children
                    )
                )
                idx = nextIdx
            }
            return nodes
        }

        return buildSlice(start: 0, end: entries.count, prefix: "md")
    }
}
