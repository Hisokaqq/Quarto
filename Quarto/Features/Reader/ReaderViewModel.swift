import AppKit
import Foundation
import Observation
import PDFKit
import SwiftData

/// Sidebar navigation tabs matching the 3-way segmented control (`Library | Chapters | Bookmarks`).
enum SidebarTab: String, CaseIterable, Identifiable, Sendable {
    case library = "Library"
    case chapters = "Chapters"
    case bookmarks = "Bookmarks"

    var id: String { rawValue }
}

/// Ephemeral reading session opened when text is captured from another macOS app via the
/// global hotkey. Users can listen immediately and promote it to their SwiftData Library with one click.
struct QuickReadSession: Sendable, Equatable, Identifiable {
    let id: UUID
    let title: String
    let rawText: String
    let sourceAppName: String?
    let capturedAt: Date

    init(
        id: UUID = UUID(),
        title: String,
        rawText: String,
        sourceAppName: String? = nil,
        capturedAt: Date = Date()
    ) {
        self.id = id
        self.title = title
        self.rawText = rawText
        self.sourceAppName = sourceAppName
        self.capturedAt = capturedAt
    }
}

/// Central `@MainActor` coordinator binding SwiftData library items, Quick Read sessions,
/// PDF/text indexing, `SynthesisCoordinator`, `ModelManager`, `AppSettings`,
/// `GlobalHotkeyManager`, `SelectedTextCapturer`, `AppLifecycleObserver`, and macOS `NowPlayingController`.
@MainActor
@Observable
final class ReaderViewModel {
    let settings: AppSettings
    let modelManager: ModelManager
    let kokoroEngine: KokoroEngine
    let supertonicEngine: SupertonicEngine
    let systemFallbackEngine: SystemFallbackEngine
    let audioOutput: AudioOutputEngine
    let coordinator: SynthesisCoordinator
    let nowPlaying: NowPlayingController
    let pdfImporter: PDFImporter
    let textFileImporter: TextFileImporter
    let ocrSidecarStore: OCRSidecarStore
    let visionOCRService: VisionOCRService
    let hotkeyManager: GlobalHotkeyManager
    let textCapturer: SelectedTextCapturer
    let lifecycleObserver: AppLifecycleObserver

    private let chunker = TextChunker()
    private let epubParser = EPUBParser()
    private let markdownParser = MarkdownParser()
    private let searchService = DocumentSearchService()

    // MARK: - Observed UI State

    var activeDocument: LibraryDocument?
    var quickReadSession: QuickReadSession?
    var selectedDocumentID: UUID?
    var activePDFDocument: PDFDocument?
    var indexedPDF: IndexedPDFDocument?
    var chunks: [TextChunk] = []
    var chunkMetadata: [Int: ChunkDisplayMetadata] = [:]
    var epubChapterRanges: [Int: Range<Int>] = [:]
    var documentLanguage: TextLanguage = .english

    var snapshot: PlaybackSnapshot = .idle
    var modelStates: [LocalTTSModelID: ModelDownloadState] = [:]

    var isLoadingDocument: Bool = false
    var inlineErrorMessage: String?
    var showAccessibilityPermissionBanner: Bool = false
    var hotkeyRegistrationError: String?
    var pendingPasswordPDFURL: URL?
    var passwordPromptError: String?

    var autoScrollPaused: Bool = false
    var scrollToActiveTrigger: Int = 0
    var currentPDFPageNumber: Int = 1 {
        didSet {
            if currentPDFPageNumber != oldValue {
                refreshActiveOutlineNode()
                if isSearchBarPresented && searchScope == .currentPage {
                    runDocumentSearch(scrollToFirst: false)
                }
            }
        }
    }
    var pdfScalePercentage: Int = 100

    /// Active sidebar tab (`Library | Chapters | Bookmarks`).
    var activeSidebarTab: SidebarTab = .library
    /// Whether the PDF `OCR ▾` toolbar popover is presented.
    var showingOCRPopover: Bool = false

    // MARK: - On-Device Apple Vision OCR State

    var ocrLanguageOption: OCRLanguageOption = .auto
    var ocrLayerSource: OCRTextLayerSource = .originalPDF
    var cachedOCRPages: [Int: OCRPageResult] = [:]
    var isRunningOCR: Bool = false
    var ocrCompletedPages: Int = 0
    var ocrTotalPages: Int = 0
    var ocrCurrentPageNumber: Int = 1
    var dismissedSplitTextPages: Set<Int> = []
    private var nativePDFPageStrings: [String] = []
    private var activeOCRTask: Task<Void, Never>?

    // MARK: - Chapters Outline State

    var documentOutline: [OutlineNode] = []
    var activeOutlineNodeID: String?
    var scrollToPDFPageTarget: Int?
    var scrollToPDFPageTrigger: Int = 0
    var scrollToChunkTarget: Int?
    var scrollToChunkTrigger: Int = 0

    // MARK: - In-Document Search (`⌘F`) State

    var isSearchBarPresented: Bool = false
    var searchQuery: String = ""
    var searchScope: DocumentSearchScope = .allPages
    var searchMatches: [SearchMatch] = []
    var activeSearchMatchIndex: Int = 0
    var searchFocusTrigger: Int = 0
    var scrollToSearchSpanTarget: PDFWordSpan?
    var scrollToSearchSpanTrigger: Int = 0

    // MARK: - Bookmarks & Export State

    var activeDocumentBookmarks: [Bookmark] = []
    var showingExportMarkdownSheet: Bool = false
    var exportMarkdownInitialScope: MarkdownExportScope?
    var editingBookmark: Bookmark?

    /// Lightweight in-memory page-count cache keyed by `LibraryDocument.id` so sidebar cards
    /// can show PDF page counts without modifying the SwiftData schema.
    private var pdfPageCountCache: [UUID: Int] = [:]

    /// Cached cumulative word counts per chunk for lightweight Now Playing duration estimates.
    private var cumulativeWordsBeforeChunk: [Int] = []
    private var totalWordCount: Int = 0

    private var modelContext: ModelContext?
    private var snapshotStreamTask: Task<Void, Never>?
    private var modelStateStreamTask: Task<Void, Never>?
    private var lastObservedChunkIndex: Int = -1
    private var lastObservedPlayingState: Bool = false

    init(
        settings: AppSettings = AppSettings(),
        modelManager: ModelManager = ModelManager(),
        pdfImporter: PDFImporter = PDFImporter(),
        textFileImporter: TextFileImporter = TextFileImporter(),
        ocrSidecarStore: OCRSidecarStore = OCRSidecarStore(),
        visionOCRService: VisionOCRService = VisionOCRService()
    ) {
        self.settings = settings
        self.modelManager = modelManager
        self.pdfImporter = pdfImporter
        self.textFileImporter = textFileImporter
        self.ocrSidecarStore = ocrSidecarStore
        self.visionOCRService = visionOCRService

        let kokoro = KokoroEngine(modelManager: modelManager)
        let supertonic = SupertonicEngine(modelManager: modelManager)
        let fallback = SystemFallbackEngine()
        let audio = AudioOutputEngine()

        self.kokoroEngine = kokoro
        self.supertonicEngine = supertonic
        self.systemFallbackEngine = fallback
        self.audioOutput = audio
        self.coordinator = SynthesisCoordinator(
            engines: [
                .kokoro: kokoro,
                .supertonic3: supertonic
            ],
            audioOutput: audio,
            fallbackDriver: fallback,
            voiceConfig: settings.makeVoiceConfig(for: .english)
        )
        self.nowPlaying = NowPlayingController()
        self.hotkeyManager = GlobalHotkeyManager()
        self.textCapturer = SelectedTextCapturer()
        self.lifecycleObserver = AppLifecycleObserver()

        startObservers()
        configureNowPlaying()
        configureGlobalHotkey()
        configureLifecycleObserver()
    }

    func attachModelContext(_ context: ModelContext) {
        self.modelContext = context
        reloadActiveDocumentBookmarks()
    }

    // MARK: - Computed Display Metadata

    var activeTitle: String {
        quickReadSession?.title ?? activeDocument?.title ?? "No Document Open"
    }

    var hasActiveContent: Bool {
        (activeDocument != nil || quickReadSession != nil) && !chunks.isEmpty
    }

