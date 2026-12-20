import Foundation

/// Errors emitted while importing `.epub`, `.md`, or `.txt` files into Application Support storage.
enum TextFileImportError: Error, LocalizedError, Sendable {
    case unsupportedFormat(String)
    case unreadableFile(String)
    case emptyDocument
    case copyFailed(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedFormat(let ext):
            return "Unsupported file format “.\(ext)”. Quarto supports PDF, EPUB, Markdown (.md), and plain text (.txt)."
        case .unreadableFile(let detail):
            return "Could not read the selected file: \(detail)"
        case .emptyDocument:
            return "The selected file contains no readable text."
        case .copyFailed(let detail):
            return "Could not store a local copy of the file: \(detail)"
        }
    }
}

/// Output of an imported `.epub` file ready to persist as a `LibraryDocument`.
struct ImportedEPUBResult: Sendable {
    let title: String
    let relativeFilename: String
    let language: TextLanguage
    let totalChapters: Int
    let totalChunks: Int
}

/// Output of an imported `.md` or `.txt` file ready to persist as a `LibraryDocument`.
struct ImportedTextFileResult: Sendable {
    let title: String
    let sourceType: DocumentSourceType
    let relativeFilename: String
    let rawText: String
    let language: TextLanguage
    let totalChunks: Int
}

/// Manages local Application Support storage and parsing for `.epub`, `.md`, and `.txt` imports
/// (`~/Library/Application Support/<AppName>/EPUBs/` and `Texts/`).
struct TextFileImporter: Sendable {
    let epubsDirectory: URL
    let textsDirectory: URL
    private let epubParser: EPUBParser
    private let markdownParser: MarkdownParser
    private let chunker: TextChunker

    init(
        epubsDirectory: URL? = nil,
        textsDirectory: URL? = nil,
        epubParser: EPUBParser = EPUBParser(),
        markdownParser: MarkdownParser = MarkdownParser(),
        chunker: TextChunker = TextChunker()
    ) {
        let appSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.temporaryDirectory
        let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Quarto"
        let rootDir = appSupport.appendingPathComponent(appName, isDirectory: true)

        self.epubsDirectory = epubsDirectory ?? rootDir.appendingPathComponent("EPUBs", isDirectory: true)
        self.textsDirectory = textsDirectory ?? rootDir.appendingPathComponent("Texts", isDirectory: true)
        self.epubParser = epubParser
        self.markdownParser = markdownParser
        self.chunker = chunker
    }

    func epubFileURL(forRelativeFilename relativeFilename: String) -> URL {
        epubsDirectory.appendingPathComponent(relativeFilename, isDirectory: false)
    }

    func textFileURL(forRelativeFilename relativeFilename: String) -> URL {
        textsDirectory.appendingPathComponent(relativeFilename, isDirectory: false)
    }

    /// Validates, parses, and copies an `.epub` into `EPUBs/`.
    func importEPUB(from sourceURL: URL) throws -> ImportedEPUBResult {
        let didStartScope = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didStartScope { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let parsed = try epubParser.parse(epubURL: sourceURL)

        try ensureDirectoryExists(epubsDirectory)
        let relativeFilename = "\(UUID().uuidString).epub"
        let destinationURL = epubFileURL(forRelativeFilename: relativeFilename)

        do {
            try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
        } catch {
            throw TextFileImportError.copyFailed(error.localizedDescription)
        }

        return ImportedEPUBResult(
            title: parsed.title,
            relativeFilename: relativeFilename,
            language: parsed.language,
            totalChapters: parsed.totalChapters,
            totalChunks: parsed.chunks.count
        )
    }

    /// Imports a `.md` / `.markdown` or `.txt` file into `Texts/` with UTF-8 + graceful fallback decoding.
    func importTextFile(from sourceURL: URL) throws -> ImportedTextFileResult {
        let didStartScope = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didStartScope { sourceURL.stopAccessingSecurityScopedResource() }
        }

        let ext = sourceURL.pathExtension.lowercased()
        let isMarkdown = ext == "md" || ext == "markdown" || ext == "mdown"
        let isPlainText = ext == "txt" || ext == "text"
        guard isMarkdown || isPlainText else {
            throw TextFileImportError.unsupportedFormat(ext)
        }

        let data: Data
        do {
            data = try Data(contentsOf: sourceURL)
        } catch {
            throw TextFileImportError.unreadableFile(error.localizedDescription)
        }

        let decodedText = Self.decodeTextData(data)
        let trimmed = decodedText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TextFileImportError.emptyDocument
        }

        try ensureDirectoryExists(textsDirectory)
        let storedExt = isMarkdown ? "md" : "txt"
        let relativeFilename = "\(UUID().uuidString).\(storedExt)"
        let destinationURL = textFileURL(forRelativeFilename: relativeFilename)

        do {
            try decodedText.write(to: destinationURL, atomically: true, encoding: .utf8)
        } catch {
            throw TextFileImportError.copyFailed(error.localizedDescription)
        }

        let stem = sourceURL.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if isMarkdown {
            let parsed = markdownParser.parse(decodedText)
            guard !parsed.chunks.isEmpty else {
                try? FileManager.default.removeItem(at: destinationURL)
                throw TextFileImportError.emptyDocument
            }
            let title = parsed.title ?? (stem.isEmpty ? "Untitled Markdown" : stem)
            let language = LanguageDetector.detect(parsed.plainTextForDetection)
            return ImportedTextFileResult(
                title: title,
                sourceType: .markdown,
                relativeFilename: relativeFilename,
                rawText: decodedText,
                language: language,
                totalChunks: parsed.chunks.count
            )
        } else {
            let chunks = chunker.chunk(decodedText)
            guard !chunks.isEmpty else {
                try? FileManager.default.removeItem(at: destinationURL)
                throw TextFileImportError.emptyDocument
            }
            let title = stem.isEmpty ? "Untitled Text" : stem
            let language = LanguageDetector.detect(decodedText)
            return ImportedTextFileResult(
                title: title,
                sourceType: .txt,
                relativeFilename: relativeFilename,
                rawText: decodedText,
                language: language,
                totalChunks: chunks.count
            )
        }
    }

    func loadStoredText(relativeFilename: String) -> String? {
        let url = textFileURL(forRelativeFilename: relativeFilename)
        guard let data = try? Data(contentsOf: url) else { return nil }
        return Self.decodeTextData(data)
    }

    func deleteEPUB(relativeFilename: String?) {
        guard let relativeFilename, !relativeFilename.isEmpty else { return }
        let url = epubFileURL(forRelativeFilename: relativeFilename)
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func deleteTextFile(relativeFilename: String?) {
        guard let relativeFilename, !relativeFilename.isEmpty else { return }
        let url = textFileURL(forRelativeFilename: relativeFilename)
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Decodes UTF-8 first, then UTF-16, Windows-1252, ISO-Latin-1, and Mac OS Roman gracefully.
    static func decodeTextData(_ data: Data) -> String {
        let encodings: [String.Encoding] = [
            .utf8,
            .utf16,
            .windowsCP1252,
            .isoLatin1,
            .macOSRoman
        ]
        for encoding in encodings {
            if let decoded = String(data: data, encoding: encoding) {
                return decoded
            }
        }
        return String(decoding: data, as: UTF8.self)
    }

    private func ensureDirectoryExists(_ url: URL) throws {
        do {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            throw TextFileImportError.copyFailed(error.localizedDescription)
        }
    }
}
