import Foundation

/// One-time, non-destructive migration from legacy `MyApp` storage and preferences
/// to `Quarto` so existing imported books, OCR caches, Core ML TTS weights, and
/// user settings carry over seamlessly after the project rename.
@MainActor
enum AppStorageMigrator {
    private static let legacyAppSupportFolder = "MyApp"
    private static let legacyBundleIdentifier = "devplaceholder.VQND3VU2.MyApp"
    private static let migratedDefaultsKey = "quarto.didMigrateLegacyMyAppDefaults"

    private static let managedSubdirectories = [
        "Models",
        "OCR",
        "PDFs",
        "EPUBs",
        "Texts"
    ]

    private static let migratedSettingsKeys: [String] = [
        AppSettings.Keys.englishEngineRaw,
        AppSettings.Keys.kokoroVoiceID,
        AppSettings.Keys.supertonicEnglishVoiceID,
        AppSettings.Keys.supertonicGermanVoiceID,
        AppSettings.Keys.systemEnglishVoiceID,
        AppSettings.Keys.systemGermanVoiceID,
        AppSettings.Keys.playbackSpeed,
        AppSettings.Keys.showProcessingHighlight,
        AppSettings.Keys.hotkeyKeyCode,
        AppSettings.Keys.hotkeyModifiers,
        AppSettings.Keys.pdfPaperToneRaw,
        AppSettings.Keys.cleanTextFontSize,
        AppSettings.Keys.cleanTextUseSerif,
        AppSettings.Keys.cleanTextLineSpacing,
        AppSettings.Keys.readerPageThemeRaw
    ]

    static func migrateLegacyDataIfNeeded(
        fileManager: FileManager = .default,
        defaults: UserDefaults = .standard
    ) {
        migrateApplicationSupportDirectory(fileManager: fileManager)
        migrateUserDefaults(into: defaults)
    }

    private static func migrateApplicationSupportDirectory(fileManager: FileManager) {
        let appSupport = fileManager.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? fileManager.temporaryDirectory

        let currentAppName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Quarto"
        guard currentAppName != legacyAppSupportFolder else { return }

        let legacyRoot = appSupport.appendingPathComponent(legacyAppSupportFolder, isDirectory: true)
        guard fileManager.fileExists(atPath: legacyRoot.path) else { return }

        let targetRoot = appSupport.appendingPathComponent(currentAppName, isDirectory: true)

        if !fileManager.fileExists(atPath: targetRoot.path) {
            do {
                try fileManager.moveItem(at: legacyRoot, to: targetRoot)
                return
            } catch {
                // Fall back to per-subdirectory merge below.
            }
        }

        try? fileManager.createDirectory(at: targetRoot, withIntermediateDirectories: true)
        for sub in managedSubdirectories {
            let srcSub = legacyRoot.appendingPathComponent(sub, isDirectory: true)
            guard fileManager.fileExists(atPath: srcSub.path) else { continue }
            let dstSub = targetRoot.appendingPathComponent(sub, isDirectory: true)
            mergeDirectory(from: srcSub, to: dstSub, fileManager: fileManager)
        }

        if let remaining = try? fileManager.contentsOfDirectory(atPath: legacyRoot.path),
           remaining.isEmpty {
            try? fileManager.removeItem(at: legacyRoot)
        }
    }

    private static func mergeDirectory(from source: URL, to destination: URL, fileManager: FileManager) {
        if !fileManager.fileExists(atPath: destination.path) {
            try? fileManager.moveItem(at: source, to: destination)
            return
        }

        guard let items = try? fileManager.contentsOfDirectory(
            at: source,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: []
        ) else {
            return
        }

        for item in items {
            let dstItem = destination.appendingPathComponent(item.lastPathComponent)
            if !fileManager.fileExists(atPath: dstItem.path) {
                try? fileManager.moveItem(at: item, to: dstItem)
            } else if (try? item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                mergeDirectory(from: item, to: dstItem, fileManager: fileManager)
            }
        }

        if let remaining = try? fileManager.contentsOfDirectory(atPath: source.path),
           remaining.isEmpty {
            try? fileManager.removeItem(at: source)
        }
    }

    private static func migrateUserDefaults(into defaults: UserDefaults) {
        guard !defaults.bool(forKey: migratedDefaultsKey) else { return }
        defer { defaults.set(true, forKey: migratedDefaultsKey) }

        guard Bundle.main.bundleIdentifier != legacyBundleIdentifier,
              let legacyDefaults = UserDefaults(suiteName: legacyBundleIdentifier) else {
            return
        }

        for key in migratedSettingsKeys {
            guard defaults.object(forKey: key) == nil,
                  let legacyValue = legacyDefaults.object(forKey: key) else {
                continue
            }
            defaults.set(legacyValue, forKey: key)
        }
    }
}