    var isCurrentSentenceBookmarked: Bool {
        guard activeDocument != nil, !chunks.isEmpty else { return false }
        let currentChunk = snapshot.activeChunkIndex
        return activeDocumentBookmarks.contains { $0.chunkIndex == currentChunk }
    }

    var bookmarkedChunkIndices: Set<Int> {
        Set(activeDocumentBookmarks.map(\.chunkIndex))
    }

    /// PDF coordinate span groups for all bookmarks in the active document.
    var bookmarkSpanGroups: [[PDFWordSpan]] {
        guard isViewingPDF, !activeDocumentBookmarks.isEmpty else { return [] }
        return activeDocumentBookmarks.compactMap { bookmark in
            spansForBookmark(bookmark)
        }
    }

    var activeSearchMatch: SearchMatch? {
        guard !searchMatches.isEmpty,
              activeSearchMatchIndex >= 0,
              activeSearchMatchIndex < searchMatches.count else {
            return nil
        }
        return searchMatches[activeSearchMatchIndex]
    }

    var searchMatchSpans: [PDFWordSpan] {
        guard isSearchBarPresented, isViewingPDF, !searchMatches.isEmpty else { return [] }
        return searchMatches.flatMap(\.pdfSpans)
    }

    var activeSearchMatchSpans: [PDFWordSpan] {
        guard isSearchBarPresented, isViewingPDF, let active = activeSearchMatch else { return [] }
        return active.pdfSpans
    }

    var currentHotkeyShortcut: GlobalHotkeyShortcut {
        GlobalHotkeyShortcut(
            keyCode: settings.hotkeyKeyCode,
            carbonModifiers: settings.hotkeyModifiers
        )
    }

    var isViewingPDF: Bool {
        activePDFDocument != nil && indexedPDF != nil
    }

    var isViewingEPUB: Bool {
        activeDocument?.sourceType == .epub && !chunks.isEmpty
    }

    var currentEPUBChapterIndex: Int? {
        guard isViewingEPUB else { return nil }
        let clampedChunk = max(0, min(snapshot.activeChunkIndex, chunks.count - 1))
        if let metaChapter = chunkMetadata[clampedChunk]?.chapterIndex {
            return metaChapter
        }
        return epubChapterRanges.first(where: { $0.value.contains(clampedChunk) })?.key
    }

    var activeDocumentHasOCR: Bool {
        (activeDocument?.hasVisionOCR ?? false) || !cachedOCRPages.isEmpty
    }

    var isCurrentPDFPageRecognized: Bool {
        guard isViewingPDF else { return false }
        let pageIndex = max(0, currentPDFPageNumber - 1)
        return cachedOCRPages[pageIndex] != nil
    }

    var showsScannedPDFBanner: Bool {
        guard isViewingPDF, !isRunningOCR else { return false }
        if chunks.isEmpty && cachedOCRPages.isEmpty {
            return true
        }
        let pageIndex = max(0, currentPDFPageNumber - 1)
        guard pageIndex < nativePDFPageStrings.count else { return false }
        if cachedOCRPages[pageIndex] != nil {
            return false
        }
        return OCRTextQualityHeuristic.isLikelyScannedPage(nativePDFPageStrings[pageIndex])
    }

    var showsSplitTextTip: Bool {
        guard isViewingPDF, !isRunningOCR, !showsScannedPDFBanner else { return false }
        let pageIndex = max(0, currentPDFPageNumber - 1)
        guard pageIndex < nativePDFPageStrings.count else { return false }
        guard !dismissedSplitTextPages.contains(pageIndex) else { return false }
        if cachedOCRPages[pageIndex] != nil && ocrLayerSource == .visionOCR {
            return false
        }
        return OCRTextQualityHeuristic.isLikelyBrokenTextLayer(nativePDFPageStrings[pageIndex])
    }

    var targetModelID: LocalTTSModelID {
        let config = settings.makeVoiceConfig(for: documentLanguage)
        return config.targetNeuralEngineKind == .supertonic3 ? .supertonic3V2 : .kokoroV3
    }

    var targetModelState: ModelDownloadState {
        modelStates[targetModelID] ?? .notDownloaded
    }

    var activeBackendBadgeText: String {
        let langBadge = documentLanguage.badgeText
        if snapshot.activeEngineKind == .systemFallback || !targetModelState.isDownloaded {
            if case .downloading(let progress, _) = targetModelState {
                let percent = Int((progress * 100).rounded())
                return "Downloading \(percent)%"
            }
            return "System · \(langBadge)"
        }
        return "\(snapshot.activeEngineKind.shortBadgeName) · \(langBadge)"
    }

    var progressReadout: String {
        guard !chunks.isEmpty else { return "0 / 0" }
        let current = min(chunks.count, max(1, snapshot.activeChunkIndex + 1))
        return "\(current.formatted()) / \(chunks.count.formatted())"
    }

    var progressFraction: Double {
        guard !chunks.isEmpty else { return 0 }
        if chunks.count == 1 {
            return snapshot.activeChunkIndex > 0 || snapshot.isFinished ? 1.0 : 0.0
        }
        let clamped = max(0, min(snapshot.activeChunkIndex, chunks.count - 1))
        return Double(clamped) / Double(chunks.count - 1)
    }

    var progressPercentage: Int {
        Int((progressFraction * 100).rounded())
    }

    var estimatedRemainingMinutes: Int {
        guard !chunks.isEmpty, totalWordCount > 0 else { return 0 }
        let clampedChunk = max(0, min(snapshot.activeChunkIndex, chunks.count - 1))
        let wordsBefore = clampedChunk < cumulativeWordsBeforeChunk.count
            ? cumulativeWordsBeforeChunk[clampedChunk]
            : 0
        let elapsedWords = wordsBefore + max(0, snapshot.activeWordIndex)
        let remainingWords = max(0, totalWordCount - elapsedWords)
        guard remainingWords > 0 else { return 0 }
        let wordsPerMinute = 155.0 * max(0.5, settings.playbackSpeed)
        return max(1, Int((Double(remainingWords) / wordsPerMinute).rounded(.up)))
    }

    /// Compact readout for the floating capsule: e.g., `"56% · 14m left"`.
    var capsuleProgressText: String {
        guard !chunks.isEmpty else { return "0%" }
        let minutes = estimatedRemainingMinutes
        if minutes > 0 {
            return "\(progressPercentage)% · \(minutes)m left"
        }
        return "\(progressPercentage)%"
    }

    /// Detailed readout for Clean Text / Markdown / EPUB unified toolbar:
    /// e.g., `"Ch. 3 / 10 · 32%"` for EPUBs or `"5 / 6 · 83% · 1 min left"` for text/Markdown.
    var cleanTextToolbarProgressText: String {
        guard !chunks.isEmpty else { return "0 / 0" }
        if isViewingEPUB,
           let totalChapters = activeDocument?.totalChapters,
           totalChapters > 0 {
            let ch = min(totalChapters, max(1, (currentEPUBChapterIndex ?? activeDocument?.lastChapterIndex ?? 0) + 1))
            return "Ch. \(ch) / \(totalChapters) · \(progressPercentage)%"
        }
        let minutes = estimatedRemainingMinutes
        if minutes > 0 {
            return "\(progressReadout) · \(progressPercentage)% · \(minutes) min left"
        }
        return "\(progressReadout) · \(progressPercentage)%"
    }

    /// Compact readout for Quick Read floating footer: e.g., `"2 / 4 · 50%"`.
    var quickReadProgressText: String {
        guard !chunks.isEmpty else { return "0 / 0 · 0%" }
        return "\(progressReadout) · \(progressPercentage)%"
    }

    var activePDFPageCount: Int {
        activePDFDocument?.pageCount ?? 0
    }

    /// Returns cached PDF page count using fast `CGPDFDocument` trailer inspection
    /// without altering the SwiftData schema.
    func pdfPageCount(for document: LibraryDocument) -> Int? {
        guard document.sourceType == .pdf else { return nil }
        if let cached = pdfPageCountCache[document.id] {
            return cached
        }
        if activeDocument?.id == document.id, let activePDFDocument {
            let count = activePDFDocument.pageCount
            pdfPageCountCache[document.id] = count
            return count
        }
        guard let relativeFilename = document.pdfRelativeFilename, !relativeFilename.isEmpty else {
            return nil
        }
        let fileURL = pdfImporter.fileURL(forRelativeFilename: relativeFilename)
        guard let cgPDF = CGPDFDocument(fileURL as CFURL) else { return nil }
        let count = cgPDF.numberOfPages
        pdfPageCountCache[document.id] = count
        return count
    }

