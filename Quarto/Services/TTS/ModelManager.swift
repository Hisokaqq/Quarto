import FluidAudioTTS
import Foundation

/// Identifies a downloadable Core ML TTS model bundle managed on demand.
enum LocalTTSModelID: String, CaseIterable, Identifiable, Sendable, Hashable, Codable {
    case kokoroV3
    case supertonic3V2

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .kokoroV3: "Kokoro-82M (v3)"
        case .supertonic3V2: "Supertonic-3 (v2)"
        }
    }

    var languageSummary: String {
        switch self {
        case .kokoroV3: "English (US & British) • 24 kHz"
        case .supertonic3V2: "German & English • 44.1 kHz"
        }
    }

    var engineKind: TTSEngineKind {
        switch self {
        case .kokoroV3: .kokoro
        case .supertonic3V2: .supertonic3
        }
    }
}

/// Download & cache state for a local Core ML TTS model.
enum ModelDownloadState: Sendable, Equatable {
    case notDownloaded
    case downloading(progress: Double, statusText: String)
    case downloaded(sizeBytes: Int64)
    case failed(message: String)

    var isDownloaded: Bool {
        if case .downloaded = self { return true }
        return false
    }

    var isDownloading: Bool {
        if case .downloading = self { return true }
        return false
    }

    var progressFraction: Double {
        switch self {
        case .notDownloaded, .failed: return 0
        case .downloading(let progress, _): return max(0, min(1, progress))
        case .downloaded: return 1
        }
    }
}

