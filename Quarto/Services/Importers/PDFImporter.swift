import Foundation
import PDFKit

/// Errors emitted while validating, unlocking, indexing, or copying an imported PDF.
enum PDFImportError: Error, LocalizedError, Sendable {
    case cannotOpenFile
    case passwordProtected(URL)
    case incorrectPassword(URL)
    case noSelectableText
    case copyFailed(String)

    var errorDescription: String? {
        switch self {
        case .cannotOpenFile:
            return "Could not open the selected PDF file. Please verify the file is a valid PDF."
        case .passwordProtected:
            return "This PDF is password-protected. Enter the password to unlock and import it."
        case .incorrectPassword:
            return "The password was not accepted for this PDF. Please try again."
        case .noSelectableText:
            return "This PDF appears to be scanned or image-only with no selectable text. Use Apple Vision OCR in the reader to recognize text offline."
        case .copyFailed(let detail):
            return "Could not store a local copy of the PDF: \(detail)"
        }
    }
}

/// Output of a validated PDF import ready to persist as a `LibraryDocument`.
struct ImportedPDFResult: Sendable {
    let title: String
    let relativeFilename: String
    let language: TextLanguage
    let indexedDocument: IndexedPDFDocument
    let isScannedPDF: Bool
}

/// Copies imported PDF binaries into app-managed Application Support storage
/// (`~/Library/Application Support/<AppName>/PDFs/`), validates readability,
/// indexes word coordinates (allowing image-only scanned PDFs for offline Vision OCR),
/// and detects document language.
struct PDFImporter: Sendable {
    let pdfsDirectory: URL
    private let indexer: PDFDocumentIndexer

    init(
        pdfsDirectory: URL? = nil,
        indexer: PDFDocumentIndexer = PDFDocumentIndexer()
    ) {
        if let pdfsDirectory {
            self.pdfsDirectory = pdfsDirectory
        } else {
            let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? FileManager.default.temporaryDirectory
            let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Quarto"
            self.pdfsDirectory = appSupport
                .appendingPathComponent(appName, isDirectory: true)
                .appendingPathComponent("PDFs", isDirectory: true)
        }
        self.indexer = indexer
    }

    func fileURL(forRelativeFilename relativeFilename: String) -> URL {
        pdfsDirectory.appendingPathComponent(relativeFilename, isDirectory: false)
    }

    /// Validates, unlocks (if a password was provided), indexes, and copies a PDF into
    /// Application Support storage so external file moves never break library documents.
    /// Scanned / image-only PDFs are accepted cleanly so users can run offline Apple Vision OCR.
    func importPDF(from sourceURL: URL, password: String? = nil) throws -> ImportedPDFResult {
        let didStartScope = sourceURL.startAccessingSecurityScopedResource()
        defer {
            if didStartScope {
                sourceURL.stopAccessingSecurityScopedResource()
            }
        }

        guard let document = PDFDocument(url: sourceURL) else {
            throw PDFImportError.cannotOpenFile
        }

        if document.isLocked {
            if let password, !password.isEmpty {
                guard document.unlock(withPassword: password) else {
                    throw PDFImportError.incorrectPassword(sourceURL)
                }
            } else {
                throw PDFImportError.passwordProtected(sourceURL)
            }
        }

        guard document.pageCount > 0 else {
            throw PDFImportError.cannotOpenFile
        }

        let indexed = indexer.index(document: document)
        let isScanned = !indexed.hasSelectableText

        try ensureStorageDirectoryExists()

        let relativeFilename = "\(UUID().uuidString).pdf"
        let destinationURL = fileURL(forRelativeFilename: relativeFilename)

        do {
            if document.isEncrypted, let password, !password.isEmpty {
                // Save an unlocked copy inside app-managed storage so reopening never prompts again.
                let wroteUnlocked = document.write(to: destinationURL)
                if !wroteUnlocked {
                    try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
                }
            } else {
                try FileManager.default.copyItem(at: sourceURL, to: destinationURL)
            }
        } catch {
            throw PDFImportError.copyFailed(error.localizedDescription)
        }

        let detectedLanguage = indexed.extractedTextForDetection.isEmpty
            ? .english
            : LanguageDetector.detect(indexed.extractedTextForDetection)
        let title = resolvedTitle(for: document, fallbackURL: sourceURL)

        return ImportedPDFResult(
            title: title,
            relativeFilename: relativeFilename,
            language: detectedLanguage,
            indexedDocument: indexed,
            isScannedPDF: isScanned
        )
    }

    /// Removes a previously imported PDF file from Application Support storage.
    func deletePDF(relativeFilename: String?) {
        guard let relativeFilename, !relativeFilename.isEmpty else { return }
        let url = fileURL(forRelativeFilename: relativeFilename)
        if FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    // MARK: - Private Helpers

    private func ensureStorageDirectoryExists() throws {
        do {
            try FileManager.default.createDirectory(
                at: pdfsDirectory,
                withIntermediateDirectories: true
            )
        } catch {
            throw PDFImportError.copyFailed(error.localizedDescription)
        }
    }

    private func resolvedTitle(for document: PDFDocument, fallbackURL: URL) -> String {
        if let rawTitle = document.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String {
            let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        let stem = fallbackURL.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stem.isEmpty ? "Untitled PDF" : stem
    }
}