    /// Lightweight estimated minutes left for a sidebar document card.
    func estimatedMinutesLeft(for document: LibraryDocument) -> Int {
        guard document.totalChunks > 0 else { return 0 }
        let remainingChunks = max(0, document.totalChunks - max(0, document.lastChunkIndex))
        guard remainingChunks > 0 else { return 0 }
        // Average ~18 words per sentence chunk at 155 WPM scaled by playback speed.
        let estimatedWords = Double(remainingChunks) * 18.0
        let wordsPerMinute = 155.0 * max(0.5, settings.playbackSpeed)
        return max(1, Int((estimatedWords / wordsPerMinute).rounded(.up)))
    }

    // MARK: - Document Opening & Creation

    func openDocument(_ document: LibraryDocument, autoPlay: Bool = false) async {
        // Persist progress of the previously open document before switching.
        persistProgress()
        cancelOCRScan()

        inlineErrorMessage = nil
        showAccessibilityPermissionBanner = false
        quickReadSession = nil
        isLoadingDocument = true
        autoScrollPaused = false
        showingOCRPopover = false
        dismissedSplitTextPages = []

        selectedDocumentID = document.id
        activeDocument = document
        document.lastOpenedAt = Date()

        let language = document.language
        documentLanguage = language

        switch document.sourceType {
        case .pdf:
            chunkMetadata = [:]
            epubChapterRanges = [:]

            guard let relativeFilename = document.pdfRelativeFilename, !relativeFilename.isEmpty else {
                isLoadingDocument = false
                cachedOCRPages = [:]
                nativePDFPageStrings = []
                ocrLayerSource = .originalPDF
                inlineErrorMessage = "This PDF entry is missing its stored file reference."
                return
            }

            let fileURL = pdfImporter.fileURL(forRelativeFilename: relativeFilename)
            guard FileManager.default.fileExists(atPath: fileURL.path),
                  let pdfDocument = PDFDocument(url: fileURL) else {
                isLoadingDocument = false
                cachedOCRPages = [:]
                nativePDFPageStrings = []
                ocrLayerSource = .originalPDF
                inlineErrorMessage = "The stored PDF copy could not be opened."
                return
            }

            // Extract raw page strings on main (PDFKit is AppKit-affiliated) and index cleanly.
            var pageStrings: [String] = []
            pageStrings.reserveCapacity(pdfDocument.pageCount)
            for idx in 0..<pdfDocument.pageCount {
                pageStrings.append(pdfDocument.page(at: idx)?.string ?? "")
            }
            nativePDFPageStrings = pageStrings

            let loadedCache = ocrSidecarStore.loadCache(forPDFRelativeFilename: relativeFilename)
            let loadedOCRPages = loadedCache?.pages ?? [:]
            cachedOCRPages = loadedOCRPages
            if let rawLang = loadedCache?.languageOptionRaw,
               let restoredOption = OCRLanguageOption(rawValue: rawLang) {
                ocrLanguageOption = restoredOption
            }
            let resolvedLayerSource: OCRTextLayerSource = loadedOCRPages.isEmpty ? .originalPDF : .visionOCR
            ocrLayerSource = resolvedLayerSource
            let preferredOCRPages: Set<Int> = resolvedLayerSource == .visionOCR ? Set(loadedOCRPages.keys) : []

            let indexed = await Task.detached(priority: .userInitiated) {
                PDFDocumentIndexer().indexHybridPages(
                    nativePageStrings: pageStrings,
                    ocrPages: loadedOCRPages,
                    preferOCRForPages: preferredOCRPages
                )
            }.value

            document.hasVisionOCR = !loadedOCRPages.isEmpty
            activePDFDocument = pdfDocument
            indexedPDF = indexed
            chunks = indexed.chunks
            currentPDFPageNumber = 1
            pdfScalePercentage = 100
            pdfPageCountCache[document.id] = pdfDocument.pageCount
            documentOutline = DocumentOutlineExtractor.extractPDFOutline(from: pdfDocument)

        case .epub:
            activePDFDocument = nil
            indexedPDF = nil
            cachedOCRPages = [:]
            nativePDFPageStrings = []
            ocrLayerSource = .originalPDF

            guard let relativeFilename = document.epubRelativeFilename, !relativeFilename.isEmpty else {
                isLoadingDocument = false
                chunkMetadata = [:]
                epubChapterRanges = [:]
                chunks = []
                documentOutline = []
                inlineErrorMessage = "This EPUB entry is missing its stored file reference."
                return
            }

            let fileURL = textFileImporter.epubFileURL(forRelativeFilename: relativeFilename)
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                isLoadingDocument = false
                chunkMetadata = [:]
                epubChapterRanges = [:]
                chunks = []
                documentOutline = []
                inlineErrorMessage = "The stored EPUB copy could not be found."
                return
            }

            let parser = self.epubParser
            do {
                let parsed = try await Task.detached(priority: .userInitiated) {
                    try parser.parse(epubURL: fileURL)
                }.value

                chunks = parsed.chunks
                chunkMetadata = parsed.chunkMetadata
                epubChapterRanges = parsed.chapterChunkRanges
                documentOutline = parsed.outline
                document.totalChapters = parsed.totalChapters
            } catch {
                isLoadingDocument = false
                chunkMetadata = [:]
                epubChapterRanges = [:]
                chunks = []
                documentOutline = []
                inlineErrorMessage = error.localizedDescription
                return
            }

        case .markdown:
            activePDFDocument = nil
            indexedPDF = nil
            cachedOCRPages = [:]
            nativePDFPageStrings = []
            ocrLayerSource = .originalPDF
            epubChapterRanges = [:]

            let storedText = document.textRelativeFilename.flatMap {
                textFileImporter.loadStoredText(relativeFilename: $0)
            }
            let sourceText = storedText ?? document.rawText ?? ""
            let parsed = markdownParser.parse(sourceText)
            chunks = parsed.chunks
            chunkMetadata = parsed.chunkMetadata
            documentOutline = parsed.outline

        case .txt, .paste, .hotkey:
            activePDFDocument = nil
            indexedPDF = nil
            cachedOCRPages = [:]
            nativePDFPageStrings = []
            ocrLayerSource = .originalPDF
            chunkMetadata = [:]
            epubChapterRanges = [:]

            let storedText = document.textRelativeFilename.flatMap {
                textFileImporter.loadStoredText(relativeFilename: $0)
            }
            let text = storedText ?? document.rawText ?? ""
            let builtChunks = chunker.chunk(text)
            chunks = builtChunks
            documentOutline = DocumentOutlineExtractor.extractMarkdownHeadings(from: text, chunks: builtChunks)
        }

        rebuildWordCountCache()
        reloadActiveDocumentBookmarks()
        if isSearchBarPresented {
            runDocumentSearch(scrollToFirst: false)
        } else {
            searchMatches = []
            activeSearchMatchIndex = 0
        }

        document.totalChunks = chunks.count
        let restoredChunk = chunks.isEmpty ? 0 : max(0, min(document.lastChunkIndex, chunks.count - 1))
        let maxWord = chunks.isEmpty ? 0 : max(0, chunks[restoredChunk].words.count - 1)
        let restoredWord = chunks.isEmpty ? 0 : max(0, min(document.lastWordIndex, maxWord))
        if document.sourceType == .epub {
            document.lastChapterIndex = chunkMetadata[restoredChunk]?.chapterIndex ?? document.lastChapterIndex ?? 0
        }

        lastObservedChunkIndex = restoredChunk
        refreshActiveOutlineNode(forChunkIndex: restoredChunk)

        await coordinator.setSpeed(settings.playbackSpeed)
        await coordinator.updateVoiceConfig(settings.makeVoiceConfig(for: language))
        await coordinator.loadDocument(
            chunks: chunks,
            language: language,
            initialChunkIndex: restoredChunk,
            initialWordIndex: restoredWord
        )

        isLoadingDocument = false
        try? modelContext?.save()
        refreshNowPlaying()

