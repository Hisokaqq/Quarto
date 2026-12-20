import Foundation
import Testing
@testable import Quarto

@Suite("DocumentSearchService & OutlineNode")
struct DocumentSearchTests {
    private let searchService = DocumentSearchService()
    private let chunker = TextChunker()

    @Test("Matches case-insensitively and diacritic-insensitively across English and German text")
    func caseAndDiacriticInsensitiveSearch() {
        let text = "Our naive forecasts get a mean absolute error. Der Überblick über die Zeitreihen zeigt klare Muster."
        let chunks = chunker.chunk(text, applyFastStart: false)

        let forecastMatches = searchService.search(query: "FORECAST", in: chunks)
        #expect(forecastMatches.count == 1)
        #expect(forecastMatches[0].chunkIndex == 0)
        #expect(forecastMatches[0].wordIndex == 2)

        let germanMatches = searchService.search(query: "uberblick", in: chunks)
        #expect(germanMatches.count == 1)
        #expect(germanMatches[0].chunkIndex == 1)
        #expect(germanMatches[0].wordIndex == 1)
    }

    @Test("Finds multiple occurrences in a single sentence and across sentences in reading order")
    func multipleOccurrencesInReadingOrder() {
        let text = "Naive forecasts compare rail forecasts against bus forecasts. Another forecast improves accuracy."
        let chunks = chunker.chunk(text, applyFastStart: false)

        let matches = searchService.search(query: "forecast", in: chunks)
        #expect(matches.count == 4)
        #expect(matches[0].chunkIndex == 0)
        #expect(matches[1].chunkIndex == 0)
        #expect(matches[2].chunkIndex == 0)
        #expect(matches[3].chunkIndex == 1)
        #expect(matches[0].rangeInChunk.location < matches[1].rangeInChunk.location)
        #expect(matches[1].rangeInChunk.location < matches[2].rangeInChunk.location)
    }

    @Test("Filters PDF search by Current page scope and slices exact PDFWordSpan sub-ranges")
    func pdfCurrentPageScopeAndSpanSlicing() {
        let indexer = PDFDocumentIndexer()
        let indexed = indexer.indexPages([
            "Naive forecasts evaluate bus errors on page one.",
            "Improved forecasts reduce rail errors on page two."
        ])

        let allMatches = searchService.search(
            query: "forecast",
            in: indexed.chunks,
            scope: .allPages,
            currentPageIndex: 0
        )
        #expect(allMatches.count == 2)
        #expect(allMatches[0].pageIndex == 0)
        #expect(allMatches[1].pageIndex == 1)
        // "forecast" is 8 UTF-16 chars inside "forecasts" (9 chars) -> sliced span length should be 8.
        #expect(allMatches[0].pdfSpans.first?.length == 8)

        let pageTwoOnly = searchService.search(
            query: "forecast",
            in: indexed.chunks,
            scope: .currentPage,
            currentPageIndex: 1
        )
        #expect(pageTwoOnly.count == 1)
        #expect(pageTwoOnly[0].pageIndex == 1)
    }

    @Test("Returns empty matches for empty or whitespace queries")
    func emptyAndNoMatchQueries() {
        let chunks = chunker.chunk("Short sample paragraph.", applyFastStart: false)
        #expect(searchService.search(query: "", in: chunks).isEmpty)
        #expect(searchService.search(query: "   \n  ", in: chunks).isEmpty)
        #expect(searchService.search(query: "nonexistent", in: chunks).isEmpty)
    }

    @Test("OutlineNode filters recursively and resolves active chapter from page or chunk")
    func outlineFilteringAndActiveNode() {
        let tree: [OutlineNode] = [
            OutlineNode(
                id: "1",
                title: "Part I. Fundamentals",
                level: 0,
                pageIndex: 2,
                children: [
                    OutlineNode(id: "1.1", title: "Linear Models", level: 1, pageIndex: 10)
                ]
            ),
            OutlineNode(
                id: "2",
                title: "Part II. Neural Networks",
                level: 0,
                pageIndex: 100,
                children: [
                    OutlineNode(id: "2.1", title: "Processing Sequences", level: 1, pageIndex: 150),
                    OutlineNode(id: "2.2", title: "Forecasting a Time Series", level: 1, pageIndex: 162)
                ]
            )
        ]

        let filtered = OutlineNode.filtered(tree, matching: "time series")
        #expect(filtered.count == 1)
        #expect(filtered[0].id == "2")
        #expect(filtered[0].children.count == 1)
        #expect(filtered[0].children[0].id == "2.2")

        let activeOnPage155 = OutlineNode.activeNode(in: tree, currentPageIndex: 155)
        #expect(activeOnPage155?.id == "2.1")

        let activeOnPage170 = OutlineNode.activeNode(in: tree, currentPageIndex: 170)
        #expect(activeOnPage170?.id == "2.2")
    }
}