/// Manages on-demand downloading, verification, disk-usage reporting, and deletion of
/// Kokoro-82M (v3) and Supertonic-3 (v2) Core ML weights inside Application Support.
/// Weights are never bundled inside the `.app`.
actor ModelManager {
    /// Supertonic-3 VectorEstimator download variant matching `Supertonic3VectorEstimator.default`
    /// (`.aneBucketed(.int6)` with `_v2` edge-padded bundles).
    static let supertonic3VariantToken = "ane-int6"

    let modelsRootDirectory: URL

    private var states: [LocalTTSModelID: ModelDownloadState] = [:]
    private var activeDownloadTasks: [LocalTTSModelID: Task<Void, Error>] = [:]
    private var stateContinuations: [UUID: AsyncStream<[LocalTTSModelID: ModelDownloadState]>.Continuation] = [:]

    /// Optional hooks invoked before deleting a model so loaded Core ML actors release memory first.
    private var unloadHandlers: [LocalTTSModelID: @Sendable () async -> Void] = [:]

    init(modelsRootDirectory: URL? = nil) {
        if let modelsRootDirectory {
            self.modelsRootDirectory = modelsRootDirectory
        } else {
            let appSupport = FileManager.default.urls(
                for: .applicationSupportDirectory,
                in: .userDomainMask
            ).first ?? FileManager.default.temporaryDirectory
            let appName = Bundle.main.object(forInfoDictionaryKey: "CFBundleName") as? String ?? "Quarto"
            self.modelsRootDirectory = appSupport
                .appendingPathComponent(appName, isDirectory: true)
                .appendingPathComponent("Models", isDirectory: true)
        }

        // Compute initial cached state synchronously from disk.
        var initial: [LocalTTSModelID: ModelDownloadState] = [:]
        for model in LocalTTSModelID.allCases {
            initial[model] = Self.computeDiskState(for: model, root: self.modelsRootDirectory)
        }
        self.states = initial
    }

    func registerUnloadHandler(for model: LocalTTSModelID, handler: @escaping @Sendable () async -> Void) {
        unloadHandlers[model] = handler
    }

    func currentStates() -> [LocalTTSModelID: ModelDownloadState] {
        states
    }

    func state(for model: LocalTTSModelID) -> ModelDownloadState {
        states[model] ?? .notDownloaded
    }

    func isModelReadyOnDisk(_ model: LocalTTSModelID) -> Bool {
        if let state = states[model], state.isDownloaded {
            return true
        }
        let refreshed = Self.computeDiskState(for: model, root: modelsRootDirectory)
        if refreshed.isDownloaded {
            states[model] = refreshed
            broadcastStates()
            return true
        }
        return false
    }

    func refreshDiskStates() {
        for model in LocalTTSModelID.allCases {
            if states[model]?.isDownloading == true { continue }
            states[model] = Self.computeDiskState(for: model, root: modelsRootDirectory)
        }
        broadcastStates()
    }

    /// Streams model state snapshots to Settings / Player UI.
    func stateStream() -> AsyncStream<[LocalTTSModelID: ModelDownloadState]> {
        let id = UUID()
        let initialSnapshot = states
        return AsyncStream { continuation in
            continuation.yield(initialSnapshot)
            stateContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task {
                    await self?.removeContinuation(id: id)
                }
            }
        }
    }

    private func removeContinuation(id: UUID) {
        stateContinuations.removeValue(forKey: id)
    }

    /// Downloads the specified model on demand with progress reporting. Reuses any already
    /// in-flight download task for the same model.
    func download(_ model: LocalTTSModelID) async throws {
        if isModelReadyOnDisk(model) {
            return
        }
        if let existingTask = activeDownloadTasks[model] {
            try await existingTask.value
            return
        }

        try FileManager.default.createDirectory(
            at: modelsRootDirectory,
            withIntermediateDirectories: true
        )

        updateState(model, to: .downloading(progress: 0.01, statusText: "Preparing download…"))

        let task = Task<Void, Error> {
            switch model {
            case .kokoroV3:
                try await self.performKokoroV3Download()
            case .supertonic3V2:
                try await self.performSupertonic3V2Download()
            }
        }
        activeDownloadTasks[model] = task

        do {
            try await task.value
            activeDownloadTasks.removeValue(forKey: model)
            let size = Self.diskSizeBytes(for: model, root: modelsRootDirectory)
            updateState(model, to: .downloaded(sizeBytes: size))
        } catch is CancellationError {
            activeDownloadTasks.removeValue(forKey: model)
            updateState(model, to: .notDownloaded)
            throw CancellationError()
        } catch {
            activeDownloadTasks.removeValue(forKey: model)
            updateState(model, to: .failed(message: error.localizedDescription))
            throw error
        }
    }

    /// Cancels an active download if one is running.
    func cancelDownload(_ model: LocalTTSModelID) {
        activeDownloadTasks[model]?.cancel()
        activeDownloadTasks.removeValue(forKey: model)
        if states[model]?.isDownloading == true {
            updateState(model, to: Self.computeDiskState(for: model, root: modelsRootDirectory))
        }
    }

    /// Unloads in-memory Core ML instances and removes cached files for `model`.
    func deleteModel(_ model: LocalTTSModelID) async throws {
        cancelDownload(model)
        if let unload = unloadHandlers[model] {
            await unload()
        }

        let fm = FileManager.default
        for directory in Self.storageDirectories(for: model, root: modelsRootDirectory) {
            if fm.fileExists(atPath: directory.path) {
                try fm.removeItem(at: directory)
            }
        }

        let marker = Self.readyMarkerURL(for: model, root: modelsRootDirectory)
        if fm.fileExists(atPath: marker.path) {
            try? fm.removeItem(at: marker)
        }

        updateState(model, to: .notDownloaded)
    }

    // MARK: - Download Implementations

    private func performKokoroV3Download() async throws {
        // Phase 1 (0% -> 25%): Shared English G2P Core ML models + Misaki lexicon cache.
        updateState(.kokoroV3, to: .downloading(progress: 0.03, statusText: "Downloading English phonemizer…"))
        try await KokoroAneResourceDownloader.ensureG2PAssets(
            directory: modelsRootDirectory,
            progressHandler: { [weak self] progress in
                let scaled = 0.03 + min(1.0, max(0.0, progress.fractionCompleted)) * 0.22
                Task {
                    await self?.updateState(
                        .kokoroV3,
                        to: .downloading(progress: scaled, statusText: "Downloading English phonemizer…")
                    )
                }
            }
        )
        try Task.checkCancellation()
        _ = await KokoroAneResourceDownloader.ensureEnglishLexicon(directory: modelsRootDirectory)

        // Phase 2 (25% -> 95%): Download & compile Kokoro-82M ANE-v3 bundles + default voice.
        // `KokoroAneManager(version: .v3).initialize()` handles pinned ANE-v3 asset fetching
        // and local Core ML compilation; poll folder growth to report responsive progress.
        updateState(.kokoroV3, to: .downloading(progress: 0.28, statusText: "Downloading & compiling Kokoro v3…"))
        let expectedKokoroBytes: Double = 420_000_000
        let root = modelsRootDirectory

        let monitorTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { break }
                let bytes = Double(Self.diskSizeBytes(for: .kokoroV3, root: root))
                let ratio = min(0.92, 0.28 + (bytes / expectedKokoroBytes) * 0.64)
                await self?.updateState(
                    .kokoroV3,
                    to: .downloading(progress: ratio, statusText: "Downloading & compiling Kokoro v3…")
                )
            }
        }
        defer { monitorTask.cancel() }

        let tempManager = KokoroAneManager(
            variant: .english,
            defaultVoice: KokoroAneConstants.defaultVoice,
            directory: modelsRootDirectory,
            computeUnits: .default,
            version: .v3,
            vocoderPrecision: .automatic,
            foldedGenerator: true
        )
        try await tempManager.initialize()
        await tempManager.cleanup()

        try Task.checkCancellation()
        try Self.writeReadyMarker(for: .kokoroV3, root: modelsRootDirectory)
    }

    private func performSupertonic3V2Download() async throws {
        // Phase 1 (0% -> 90%): Download Supertonic-3 v2 bundles (`ane-int6` ANE-bucketed variant).
        updateState(.supertonic3V2, to: .downloading(progress: 0.02, statusText: "Downloading Supertonic-3 v2…"))
        try await Supertonic3ResourceDownloader.ensureModels(
            directory: modelsRootDirectory,
            veVariant: Self.supertonic3VariantToken,
            progressHandler: { [weak self] progress in
                let scaled = 0.02 + min(1.0, max(0.0, progress.fractionCompleted)) * 0.88
                Task {
                    await self?.updateState(
                        .supertonic3V2,
                        to: .downloading(progress: scaled, statusText: "Downloading Supertonic-3 v2…")
                    )
                }
            }
        )
        try Task.checkCancellation()

        // Phase 2 (90% -> 100%): Pre-fetch default voice style (`M1` and `F1`) for immediate EN/DE readiness.
        updateState(.supertonic3V2, to: .downloading(progress: 0.92, statusText: "Downloading voice styles…"))
        _ = try await Supertonic3ResourceDownloader.downloadVoiceStyle(.m1, directory: modelsRootDirectory)
        _ = try await Supertonic3ResourceDownloader.downloadVoiceStyle(.f1, directory: modelsRootDirectory)

        try Task.checkCancellation()
        try Self.writeReadyMarker(for: .supertonic3V2, root: modelsRootDirectory)
    }

    // MARK: - State & Disk Inspection Helpers

    private func updateState(_ model: LocalTTSModelID, to newState: ModelDownloadState) {
        states[model] = newState
        broadcastStates()
    }

    private func broadcastStates() {
        let snapshot = states
        for continuation in stateContinuations.values {
            continuation.yield(snapshot)
        }
    }

    private static func storageDirectories(for model: LocalTTSModelID, root: URL) -> [URL] {
        switch model {
        case .kokoroV3:
            return [
                root.appendingPathComponent("kokoro-82m-coreml", isDirectory: true),
                root.appendingPathComponent(Repo.kokoro.folderName, isDirectory: true)
            ]
        case .supertonic3V2:
            return [
                root.appendingPathComponent(Repo.supertonic3.folderName, isDirectory: true)
            ]
        }
    }

    private static func readyMarkerURL(for model: LocalTTSModelID, root: URL) -> URL {
        root.appendingPathComponent(".\(model.rawValue).ready")
    }

    private static func writeReadyMarker(for model: LocalTTSModelID, root: URL) throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let marker = readyMarkerURL(for: model, root: root)
        try Data("ok\n".utf8).write(to: marker, options: [.atomic])
    }

    private static func computeDiskState(for model: LocalTTSModelID, root: URL) -> ModelDownloadState {
        let fm = FileManager.default

        switch model {
        case .supertonic3V2:
            let repoDir = root.appendingPathComponent(Repo.supertonic3.folderName, isDirectory: true)
            let required = ModelNames.Supertonic3.requiredFiles(veVariant: supertonic3VariantToken)
            let allPresent = required.allSatisfy { file in
                fm.fileExists(atPath: repoDir.appendingPathComponent(file).path)
            }
            if allPresent {
                return .downloaded(sizeBytes: diskSizeBytes(for: model, root: root))
            }
            return .notDownloaded

        case .kokoroV3:
            let markerExists = fm.fileExists(atPath: readyMarkerURL(for: model, root: root).path)
            let aneV3Dir = root.appendingPathComponent("kokoro-82m-coreml/ANE-v3", isDirectory: true)
            let g2pDir = root.appendingPathComponent(Repo.kokoro.folderName, isDirectory: true)
            if markerExists && fm.fileExists(atPath: aneV3Dir.path) && fm.fileExists(atPath: g2pDir.path) {
                return .downloaded(sizeBytes: diskSizeBytes(for: model, root: root))
            }
            return .notDownloaded
        }
    }

    private static func diskSizeBytes(for model: LocalTTSModelID, root: URL) -> Int64 {
        var total: Int64 = 0
        for dir in storageDirectories(for: model, root: root) {
            total += directorySizeBytes(at: dir)
        }
        return total
    }

    private static func directorySizeBytes(at url: URL) -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return 0 }
        guard let enumerator = fm.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return 0
        }

        var sum: Int64 = 0
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true,
                  let size = values.fileSize
            else { continue }
            sum += Int64(size)
        }
        return sum
    }
}