        if autoPlay && !chunks.isEmpty {
            await coordinator.play()
        } else {
            scrollToActiveTrigger &+= 1
        }
    }

    func createAndOpenTextDocument(
        title: String,
        text: String,
        languageOverride: TextLanguage? = nil,
        sourceType: DocumentSourceType = .paste,
        autoPlay: Bool = false
    ) async {
        let trimmedText = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedText.isEmpty else {
            inlineErrorMessage = "Cannot create an empty document."
            return
        }

        let resolvedTitle = Self.suggestedTitle(explicitTitle: title, text: trimmedText)
        let detectedLanguage = languageOverride ?? LanguageDetector.detect(trimmedText)
        let builtChunks = chunker.chunk(trimmedText)

        let document = LibraryDocument(
            title: resolvedTitle,
            sourceType: sourceType,
            rawText: trimmedText,
            language: detectedLanguage,
            lastChunkIndex: 0,
            lastWordIndex: 0,
            totalChunks: builtChunks.count
        )

        modelContext?.insert(document)
        try? modelContext?.save()

        await openDocument(document, autoPlay: autoPlay)
    }

    /// Unified file importer dispatching `.pdf`, `.epub`, `.md`/`.markdown`, and `.txt`.
    func importFile(from url: URL) async {
        let ext = url.pathExtension.lowercased()
        switch ext {
        case "pdf":
            await importPDF(from: url)
        case "epub":
            await importEPUB(from: url)
        case "md", "markdown", "mdown", "txt", "text":
            await importTextFile(from: url)
        default:
            inlineErrorMessage = TextFileImportError.unsupportedFormat(ext).localizedDescription
        }
    }

    func importEPUB(from url: URL) async {
        inlineErrorMessage = nil
        isLoadingDocument = true

        let importer = self.textFileImporter
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try importer.importEPUB(from: url)
            }.value

            let document = LibraryDocument(
                title: result.title,
                sourceType: .epub,
                epubRelativeFilename: result.relativeFilename,
                language: result.language,
                lastChunkIndex: 0,
                lastWordIndex: 0,
                totalChunks: result.totalChunks,
                totalChapters: result.totalChapters,
                lastChapterIndex: 0
            )

            modelContext?.insert(document)
            try? modelContext?.save()

            await openDocument(document, autoPlay: false)
        } catch {
            isLoadingDocument = false
            inlineErrorMessage = error.localizedDescription
        }
    }

    func importTextFile(from url: URL) async {
        inlineErrorMessage = nil
        isLoadingDocument = true

        let importer = self.textFileImporter
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try importer.importTextFile(from: url)
            }.value

            let document = LibraryDocument(
                title: result.title,
                sourceType: result.sourceType,
                textRelativeFilename: result.relativeFilename,
                rawText: result.rawText,
                language: result.language,
                lastChunkIndex: 0,
                lastWordIndex: 0,
                totalChunks: result.totalChunks
            )

            modelContext?.insert(document)
            try? modelContext?.save()

            await openDocument(document, autoPlay: false)
        } catch {
            isLoadingDocument = false
            inlineErrorMessage = error.localizedDescription
        }
    }

    func importPDF(from url: URL, password: String? = nil) async {
        inlineErrorMessage = nil
        passwordPromptError = nil
        isLoadingDocument = true

        let importer = self.pdfImporter
        do {
            let result = try await Task.detached(priority: .userInitiated) {
                try importer.importPDF(from: url, password: password)
            }.value

            pendingPasswordPDFURL = nil
            passwordPromptError = nil

            let document = LibraryDocument(
                title: result.title,
                sourceType: .pdf,
                pdfRelativeFilename: result.relativeFilename,
                rawText: nil,
                language: result.language,
                lastChunkIndex: 0,
                lastWordIndex: 0,
                totalChunks: result.indexedDocument.chunks.count
            )

            modelContext?.insert(document)
            try? modelContext?.save()

            await openDocument(document, autoPlay: false)
        } catch let importError as PDFImportError {
            isLoadingDocument = false
            switch importError {
            case .passwordProtected(let lockedURL):
                pendingPasswordPDFURL = lockedURL
                passwordPromptError = nil
            case .incorrectPassword(let lockedURL):
                pendingPasswordPDFURL = lockedURL
                passwordPromptError = importError.localizedDescription
            default:
                pendingPasswordPDFURL = nil
                inlineErrorMessage = importError.localizedDescription
            }
        } catch {
            isLoadingDocument = false
            pendingPasswordPDFURL = nil
            inlineErrorMessage = error.localizedDescription
        }
    }

    func deleteDocuments(_ documents: [LibraryDocument]) async {
        guard !documents.isEmpty else { return }

        let deletedIDs = Set(documents.map(\.id))
        let deletingActive = documents.contains { $0.id == activeDocument?.id }
        if deletingActive {
            cancelOCRScan()
            await coordinator.stop()
            activeDocument = nil
            selectedDocumentID = nil
            activePDFDocument = nil
            indexedPDF = nil
            chunks = []
            chunkMetadata = [:]
            epubChapterRanges = [:]
            documentOutline = []
            activeOutlineNodeID = nil
            activeDocumentBookmarks = []
            cachedOCRPages = [:]
            nativePDFPageStrings = []
            ocrLayerSource = .originalPDF
            dismissedSplitTextPages = []
            showingOCRPopover = false
            dismissSearchBar()
            rebuildWordCountCache()
            nowPlaying.clear()
        }

        // Remove orphaned Bookmark records belonging to any deleted document.
        if let modelContext {
            let descriptor = FetchDescriptor<Bookmark>()
            if let existingBookmarks = try? modelContext.fetch(descriptor) {
                for bookmark in existingBookmarks where deletedIDs.contains(bookmark.documentID) {
                    modelContext.delete(bookmark)
                }
            }
        }

        for doc in documents {
            if doc.sourceType == .pdf {
                pdfImporter.deletePDF(relativeFilename: doc.pdfRelativeFilename)
                ocrSidecarStore.deleteCache(forPDFRelativeFilename: doc.pdfRelativeFilename)
            } else if doc.sourceType == .epub {
                textFileImporter.deleteEPUB(relativeFilename: doc.epubRelativeFilename)
            }
            if let textFilename = doc.textRelativeFilename {
                textFileImporter.deleteTextFile(relativeFilename: textFilename)
            }
            modelContext?.delete(doc)
        }

        try? modelContext?.save()
        reloadActiveDocumentBookmarks()
    }

    // MARK: - On-Device Apple Vision OCR

    func setOCRLayerSource(_ newSource: OCRTextLayerSource) {
        guard isViewingPDF, newSource != ocrLayerSource else { return }
        if newSource == .visionOCR && cachedOCRPages.isEmpty {
            return
        }
        ocrLayerSource = newSource
        Task {
            await rebuildActivePDFIndexForCurrentLayer(preserveCurrentPage: true)
        }
    }

    func dismissSplitTextTipForCurrentPage() {
        let pageIndex = max(0, currentPDFPageNumber - 1)
        dismissedSplitTextPages.insert(pageIndex)
    }

    func scanCurrentPDFPageWithOCR() {
        guard isViewingPDF, activePDFPageCount > 0 else { return }
        let pageIndex = max(0, min(currentPDFPageNumber - 1, activePDFPageCount - 1))
        startOCRScan(pageIndices: [pageIndex])
    }

    func scanAllPDFPagesWithOCR() {
        guard isViewingPDF, activePDFPageCount > 0 else { return }
        let allPages = Array(0..<activePDFPageCount)
        let uncachedPages = allPages.filter { cachedOCRPages[$0] == nil }
        let targetPages = uncachedPages.isEmpty ? allPages : uncachedPages
        startOCRScan(pageIndices: targetPages)
    }

    func cancelOCRScan() {
        activeOCRTask?.cancel()
        activeOCRTask = nil
        isRunningOCR = false
    }

    func clearCachedOCR() {
        cancelOCRScan()
        guard let activeDocument,
              activeDocument.sourceType == .pdf,
              let relativeFilename = activeDocument.pdfRelativeFilename else {
            return
        }

        ocrSidecarStore.deleteCache(forPDFRelativeFilename: relativeFilename)
        cachedOCRPages = [:]
        ocrLayerSource = .originalPDF
        dismissedSplitTextPages = []
        activeDocument.hasVisionOCR = false
        try? modelContext?.save()

        Task {
            await rebuildActivePDFIndexForCurrentLayer(preserveCurrentPage: true)
        }
    }

    private func startOCRScan(pageIndices: [Int]) {
        guard !pageIndices.isEmpty,
              let activeDocument,
              activeDocument.sourceType == .pdf,
              let relativeFilename = activeDocument.pdfRelativeFilename,
              !relativeFilename.isEmpty else {
            return
        }

        cancelOCRScan()
        inlineErrorMessage = nil

        let docID = activeDocument.id
        let pdfURL = pdfImporter.fileURL(forRelativeFilename: relativeFilename)
        let selectedLanguage = ocrLanguageOption
        let languageHint = documentLanguage
        let wasPreviouslyEmpty = chunks.isEmpty
        let service = visionOCRService

        isRunningOCR = true
        ocrCompletedPages = 0
        ocrTotalPages = pageIndices.count
        ocrCurrentPageNumber = (pageIndices.first ?? 0) + 1

        activeOCRTask = Task { [weak self] in
            var completedAnyPage = false
            do {
                _ = try await service.recognizePages(
                    pdfURL: pdfURL,
                    pageIndices: pageIndices,
                    languageOption: selectedLanguage,
                    documentLanguageHint: languageHint
                ) { [weak self] pageResult, completed, _ in
                    await MainActor.run {
                        guard let self, self.activeDocument?.id == docID else { return }
                        self.cachedOCRPages[pageResult.pageIndex] = pageResult
                        self.ocrCompletedPages = completed
                        if completed < pageIndices.count {
                            self.ocrCurrentPageNumber = pageIndices[completed] + 1
                        } else {
                            self.ocrCurrentPageNumber = pageResult.pageIndex + 1
                        }
                        self.ocrLayerSource = .visionOCR
                        self.activeDocument?.hasVisionOCR = true

                        let cache = OCRDocumentCache(
                            languageOptionRaw: selectedLanguage.rawValue,
                            pages: self.cachedOCRPages,
                            updatedAt: Date()
                        )
                        try? self.ocrSidecarStore.saveCache(
                            cache,
                            forPDFRelativeFilename: relativeFilename
                        )
                    }
                }
                completedAnyPage = true
            } catch is CancellationError {
                // Cooperative cancellation: preserve any pages already recognized & cached.
                completedAnyPage = await MainActor.run { [weak self] in
                    guard let self, self.activeDocument?.id == docID else { return false }
                    return self.ocrCompletedPages > 0
                }
            } catch {
                await MainActor.run { [weak self] in
                    guard let self, self.activeDocument?.id == docID else { return }
                    self.inlineErrorMessage = error.localizedDescription
                    completedAnyPage = self.ocrCompletedPages > 0
                }
            }

            await MainActor.run { [weak self] in
                guard let self, self.activeDocument?.id == docID else { return }
                self.isRunningOCR = false
                self.activeOCRTask = nil

                if completedAnyPage && !self.cachedOCRPages.isEmpty {
                    if wasPreviouslyEmpty {
                        switch selectedLanguage {
                        case .english:
                            self.documentLanguage = .english
                            self.activeDocument?.language = .english
                        case .german:
                            self.documentLanguage = .german
                            self.activeDocument?.language = .german
                        case .auto:
                            let sample = self.cachedOCRPages.values
                                .sorted { $0.pageIndex < $1.pageIndex }
                                .map(\.text)
                                .joined(separator: "\n")
                            if !sample.isEmpty {
                                let detected = LanguageDetector.detect(sample)
                                self.documentLanguage = detected
                                self.activeDocument?.language = detected
                            }
                        }
                    }
                    try? self.modelContext?.save()
                }
            }

            if completedAnyPage {
                await self?.rebuildActivePDFIndexForCurrentLayer(preserveCurrentPage: true)
            }
        }
    }

    private func rebuildActivePDFIndexForCurrentLayer(preserveCurrentPage: Bool) async {
        guard isViewingPDF, let activeDocument else { return }
        let docID = activeDocument.id
        let pageStrings = nativePDFPageStrings
        let ocrPages = cachedOCRPages
        let preferredOCRPages: Set<Int> = (ocrLayerSource == .visionOCR) ? Set(ocrPages.keys) : []
        let targetZeroPage = max(0, currentPDFPageNumber - 1)

        await coordinator.stop()

        let indexed = await Task.detached(priority: .userInitiated) {
            PDFDocumentIndexer().indexHybridPages(
                nativePageStrings: pageStrings,
                ocrPages: ocrPages,
                preferOCRForPages: preferredOCRPages
            )
        }.value

        guard self.activeDocument?.id == docID else { return }

        indexedPDF = indexed
        chunks = indexed.chunks
        rebuildWordCountCache()

        activeDocument.totalChunks = chunks.count
        activeDocument.hasVisionOCR = !ocrPages.isEmpty

        let targetChunk: Int
        if chunks.isEmpty {
            targetChunk = 0
        } else if preserveCurrentPage,
                  let exactPageChunk = chunks.firstIndex(where: { chunk in
                      chunk.pdfSpans.contains { $0.pageIndex == targetZeroPage }
                  }) {
            targetChunk = exactPageChunk
        } else if preserveCurrentPage,
                  let nextPageChunk = chunks.firstIndex(where: { chunk in
                      chunk.pdfSpans.contains { $0.pageIndex >= targetZeroPage }
                  }) {
            targetChunk = nextPageChunk
        } else {
            targetChunk = max(0, min(activeDocument.lastChunkIndex, chunks.count - 1))
        }

        lastObservedChunkIndex = targetChunk
        refreshActiveOutlineNode(forChunkIndex: targetChunk)

        await coordinator.setSpeed(settings.playbackSpeed)
        await coordinator.updateVoiceConfig(settings.makeVoiceConfig(for: documentLanguage))
        await coordinator.loadDocument(
            chunks: chunks,
            language: documentLanguage,
            initialChunkIndex: targetChunk,
            initialWordIndex: 0
        )

        if isSearchBarPresented {
            runDocumentSearch(scrollToFirst: false)
        }

        try? modelContext?.save()
        refreshNowPlaying()
    }

    // MARK: - Chapters & Outline Navigation

    func jumpToOutlineNode(_ node: OutlineNode) {
        activeOutlineNodeID = node.id
        autoScrollPaused = true

        if isViewingPDF, let pageIndex = node.pageIndex {
            scrollToPDFPageTarget = pageIndex
            scrollToPDFPageTrigger &+= 1
            currentPDFPageNumber = pageIndex + 1

            // When paused, move the playback cursor to the first sentence on or after this page
            // so pressing Play begins at the selected chapter.
            if !snapshot.isPlaying,
               let firstChunkIdx = chunks.firstIndex(where: { chunk in
                   chunk.pdfSpans.contains { $0.pageIndex >= pageIndex }
               }) {
                seek(toChunkIndex: firstChunkIdx, wordIndex: 0, autoPlay: false)
            }
        } else if let chunkIndex = node.chunkIndex, !chunks.isEmpty {
            let clamped = max(0, min(chunkIndex, chunks.count - 1))
            scrollToChunkTarget = clamped
            scrollToChunkTrigger &+= 1
            if !snapshot.isPlaying {
                seek(toChunkIndex: clamped, wordIndex: 0, autoPlay: false)
            }
        }
    }

    func refreshActiveOutlineNode(forChunkIndex chunkIndexOverride: Int? = nil) {
        guard !documentOutline.isEmpty else {
            activeOutlineNodeID = nil
            return
        }
        let pageIdx: Int? = isViewingPDF ? max(0, currentPDFPageNumber - 1) : nil
        let chunkIdx = chunkIndexOverride ?? snapshot.activeChunkIndex
        activeOutlineNodeID = OutlineNode.activeNode(
            in: documentOutline,
            currentPageIndex: pageIdx,
            currentChunkIndex: chunkIdx
        )?.id
    }

    func chapterTitle(forChunkIndex chunkIndex: Int, pageIndex: Int?) -> String? {
        guard !documentOutline.isEmpty else { return nil }
        return OutlineNode.activeNode(
            in: documentOutline,
            currentPageIndex: pageIndex,
            currentChunkIndex: chunkIndex
        )?.title
    }

    // MARK: - In-Document Search (⌘F)

    func presentSearchBar() {
        guard hasActiveContent else { return }
        isSearchBarPresented = true
        searchFocusTrigger &+= 1
        if !searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            runDocumentSearch(scrollToFirst: false)
        }
    }

    func dismissSearchBar() {
        isSearchBarPresented = false
        searchMatches = []
        activeSearchMatchIndex = 0
    }

    func updateSearchQuery(_ newQuery: String) {
        searchQuery = newQuery
        runDocumentSearch(scrollToFirst: true)
    }

    func updateSearchScope(_ newScope: DocumentSearchScope) {
        searchScope = newScope
        runDocumentSearch(scrollToFirst: true)
    }

    func runDocumentSearch(scrollToFirst: Bool) {
        let trimmed = searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !chunks.isEmpty else {
            searchMatches = []
            activeSearchMatchIndex = 0
            return
        }

        let currentZeroPage = isViewingPDF ? max(0, currentPDFPageNumber - 1) : nil
        let results = searchService.search(
            query: trimmed,
            in: chunks,
            scope: isViewingPDF ? searchScope : .allPages,
            currentPageIndex: currentZeroPage
        )
        searchMatches = results
        if results.isEmpty {
            activeSearchMatchIndex = 0
        } else if scrollToFirst || activeSearchMatchIndex >= results.count {
            activeSearchMatchIndex = 0
            if scrollToFirst {
                scrollToActiveSearchMatch()
            }
        }
    }

    func nextSearchMatch() {
        guard !searchMatches.isEmpty else { return }
        activeSearchMatchIndex = (activeSearchMatchIndex + 1) % searchMatches.count
        scrollToActiveSearchMatch()
    }

    func previousSearchMatch() {
        guard !searchMatches.isEmpty else { return }
        activeSearchMatchIndex = (activeSearchMatchIndex - 1 + searchMatches.count) % searchMatches.count
        scrollToActiveSearchMatch()
    }

    func scrollToActiveSearchMatch() {
        guard let match = activeSearchMatch else { return }
        autoScrollPaused = true
        if isViewingPDF, let firstSpan = match.pdfSpans.first {
            scrollToSearchSpanTarget = firstSpan
            scrollToSearchSpanTrigger &+= 1
        } else {
            scrollToChunkTarget = match.chunkIndex
            scrollToChunkTrigger &+= 1
        }
    }

    func readFromActiveSearchMatch() {
        guard let match = activeSearchMatch else { return }
        autoScrollPaused = false
        seek(toChunkIndex: match.chunkIndex, wordIndex: match.wordIndex, autoPlay: true)
    }

    // MARK: - Bookmarks & Markdown Export

    func reloadActiveDocumentBookmarks() {
        guard let modelContext, let activeDocID = activeDocument?.id else {
            activeDocumentBookmarks = []
            return
        }
        let descriptor = FetchDescriptor<Bookmark>(
            predicate: #Predicate<Bookmark> { $0.documentID == activeDocID },
            sortBy: [SortDescriptor(\.createdAt, order: .reverse)]
        )
        activeDocumentBookmarks = (try? modelContext.fetch(descriptor)) ?? []
    }

    func toggleBookmarkForCurrentSentence() {
        guard activeDocument != nil, !chunks.isEmpty else { return }
        let chunkIndex = max(0, min(snapshot.activeChunkIndex, chunks.count - 1))

        if let existing = activeDocumentBookmarks.first(where: { $0.chunkIndex == chunkIndex }) {
            deleteBookmark(existing)
            return
        }

        let chunk = chunks[chunkIndex]
        let pageIndex = chunk.pdfSpans.first?.pageIndex
        let endWord = max(0, chunk.words.count - 1)
        _ = createBookmark(
            chunkIndex: chunkIndex,
            startWordIndex: 0,
            endWordIndex: endWord,
            quoteText: chunk.displayText,
            pageIndex: pageIndex,
            note: ""
        )
    }

    @discardableResult
    func createBookmark(
        chunkIndex: Int,
        startWordIndex: Int,
        endWordIndex: Int,
        quoteText: String,
        pageIndex: Int? = nil,
        note: String = ""
    ) -> Bookmark? {
        guard let modelContext, let activeDocID = activeDocument?.id, !chunks.isEmpty else {
            return nil
        }

        let clampedChunk = max(0, min(chunkIndex, chunks.count - 1))
        let chunk = chunks[clampedChunk]
        let maxWord = max(0, chunk.words.count - 1)
        let clampedStart = max(0, min(startWordIndex, maxWord))
        let clampedEnd = max(clampedStart, min(endWordIndex, maxWord))

        let cleanedQuote = quoteText.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedQuote = cleanedQuote.isEmpty ? chunk.displayText : cleanedQuote

        let resolvedPage: Int? = pageIndex
            ?? chunk.words[clampedStart].pdfSpans.first?.pageIndex
            ?? chunk.pdfSpans.first?.pageIndex
        let resolvedChapter = chapterTitle(forChunkIndex: clampedChunk, pageIndex: resolvedPage)

        let bookmark = Bookmark(
            documentID: activeDocID,
            chunkIndex: clampedChunk,
            startWordIndex: clampedStart,
            endWordIndex: clampedEnd,
            pageIndex: resolvedPage,
            chapterTitle: resolvedChapter,
            quoteText: resolvedQuote,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines)
        )

        modelContext.insert(bookmark)
        try? modelContext.save()
        reloadActiveDocumentBookmarks()
        return bookmark
    }

    func updateBookmarkNote(_ bookmark: Bookmark, note: String) {
        bookmark.note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        try? modelContext?.save()
        reloadActiveDocumentBookmarks()
    }

    func deleteBookmark(_ bookmark: Bookmark) {
        modelContext?.delete(bookmark)
        try? modelContext?.save()
        reloadActiveDocumentBookmarks()
    }

    func jumpToBookmark(_ bookmark: Bookmark, in documents: [LibraryDocument]) {
        if activeDocument?.id == bookmark.documentID {
            autoScrollPaused = true
            let clampedChunk = chunks.isEmpty ? 0 : max(0, min(bookmark.chunkIndex, chunks.count - 1))
            if isViewingPDF, let firstSpan = spansForBookmark(bookmark)?.first {
                scrollToSearchSpanTarget = firstSpan
                scrollToSearchSpanTrigger &+= 1
            } else if isViewingPDF, let pageIdx = bookmark.pageIndex {
                scrollToPDFPageTarget = pageIdx
                scrollToPDFPageTrigger &+= 1
            } else {
                scrollToChunkTarget = clampedChunk
                scrollToChunkTrigger &+= 1
            }

            if !snapshot.isPlaying, !chunks.isEmpty {
                seek(toChunkIndex: clampedChunk, wordIndex: bookmark.startWordIndex, autoPlay: false)
            }
            return
        }

        // Cross-document bookmark jump from "All Books".
        guard let targetDocument = documents.first(where: { $0.id == bookmark.documentID }) else {
            return
        }
        Task {
            await openDocument(targetDocument, autoPlay: false)
            let clampedChunk = chunks.isEmpty ? 0 : max(0, min(bookmark.chunkIndex, chunks.count - 1))
            seek(toChunkIndex: clampedChunk, wordIndex: bookmark.startWordIndex, autoPlay: false)
            autoScrollPaused = false
            scrollToActiveTrigger &+= 1
        }
    }

    func openExportMarkdownSheet(scope: MarkdownExportScope? = nil) {
        exportMarkdownInitialScope = scope
        showingExportMarkdownSheet = true
    }

    func copyTextToPasteboard(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(trimmed, forType: .string)
    }

    func spansForBookmark(_ bookmark: Bookmark) -> [PDFWordSpan]? {
        guard bookmark.chunkIndex >= 0, bookmark.chunkIndex < chunks.count else { return nil }
        let words = chunks[bookmark.chunkIndex].words
        guard !words.isEmpty else { return nil }
        let start = max(0, min(bookmark.startWordIndex, words.count - 1))
        let end = max(start, min(bookmark.endWordIndex, words.count - 1))
        let spans = words[start...end].flatMap(\.pdfSpans)
        return spans.isEmpty ? nil : spans
    }

    // MARK: - Playback Controls

    func togglePlayPause() {
        Task {
            if snapshot.isPlaying {
                await pause()
            } else {
                await play()
            }
        }
    }

    func play() async {
        guard !chunks.isEmpty else { return }
        inlineErrorMessage = nil
        await coordinator.setSpeed(settings.playbackSpeed)
        await coordinator.updateVoiceConfig(settings.makeVoiceConfig(for: documentLanguage))
        await coordinator.play()
    }

    func pause() async {
        await coordinator.pause()
        persistProgress()
    }

    func stop() async {
        await coordinator.stop()
        persistProgress()
    }

    func seek(toChunkIndex chunkIndex: Int, wordIndex: Int = 0, autoPlay: Bool = true) {
        guard !chunks.isEmpty else { return }
        let clampedChunk = max(0, min(chunkIndex, chunks.count - 1))
        let maxWord = max(0, chunks[clampedChunk].words.count - 1)
        let clampedWord = max(0, min(wordIndex, maxWord))

        Task {
            await coordinator.seek(
                toChunkIndex: clampedChunk,
                wordIndex: clampedWord,
                autoPlay: autoPlay
            )
            persistProgress(chunkIndex: clampedChunk, wordIndex: clampedWord)
        }
    }

    func nextSentence() {
        guard !chunks.isEmpty else { return }
        let target = min(chunks.count - 1, snapshot.activeChunkIndex + 1)
        guard target != snapshot.activeChunkIndex else { return }
        seek(toChunkIndex: target, wordIndex: 0, autoPlay: snapshot.isPlaying)
    }

    func previousSentence() {
        guard !chunks.isEmpty else { return }
        if snapshot.activeWordIndex > 2 {
            // Restart current sentence if already past its first couple words.
            seek(toChunkIndex: snapshot.activeChunkIndex, wordIndex: 0, autoPlay: snapshot.isPlaying)
        } else {
            let target = max(0, snapshot.activeChunkIndex - 1)
            seek(toChunkIndex: target, wordIndex: 0, autoPlay: snapshot.isPlaying)
        }
    }

    func nextWord() {
        guard !chunks.isEmpty else { return }
        let chunkIdx = max(0, min(snapshot.activeChunkIndex, chunks.count - 1))
        let words = chunks[chunkIdx].words
        if snapshot.activeWordIndex + 1 < words.count {
            seek(toChunkIndex: chunkIdx, wordIndex: snapshot.activeWordIndex + 1, autoPlay: snapshot.isPlaying)
        } else if chunkIdx + 1 < chunks.count {
            seek(toChunkIndex: chunkIdx + 1, wordIndex: 0, autoPlay: snapshot.isPlaying)
        }
    }

    func previousWord() {
        guard !chunks.isEmpty else { return }
        let chunkIdx = max(0, min(snapshot.activeChunkIndex, chunks.count - 1))
        if snapshot.activeWordIndex > 0 {
            seek(toChunkIndex: chunkIdx, wordIndex: snapshot.activeWordIndex - 1, autoPlay: snapshot.isPlaying)
        } else if chunkIdx > 0 {
            let prevWords = chunks[chunkIdx - 1].words
            let lastWord = max(0, prevWords.count - 1)
            seek(toChunkIndex: chunkIdx - 1, wordIndex: lastWord, autoPlay: snapshot.isPlaying)
        }
    }

    func setSpeed(_ newSpeed: Double) {
        let clamped = max(AudioOutputEngine.minRate, min(AudioOutputEngine.maxRate, newSpeed))
        let rounded = (clamped * 20).rounded() / 20.0
        settings.playbackSpeed = rounded
        Task {
            await coordinator.setSpeed(rounded)
        }
    }

    func adjustSpeed(by delta: Double) {
        setSpeed(settings.playbackSpeed + delta)
    }

    func setDocumentLanguage(_ language: TextLanguage) {
        guard language != documentLanguage else { return }
        documentLanguage = language
        if let activeDocument {
            activeDocument.language = language
            try? modelContext?.save()
        }
        syncSettingsToCoordinator()
    }

    func syncSettingsToCoordinator() {
        let config = settings.makeVoiceConfig(for: documentLanguage)
        Task {
            await coordinator.updateVoiceConfig(config)
        }
    }

    func returnToPlayback() {
        autoScrollPaused = false
        scrollToActiveTrigger &+= 1
    }

    // MARK: - Persistence (Save-on-Advance / Seek / Pause / Disappear / Quit)

    func persistProgress(chunkIndex: Int? = nil, wordIndex: Int? = nil) {
        guard let activeDocument, !chunks.isEmpty else { return }
        let chunk = max(0, min(chunkIndex ?? snapshot.activeChunkIndex, chunks.count - 1))
        let maxWord = max(0, chunks[chunk].words.count - 1)
        let word = max(0, min(wordIndex ?? snapshot.activeWordIndex, maxWord))
        let resolvedChapter: Int? = (activeDocument.sourceType == .epub)
            ? (chunkMetadata[chunk]?.chapterIndex ?? activeDocument.lastChapterIndex)
            : activeDocument.lastChapterIndex

        if activeDocument.lastChunkIndex != chunk
            || activeDocument.lastWordIndex != word
            || activeDocument.totalChunks != chunks.count
            || activeDocument.lastChapterIndex != resolvedChapter {
            activeDocument.lastChunkIndex = chunk
            activeDocument.lastWordIndex = word
            activeDocument.totalChunks = chunks.count
            activeDocument.lastChapterIndex = resolvedChapter
            try? modelContext?.save()
        }
    }

    // MARK: - Model Downloads

    func downloadModel(_ model: LocalTTSModelID) {
        Task {
            do {
                try await modelManager.download(model)
            } catch is CancellationError {
                // User-cancelled download; state already updated by ModelManager.
            } catch {
                inlineErrorMessage = "Failed to download \(model.displayName): \(error.localizedDescription)"
            }
        }
    }

    func cancelModelDownload(_ model: LocalTTSModelID) {
        Task {
            await modelManager.cancelDownload(model)
        }
    }

    func deleteModel(_ model: LocalTTSModelID) {
        Task {
            do {
                try await modelManager.deleteModel(model)
            } catch {
                inlineErrorMessage = "Could not delete \(model.displayName): \(error.localizedDescription)"
            }
        }
    }

    // MARK: - Helpers

    static func suggestedTitle(explicitTitle: String, text: String) -> String {
        let trimmedExplicit = explicitTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedExplicit.isEmpty {
            return trimmedExplicit
        }
        let firstLine = text
            .components(separatedBy: .newlines)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "Untitled Note"

        if firstLine.count <= 60 {
            return firstLine
        }
        let prefix = String(firstLine.prefix(60))
        if let lastSpace = prefix.lastIndex(of: " "), prefix.distance(from: prefix.startIndex, to: lastSpace) > 25 {
            return String(prefix[..<lastSpace]) + "…"
        }
        return prefix + "…"
    }

    // MARK: - Private Wiring

    private func startObservers() {
        Task {
            await modelManager.registerUnloadHandler(for: .kokoroV3) { [kokoroEngine] in
                await kokoroEngine.unload()
            }
            await modelManager.registerUnloadHandler(for: .supertonic3V2) { [supertonicEngine] in
                await supertonicEngine.unload()
            }
        }

        snapshotStreamTask = Task { [weak self] in
            guard let self else { return }
            let stream = await self.coordinator.snapshotStream()
            for await nextSnapshot in stream {
                guard !Task.isCancelled else { break }
                self.handleSnapshotUpdate(nextSnapshot)
            }
        }

        modelStateStreamTask = Task { [weak self] in
            guard let self else { return }
            let stream = await self.modelManager.stateStream()
            for await nextStates in stream {
                guard !Task.isCancelled else { break }
                self.modelStates = nextStates
                self.refreshNowPlaying()
            }
        }
    }

    private func handleSnapshotUpdate(_ nextSnapshot: PlaybackSnapshot) {
        let chunkAdvanced = nextSnapshot.activeChunkIndex != lastObservedChunkIndex
        let pausedTransition = lastObservedPlayingState && !nextSnapshot.isPlaying

        snapshot = nextSnapshot
        lastObservedChunkIndex = nextSnapshot.activeChunkIndex
        lastObservedPlayingState = nextSnapshot.isPlaying

        if let error = nextSnapshot.lastErrorMessage, !error.isEmpty {
            // Surface errors quietly unless playback recovered cleanly on fallback.
            if !nextSnapshot.isPlaying {
                inlineErrorMessage = error
            }
        }

        if chunkAdvanced || pausedTransition || nextSnapshot.isFinished {
            persistProgress(
                chunkIndex: nextSnapshot.activeChunkIndex,
                wordIndex: nextSnapshot.activeWordIndex
            )
            if chunkAdvanced {
                refreshActiveOutlineNode(forChunkIndex: nextSnapshot.activeChunkIndex)
            }
        }

        refreshNowPlaying()
    }

    private func configureNowPlaying() {
        nowPlaying.configure(
            handlers: NowPlayingCommandHandlers(
                onPlay: { [weak self] in
                    guard let self else { return }
                    Task { await self.play() }
                },
                onPause: { [weak self] in
                    guard let self else { return }
                    Task { await self.pause() }
                },
                onTogglePlayPause: { [weak self] in
                    self?.togglePlayPause()
                },
                onNextSentence: { [weak self] in
                    self?.nextSentence()
                },
                onPreviousSentence: { [weak self] in
                    self?.previousSentence()
                }
            )
        )
    }

    private func rebuildWordCountCache() {
        cumulativeWordsBeforeChunk = []
        cumulativeWordsBeforeChunk.reserveCapacity(chunks.count)
        var running = 0
        for chunk in chunks {
            cumulativeWordsBeforeChunk.append(running)
            running += max(1, chunk.words.count)
        }
        totalWordCount = running
    }

    // MARK: - Global Hotkey & Quick Read Flow

    func updateGlobalHotkey(_ shortcut: GlobalHotkeyShortcut) {
        settings.hotkeyKeyCode = Int(shortcut.keyCode)
        settings.hotkeyModifiers = Int(shortcut.carbonModifiers)
        _ = hotkeyManager.reregister(shortcut: shortcut)
        hotkeyRegistrationError = hotkeyManager.lastRegistrationError
    }

    func resetGlobalHotkeyToDefault() {
        updateGlobalHotkey(.default)
    }

    func pauseGlobalHotkeyForRecording() {
        hotkeyManager.pauseRegistration()
    }

    func resumeGlobalHotkeyAfterRecording() {
        _ = hotkeyManager.reregister(shortcut: currentHotkeyShortcut)
        hotkeyRegistrationError = hotkeyManager.lastRegistrationError
    }

    func handleGlobalHotkeyTriggered() {
        Task {
            let result = await textCapturer.captureSelectedText()

            switch result {
            case .captured(let text, let sourceAppName):
                NSApp.activate()
                showAccessibilityPermissionBanner = false
                await openQuickRead(text: text, sourceAppName: sourceAppName)

            case .accessibilityPermissionRequired:
                bringAppToFront()
                showAccessibilityPermissionBanner = true

            case .noSelection(let sourceAppName):
                bringAppToFront()
                showAccessibilityPermissionBanner = false
                if let appName = sourceAppName, !appName.isEmpty {
                    inlineErrorMessage = "No selected text was found in \(appName). Highlight some text first and press \(currentHotkeyShortcut.symbolDisplayString)."
                } else {
                    inlineErrorMessage = "No selected text was found. Highlight some text first and press \(currentHotkeyShortcut.symbolDisplayString)."
                }
            }
        }
    }

    /// Loads captured text into an ephemeral Quick Read view and begins speaking immediately.
    func openQuickRead(text: String, sourceAppName: String? = nil) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        persistProgress()
        cancelOCRScan()

        inlineErrorMessage = nil
        showAccessibilityPermissionBanner = false
        isLoadingDocument = false
        autoScrollPaused = false
        showingOCRPopover = false

        activeDocument = nil
        selectedDocumentID = nil
        activePDFDocument = nil
        indexedPDF = nil
        cachedOCRPages = [:]
        nativePDFPageStrings = []
        ocrLayerSource = .originalPDF
        dismissedSplitTextPages = []
        chunkMetadata = [:]
        epubChapterRanges = [:]
        documentOutline = []
        activeOutlineNodeID = nil
        activeDocumentBookmarks = []
        dismissSearchBar()

        let detectedLanguage = LanguageDetector.detect(trimmed)
        let title = Self.suggestedTitle(explicitTitle: "", text: trimmed)
        let builtChunks = chunker.chunk(trimmed)

        quickReadSession = QuickReadSession(
            title: title,
            rawText: trimmed,
            sourceAppName: sourceAppName
        )
        documentLanguage = detectedLanguage
        chunks = builtChunks
        rebuildWordCountCache()
        lastObservedChunkIndex = 0

        await coordinator.setSpeed(settings.playbackSpeed)
        await coordinator.updateVoiceConfig(settings.makeVoiceConfig(for: detectedLanguage))
        await coordinator.loadDocument(
            chunks: builtChunks,
            language: detectedLanguage,
            initialChunkIndex: 0,
            initialWordIndex: 0
        )

        refreshNowPlaying()
        if !builtChunks.isEmpty {
            await coordinator.play()
        }
    }

    /// Promotes the active Quick Read session into a persistent SwiftData `LibraryDocument`
    /// at the exact current `(chunkIndex, wordIndex)` without interrupting playback.
    func saveQuickReadToLibrary() {
        guard let session = quickReadSession else { return }

        let clampedChunk = chunks.isEmpty ? 0 : max(0, min(snapshot.activeChunkIndex, chunks.count - 1))
        let maxWord = chunks.isEmpty ? 0 : max(0, chunks[clampedChunk].words.count - 1)
        let clampedWord = chunks.isEmpty ? 0 : max(0, min(snapshot.activeWordIndex, maxWord))

        let document = LibraryDocument(
            title: session.title,
            sourceType: .hotkey,
            pdfRelativeFilename: nil,
            rawText: session.rawText,
            language: documentLanguage,
            lastChunkIndex: clampedChunk,
            lastWordIndex: clampedWord,
            totalChunks: chunks.count
        )

        modelContext?.insert(document)
        try? modelContext?.save()

        activeDocument = document
        selectedDocumentID = document.id
        quickReadSession = nil
        refreshNowPlaying()
        bringAppToFront()
    }

    func dismissQuickRead() async {
        guard quickReadSession != nil else { return }
        await coordinator.stop()
        quickReadSession = nil
        chunks = []
        rebuildWordCountCache()
        nowPlaying.clear()
    }

    private func bringAppToFront() {
        NSApp.activate()
        if let mainWindow = NSApp.windows.first(where: { $0.canBecomeMain && !($0 is NSPanel) }) {
            mainWindow.makeKeyAndOrderFront(nil)
        } else {
            NSApp.windows.first?.makeKeyAndOrderFront(nil)
        }
    }

    private func configureGlobalHotkey() {
        // Avoid registering system-wide Carbon hotkeys when launched as a unit-test host.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] == nil else {
            return
        }
        _ = hotkeyManager.register(shortcut: currentHotkeyShortcut) { [weak self] in
            self?.handleGlobalHotkeyTriggered()
        }
        hotkeyRegistrationError = hotkeyManager.lastRegistrationError
    }

    private func configureLifecycleObserver() {
        lifecycleObserver.start(
            onSaveProgress: { [weak self] in
                self?.persistProgress()
            },
            onWillTerminate: { [weak self] in
                self?.hotkeyManager.unregisterAll()
                self?.nowPlaying.teardown()
            }
        )
    }

    private func refreshNowPlaying() {
        guard (activeDocument != nil || quickReadSession != nil), !chunks.isEmpty else {
            nowPlaying.clear()
            return
        }

        let wordsPerSecond = (155.0 / 60.0) * max(0.5, settings.playbackSpeed)
        let totalSeconds = max(1.0, Double(totalWordCount) / wordsPerSecond)

        let clampedChunk = max(0, min(snapshot.activeChunkIndex, chunks.count - 1))
        let wordsBefore = clampedChunk < cumulativeWordsBeforeChunk.count
            ? cumulativeWordsBeforeChunk[clampedChunk]
            : 0
        let elapsedWords = wordsBefore + max(0, snapshot.activeWordIndex)
        let elapsedSeconds = Double(elapsedWords) / wordsPerSecond

        nowPlaying.update(
            title: activeTitle,
            subtitle: activeBackendBadgeText,
            isPlaying: snapshot.isPlaying,
            hasActiveDocument: true,
            playbackRate: settings.playbackSpeed,
            activeChunkIndex: clampedChunk,
            totalChunks: chunks.count,
            estimatedElapsedSeconds: elapsedSeconds,
            estimatedTotalSeconds: totalSeconds
        )
    }
}
