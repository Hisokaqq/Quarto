import Foundation

/// Routing configuration supplied to `SynthesisCoordinator` whenever language, engine preference,
/// or selected voices change.
struct PlaybackVoiceConfig: Sendable, Equatable {
    var language: TextLanguage
    var preferredEnglishEngine: TTSEngineKind
    var kokoroVoiceID: String
    var supertonicEnglishVoiceID: String
    var supertonicGermanVoiceID: String
    var systemEnglishVoiceID: String
    var systemGermanVoiceID: String

    init(
        language: TextLanguage = .english,
        preferredEnglishEngine: TTSEngineKind = .kokoro,
        kokoroVoiceID: String = KokoroEngine.defaultVoiceID,
        supertonicEnglishVoiceID: String = SupertonicEngine.defaultEnglishVoiceID,
        supertonicGermanVoiceID: String = SupertonicEngine.defaultGermanVoiceID,
        systemEnglishVoiceID: String = "",
        systemGermanVoiceID: String = ""
    ) {
        self.language = language
        self.preferredEnglishEngine = preferredEnglishEngine
        self.kokoroVoiceID = kokoroVoiceID
        self.supertonicEnglishVoiceID = supertonicEnglishVoiceID
        self.supertonicGermanVoiceID = supertonicGermanVoiceID
        self.systemEnglishVoiceID = systemEnglishVoiceID
        self.systemGermanVoiceID = systemGermanVoiceID
    }

    /// Resolves the target Core ML engine for `language` (German always routes to Supertonic-3;
    /// English defaults to Kokoro-82M unless the user selected Supertonic-3).
    var targetNeuralEngineKind: TTSEngineKind {
        switch language {
        case .german:
            return .supertonic3
        case .english:
            return preferredEnglishEngine == .supertonic3 ? .supertonic3 : .kokoro
        }
    }

    func neuralVoiceID(for engineKind: TTSEngineKind) -> String {
        switch (language, engineKind) {
        case (.english, .kokoro):
            return kokoroVoiceID
        case (.english, .supertonic3):
            return supertonicEnglishVoiceID
        case (.german, _):
            return supertonicGermanVoiceID
        default:
            return kokoroVoiceID
        }
    }

    var systemFallbackVoiceID: String? {
        let raw = language == .german ? systemGermanVoiceID : systemEnglishVoiceID
        return raw.isEmpty ? nil : raw
    }
}

/// Lightweight immutable snapshot published by `SynthesisCoordinator` to drive UI highlights,
/// player controls, and the subtle processing/lookahead indicator.
struct PlaybackSnapshot: Sendable, Equatable {
    let isPlaying: Bool
    let activeChunkIndex: Int
    let activeWordIndex: Int
    let inFlightChunkIndex: Int?
    let chunkStates: [Int: ChunkSynthesisState]
    let activeEngineKind: TTSEngineKind
    let speed: Double
    let generationID: UInt64
    let isFinished: Bool
    let lastErrorMessage: String?

    static let idle = PlaybackSnapshot(
        isPlaying: false,
        activeChunkIndex: 0,
        activeWordIndex: 0,
        inFlightChunkIndex: nil,
        chunkStates: [:],
        activeEngineKind: .kokoro,
        speed: 1.0,
        generationID: 0,
        isFinished: false,
        lastErrorMessage: nil
    )
}

/// Bounded lookahead synthesis and gapless playback coordinator.
///
/// Maintains a rolling lookahead of 2–3 pre-synthesized chunks ahead of the active playback chunk,
/// preserves strict sequential output order even when chunk `N+1` finishes synthesizing faster
/// than chunk `N`, drops consumed buffers promptly, isolates every seek/pause/config change with
/// a monotonic `generationID`, and falls back seamlessly to `AVSpeechSynthesizer` when Core ML
/// weights are missing or fail (re-entering Core ML automatically at the next chunk boundary).
actor SynthesisCoordinator {
    struct WorkItem: Sendable, Equatable {
        let workIndex: Int
        let chunkIndex: Int
        let slice: TextChunkSlice
        let isFinalSliceOfChunk: Bool
    }

    private struct BufferedWorkResult: Sendable {
        let workIndex: Int
        let chunkIndex: Int
        let audio: SynthesizedAudio
        let timings: [WordTiming]
        let isFinalSliceOfChunk: Bool
    }

    private let engines: [TTSEngineKind: any TTSEngine]
    private let audioOutput: any AudioOutputDriver
    private let fallbackDriver: any FallbackSpeechDriver
    private let chunker: TextChunker

    /// Number of upcoming work items pre-synthesized ahead of the currently playing item (2–3).
    private let lookaheadCount: Int
    /// Maximum concurrent synthesis tasks (allows out-of-order completion while Core ML actors
    /// naturally serialize ANE calls).
    private let maxConcurrentSyntheses: Int
    /// Whether long click-to-jump slices split their opening ~60–100 chars for fast TTFA.
    private let applyFastStartOnSeek: Bool

    private var chunks: [TextChunk] = []
    private var workItems: [WorkItem] = []
    private var voiceConfig: PlaybackVoiceConfig
    private var speed: Double = 1.0

    private var generationID: UInt64 = 0
    private var isPlaying = false
    private var isFinished = false
    private var activeWorkIndex: Int = 0
    private var nextToScheduleWorkIndex: Int = 0
    private var activeChunkIndex: Int = 0
    private var activeWordIndex: Int = 0
    private var activeEngineKind: TTSEngineKind = .kokoro
    private var lastErrorMessage: String?

    /// Buffers synthesized and waiting to be scheduled onto `audioOutput` in strict order.
    private var readyBuffers: [Int: BufferedWorkResult] = [:]
    /// Work indices already scheduled on `audioOutput` and not yet played back.
    private var scheduledWorkItems: [Int: WorkItem] = [:]
    /// Currently running synthesis tasks keyed by `workIndex`.
    private var inFlightTasks: [Int: Task<Void, Never>] = [:]
    /// Work indices whose neural synthesis was unavailable/failed and should be spoken via fallback.
    private var fallbackPendingWorkIndices: Set<Int> = []
    /// Work index currently being spoken by `AVSpeechSynthesizer`, if any.
    private var activeFallbackWorkIndex: Int?
    /// Per-chunk synthesis/playback states published to the UI.
    private var chunkStates: [Int: ChunkSynthesisState] = [:]
    /// Reentrancy guard ensuring `flushReadyBuffersInOrder()` never interleaves two overlapping `schedule()` awaits.
    private var isFlushingReadyBuffers: Bool = false
    private var needsFlushRetry: Bool = false

    private var highlightPollingTask: Task<Void, Never>?
    private var snapshotContinuations: [UUID: AsyncStream<PlaybackSnapshot>.Continuation] = [:]

    init(
        engines: [TTSEngineKind: any TTSEngine],
        audioOutput: any AudioOutputDriver,
        fallbackDriver: any FallbackSpeechDriver,
        voiceConfig: PlaybackVoiceConfig = PlaybackVoiceConfig(),
        chunker: TextChunker = TextChunker(),
        lookaheadCount: Int = 3,
        maxConcurrentSyntheses: Int = 2,
        applyFastStartOnSeek: Bool = true
    ) {
        self.engines = engines
        self.audioOutput = audioOutput
        self.fallbackDriver = fallbackDriver
        self.voiceConfig = voiceConfig
        self.chunker = chunker
        self.lookaheadCount = max(1, min(3, lookaheadCount))
        self.maxConcurrentSyntheses = max(1, maxConcurrentSyntheses)
        self.applyFastStartOnSeek = applyFastStartOnSeek
        self.activeEngineKind = voiceConfig.targetNeuralEngineKind
    }

    // MARK: - State Observation

    func currentSnapshot() -> PlaybackSnapshot {
        makeSnapshot()
    }

    func snapshotStream() -> AsyncStream<PlaybackSnapshot> {
        let id = UUID()
        let initial = makeSnapshot()
        return AsyncStream { continuation in
            continuation.yield(initial)
            snapshotContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task {
                    await self?.removeContinuation(id: id)
                }
            }
        }
    }

    private func removeContinuation(id: UUID) {
        snapshotContinuations.removeValue(forKey: id)
    }

    // MARK: - Diagnostics (for Unit Tests & Telemetry)

    func readyBufferCount() -> Int {
        readyBuffers.count
    }

    func scheduledBufferCount() -> Int {
        scheduledWorkItems.count
    }

    func inFlightTaskCount() -> Int {
        inFlightTasks.count
    }

    func currentGenerationID() -> UInt64 {
        generationID
    }

    // MARK: - Document & Playback Controls

    /// Loads a new document's chunks and positions the cursor at `(initialChunkIndex, initialWordIndex)`
    /// without starting playback automatically.
    func loadDocument(
        chunks: [TextChunk],
        language: TextLanguage,
        initialChunkIndex: Int = 0,
        initialWordIndex: Int = 0
    ) async {
        await invalidateCurrentPipeline()
        self.chunks = chunks
        self.voiceConfig.language = language
        self.activeEngineKind = voiceConfig.targetNeuralEngineKind
        self.isFinished = false
        self.lastErrorMessage = nil

        let clampedChunk = chunks.isEmpty ? 0 : max(0, min(initialChunkIndex, chunks.count - 1))
        let maxWord = chunks.isEmpty ? 0 : max(0, chunks[clampedChunk].words.count - 1)
        let clampedWord = chunks.isEmpty ? 0 : max(0, min(initialWordIndex, maxWord))

        self.activeChunkIndex = clampedChunk
        self.activeWordIndex = clampedWord
        self.workItems = buildWorkItems(startingAtChunk: clampedChunk, wordIndex: clampedWord)
        self.activeWorkIndex = 0
        self.nextToScheduleWorkIndex = 0
        resetChunkStates(beforeChunk: clampedChunk)
        broadcastSnapshot()
    }

    /// Starts or resumes playback from the current position (or restarts from chunk 0 if finished).
    func play() async {
        guard !chunks.isEmpty else { return }

        if isFinished {
            await seek(toChunkIndex: 0, wordIndex: 0, autoPlay: true)
            return
        }

        if isPlaying { return }

        // If we already paused mid-stream with scheduled audio or active fallback, resume smoothly.
        if activeFallbackWorkIndex != nil {
            isPlaying = true
            await fallbackDriver.resume()
            broadcastSnapshot()
            pumpLookahead()
            return
        }

        if !scheduledWorkItems.isEmpty {
            isPlaying = true
            do {
                try await audioOutput.play()
                startHighlightPolling()
                broadcastSnapshot()
                pumpLookahead()
                return
            } catch {
                lastErrorMessage = error.localizedDescription
            }
        }

        await startPlaybackFrom(chunkIndex: activeChunkIndex, wordIndex: activeWordIndex)
    }

    /// Pauses playback cleanly and cancels any in-flight lookahead synthesis tasks.
    func pause() async {
        guard isPlaying else { return }
        isPlaying = false
        stopHighlightPolling()
        cancelInFlightSynthesisTasks()

        if activeFallbackWorkIndex != nil {
            await fallbackDriver.pause()
        } else {
            await audioOutput.pause()
        }
        broadcastSnapshot()
    }

    /// Stops playback completely, invalidates the current generation, and drops all queued buffers.
    func stop() async {
        await invalidateCurrentPipeline()
        resetChunkStates(beforeChunk: activeChunkIndex)
        broadcastSnapshot()
    }

    /// Seeks immediately to `(chunkIndex, wordIndex)` with generation invalidation.
    func seek(toChunkIndex chunkIndex: Int, wordIndex: Int = 0, autoPlay: Bool = true) async {
        guard !chunks.isEmpty else { return }

        let clampedChunk = max(0, min(chunkIndex, chunks.count - 1))
        let maxWord = max(0, chunks[clampedChunk].words.count - 1)
        let clampedWord = max(0, min(wordIndex, maxWord))

        if autoPlay {
            await startPlaybackFrom(chunkIndex: clampedChunk, wordIndex: clampedWord)
        } else {
            await invalidateCurrentPipeline()
            activeChunkIndex = clampedChunk
            activeWordIndex = clampedWord
            isFinished = false
            workItems = buildWorkItems(startingAtChunk: clampedChunk, wordIndex: clampedWord)
            activeWorkIndex = 0
            nextToScheduleWorkIndex = 0
            resetChunkStates(beforeChunk: clampedChunk)
            broadcastSnapshot()
        }
    }

    /// Updates playback speed instantaneously without re-synthesizing buffered chunks.
    func setSpeed(_ newSpeed: Double) async {
        let clamped = max(AudioOutputEngine.minRate, min(AudioOutputEngine.maxRate, newSpeed))
        speed = clamped
        await audioOutput.setRate(clamped)
        broadcastSnapshot()
    }

    /// Updates language, engine preference, or voice selection. If currently playing, seamlessly
    /// restarts from the active `(chunkIndex, wordIndex)` under a fresh `generationID`.
    func updateVoiceConfig(_ newConfig: PlaybackVoiceConfig) async {
        guard newConfig != voiceConfig else { return }
        let wasPlaying = isPlaying
        voiceConfig = newConfig
        activeEngineKind = newConfig.targetNeuralEngineKind

        if wasPlaying {
            await startPlaybackFrom(chunkIndex: activeChunkIndex, wordIndex: activeWordIndex)
        } else {
            await invalidateCurrentPipeline()
            workItems = buildWorkItems(startingAtChunk: activeChunkIndex, wordIndex: activeWordIndex)
            activeWorkIndex = 0
            nextToScheduleWorkIndex = 0
            resetChunkStates(beforeChunk: activeChunkIndex)
            broadcastSnapshot()
        }
    }

    // MARK: - Core Pipeline

    private func startPlaybackFrom(chunkIndex: Int, wordIndex: Int) async {
        await invalidateCurrentPipeline()

        guard !chunks.isEmpty else { return }
        let clampedChunk = max(0, min(chunkIndex, chunks.count - 1))
        let maxWord = max(0, chunks[clampedChunk].words.count - 1)
        let clampedWord = max(0, min(wordIndex, maxWord))

        workItems = buildWorkItems(startingAtChunk: clampedChunk, wordIndex: clampedWord)
        guard !workItems.isEmpty else { return }

        activeChunkIndex = clampedChunk
        activeWordIndex = clampedWord
        activeWorkIndex = 0
        nextToScheduleWorkIndex = 0
        isPlaying = true
        isFinished = false
        lastErrorMessage = nil
        resetChunkStates(beforeChunk: clampedChunk)

        await audioOutput.setRate(speed)
        broadcastSnapshot()
        pumpLookahead()
    }

    private func invalidateCurrentPipeline() async {
        generationID &+= 1
        let newGen = generationID

        isPlaying = false
        stopHighlightPolling()
        cancelInFlightSynthesisTasks()

        readyBuffers.removeAll()
        scheduledWorkItems.removeAll()
        fallbackPendingWorkIndices.removeAll()
        activeFallbackWorkIndex = nil

        await audioOutput.stop(newGenerationID: newGen)
        await fallbackDriver.stop()
    }

    private func cancelInFlightSynthesisTasks() {
        for (workIdx, task) in inFlightTasks {
            task.cancel()
            if workIdx < workItems.count {
                let chunkIdx = workItems[workIdx].chunkIndex
                if chunkStates[chunkIdx] == .synthesizing {
                    chunkStates[chunkIdx] = .idle
                }
            }
        }
        inFlightTasks.removeAll()
    }

    /// Launches synthesis tasks for upcoming items within `[activeWorkIndex ... activeWorkIndex + lookaheadCount]`,
    /// never synthesizing past the bounded lookahead window.
    private func pumpLookahead() {
        guard isPlaying, !workItems.isEmpty else { return }

        let upperBound = min(workItems.count - 1, activeWorkIndex + lookaheadCount)
        guard activeWorkIndex <= upperBound else { return }

        var changed = false

        for workIdx in activeWorkIndex...upperBound {
            if inFlightTasks.count >= maxConcurrentSyntheses {
                break
            }
            if workIdx < nextToScheduleWorkIndex { continue }
            if readyBuffers[workIdx] != nil { continue }
            if scheduledWorkItems[workIdx] != nil { continue }
            if inFlightTasks[workIdx] != nil { continue }
            if fallbackPendingWorkIndices.contains(workIdx) { continue }
            if activeFallbackWorkIndex == workIdx { continue }

            let item = workItems[workIdx]
            let capturedGen = generationID
            let capturedConfig = voiceConfig

            if chunkStates[item.chunkIndex] != .playing && chunkStates[item.chunkIndex] != .ready {
                chunkStates[item.chunkIndex] = .synthesizing
                changed = true
            }

            let task = Task<Void, Never> { [weak self] in
                await self?.runSynthesisTask(
                    item: item,
                    generationID: capturedGen,
                    config: capturedConfig
                )
            }
            inFlightTasks[workIdx] = task
        }

        if changed {
            broadcastSnapshot()
        }
    }

    private func runSynthesisTask(
        item: WorkItem,
        generationID capturedGen: UInt64,
        config: PlaybackVoiceConfig
    ) async {
        guard capturedGen == self.generationID, !Task.isCancelled else {
            return
        }

        let targetKind = config.targetNeuralEngineKind
        let engine = engines[targetKind]

        // Check if the preferred Core ML engine is downloaded and ready.
        let engineReady: Bool
        if let engine {
            engineReady = await engine.isReady()
        } else {
            engineReady = false
        }

        guard capturedGen == self.generationID, !Task.isCancelled else { return }

        if !engineReady || engine == nil {
            handleSynthesisFallbackTrigger(
                workIndex: item.workIndex,
                generationID: capturedGen,
                errorMessage: nil
            )
            return
        }

        let request = TTSSynthesisRequest(
            text: item.slice.spokenText,
            language: config.language,
            voiceID: config.neuralVoiceID(for: targetKind),
            chunkIndex: item.chunkIndex
        )

        do {
            let audio = try await engine!.synthesize(request)
            guard capturedGen == self.generationID, !Task.isCancelled else { return }

            let timings = WordTimingEstimator.estimate(
                words: item.slice.words,
                totalDuration: audio.duration
            )
            let result = BufferedWorkResult(
                workIndex: item.workIndex,
                chunkIndex: item.chunkIndex,
                audio: audio,
                timings: timings,
                isFinalSliceOfChunk: item.isFinalSliceOfChunk
            )
            await handleSynthesisSuccess(result, generationID: capturedGen)
        } catch is CancellationError {
            return
        } catch {
            guard capturedGen == self.generationID, !Task.isCancelled else { return }
            handleSynthesisFallbackTrigger(
                workIndex: item.workIndex,
                generationID: capturedGen,
                errorMessage: error.localizedDescription
            )
        }
    }

    private func handleSynthesisSuccess(
        _ result: BufferedWorkResult,
        generationID capturedGen: UInt64
    ) async {
        guard capturedGen == self.generationID else { return }
        inFlightTasks.removeValue(forKey: result.workIndex)

        guard isPlaying else {
            if chunkStates[result.chunkIndex] == .synthesizing {
                chunkStates[result.chunkIndex] = .idle
            }
            broadcastSnapshot()
            return
        }

        readyBuffers[result.workIndex] = result
        if chunkStates[result.chunkIndex] != .playing {
            chunkStates[result.chunkIndex] = .ready
        }

        await flushReadyBuffersInOrder()
        broadcastSnapshot()
        pumpLookahead()
    }

    private func handleSynthesisFallbackTrigger(
        workIndex: Int,
        generationID capturedGen: UInt64,
        errorMessage: String?
    ) {
        guard capturedGen == self.generationID else { return }
        inFlightTasks.removeValue(forKey: workIndex)
        guard isPlaying else { return }

        if let errorMessage {
            lastErrorMessage = errorMessage
        }

        fallbackPendingWorkIndices.insert(workIndex)
        if workIndex < workItems.count {
            let chunkIdx = workItems[workIndex].chunkIndex
            if chunkStates[chunkIdx] == .synthesizing {
                chunkStates[chunkIdx] = .ready
            }
        }

        Task {
            await self.flushReadyBuffersInOrder()
            self.broadcastSnapshot()
            self.pumpLookahead()
        }
    }

    /// Schedules ready buffers onto `audioOutput` strictly in sequential order (`nextToScheduleWorkIndex`),
    /// guaranteeing chunk `N` always precedes chunk `N+1` even if `N+1` synthesized faster.
    private func flushReadyBuffersInOrder() async {
        guard isPlaying else { return }

        if isFlushingReadyBuffers {
            needsFlushRetry = true
            return
        }
        isFlushingReadyBuffers = true
        defer { isFlushingReadyBuffers = false }

        repeat {
            needsFlushRetry = false

            // If `AVSpeechSynthesizer` fallback is currently speaking, wait for its chunk to finish
            // before scheduling neural audio or another fallback chunk (seamless switch at chunk boundary).
            if activeFallbackWorkIndex != nil {
                return
            }

            while isPlaying, nextToScheduleWorkIndex < workItems.count {
                let workIdx = nextToScheduleWorkIndex
                let item = workItems[workIdx]

                if let buffered = readyBuffers.removeValue(forKey: workIdx) {
                    let capturedGen = generationID

                    // Reserve the slot BEFORE suspending across `audioOutput.schedule(...)` so actor
                    // reentrancy (`pumpLookahead()` running while suspended) never re-synthesizes `workIdx`.
                    scheduledWorkItems[workIdx] = item
                    nextToScheduleWorkIndex = workIdx + 1
                    activeEngineKind = buffered.audio.engineKind

                    let shouldStartPlayback = (workIdx == activeWorkIndex)
                    if shouldStartPlayback {
                        activeChunkIndex = item.chunkIndex
                        activeWordIndex = item.slice.startWordIndex
                        chunkStates[item.chunkIndex] = .playing
                    } else if chunkStates[item.chunkIndex] != .playing {
                        chunkStates[item.chunkIndex] = .ready
                    }

                    do {
                        try await audioOutput.schedule(
                            audio: buffered.audio,
                            workIndex: workIdx,
                            chunkIndex: buffered.chunkIndex,
                            generationID: capturedGen,
                            timings: buffered.timings,
                            onFinished: { [weak self] finishedWorkIdx, gen in
                                Task {
                                    await self?.handleAudioItemFinished(
                                        workIndex: finishedWorkIdx,
                                        generationID: gen
                                    )
                                }
                            }
                        )
                    } catch {
                        guard capturedGen == self.generationID else { return }
                        // Roll back the reservation and route this item to system fallback.
                        scheduledWorkItems.removeValue(forKey: workIdx)
                        nextToScheduleWorkIndex = workIdx
                        fallbackPendingWorkIndices.insert(workIdx)
                        lastErrorMessage = error.localizedDescription
                        continue
                    }

                    guard capturedGen == self.generationID, isPlaying else { return }

                    if shouldStartPlayback {
                        do {
                            try await audioOutput.play()
                            guard capturedGen == self.generationID, isPlaying else { return }
                            startHighlightPolling()
                        } catch {
                            guard capturedGen == self.generationID else { return }
                            lastErrorMessage = error.localizedDescription
                        }
                    }

                    continue
                }

                if fallbackPendingWorkIndices.contains(workIdx) {
                    // Wait for any previously scheduled neural buffers to finish playing before starting
                    // `AVSpeechSynthesizer` so the two audio streams never overlap.
                    guard scheduledWorkItems.isEmpty else {
                        break
                    }

                    fallbackPendingWorkIndices.remove(workIdx)
                    activeFallbackWorkIndex = workIdx
                    activeWorkIndex = workIdx
                    nextToScheduleWorkIndex = workIdx + 1
                    activeChunkIndex = item.chunkIndex
                    activeWordIndex = item.slice.startWordIndex
                    activeEngineKind = .systemFallback
                    chunkStates[item.chunkIndex] = .playing
                    stopHighlightPolling()
                    broadcastSnapshot()

                    let capturedGen = generationID
                    let capturedLang = voiceConfig.language
                    let capturedRate = speed
                    let capturedVoice = voiceConfig.systemFallbackVoiceID

                    await fallbackDriver.speak(
                        slice: item.slice,
                        language: capturedLang,
                        rateMultiplier: capturedRate,
                        preferredVoiceID: capturedVoice,
                        generationID: capturedGen,
                        onWordHighlight: { [weak self] wordIdx, gen in
                            Task {
                                await self?.handleFallbackWordHighlight(
                                    wordIndex: wordIdx,
                                    generationID: gen
                                )
                            }
                        },
                        onComplete: { [weak self] gen, didFinish in
                            Task {
                                await self?.handleFallbackFinished(
                                    workIndex: workIdx,
                                    generationID: gen,
                                    didFinish: didFinish
                                )
                            }
                        }
                    )
                    break
                }

                // Next sequential item is still synthesizing — wait for it before scheduling later items.
                break
            }
        } while needsFlushRetry && isPlaying
    }

    // MARK: - Playback Completion Handlers

    private func handleAudioItemFinished(workIndex: Int, generationID capturedGen: UInt64) async {
        // Strictly ignore stale completion callbacks from superseded generations.
        guard capturedGen == self.generationID else { return }

        guard let finishedItem = scheduledWorkItems.removeValue(forKey: workIndex) else {
            return
        }

        if finishedItem.isFinalSliceOfChunk {
            chunkStates[finishedItem.chunkIndex] = .played
        }

        activeWorkIndex = max(activeWorkIndex, workIndex + 1)

        if activeWorkIndex >= workItems.count {
            isPlaying = false
            isFinished = true
            stopHighlightPolling()
            broadcastSnapshot()
            return
        }

        let nextItem = workItems[activeWorkIndex]
        if scheduledWorkItems[activeWorkIndex] != nil {
            activeChunkIndex = nextItem.chunkIndex
            activeWordIndex = nextItem.slice.startWordIndex
            chunkStates[nextItem.chunkIndex] = .playing
        }

        await flushReadyBuffersInOrder()
        broadcastSnapshot()
        pumpLookahead()
    }

    private func handleFallbackWordHighlight(wordIndex: Int, generationID capturedGen: UInt64) {
        guard capturedGen == self.generationID, isPlaying else { return }
        if activeWordIndex != wordIndex {
            activeWordIndex = wordIndex
            broadcastSnapshot()
        }
    }

    private func handleFallbackFinished(
        workIndex: Int,
        generationID capturedGen: UInt64,
        didFinish: Bool
    ) async {
        guard capturedGen == self.generationID else { return }
        guard activeFallbackWorkIndex == workIndex else { return }

        activeFallbackWorkIndex = nil
        guard didFinish, isPlaying else { return }

        if workIndex < workItems.count {
            let item = workItems[workIndex]
            if item.isFinalSliceOfChunk {
                chunkStates[item.chunkIndex] = .played
            }
        }

        activeWorkIndex = workIndex + 1

        if activeWorkIndex >= workItems.count {
            isPlaying = false
            isFinished = true
            broadcastSnapshot()
            return
        }

        // Re-evaluate Core ML engine readiness at the next chunk boundary via `pumpLookahead()`.
        await flushReadyBuffersInOrder()
        broadcastSnapshot()
        pumpLookahead()
    }

    // MARK: - Upstream Highlight Polling (~30 Hz)

    private func startHighlightPolling() {
        guard highlightPollingTask == nil else { return }
        let capturedGen = generationID

        highlightPollingTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(33))
                guard !Task.isCancelled else { break }
                await self?.pollUpstreamWordHighlight(generationID: capturedGen)
            }
        }
    }

    private func stopHighlightPolling() {
        highlightPollingTask?.cancel()
        highlightPollingTask = nil
    }

    private func pollUpstreamWordHighlight(generationID capturedGen: UInt64) async {
        guard capturedGen == self.generationID, isPlaying, activeFallbackWorkIndex == nil else {
            return
        }
        guard let progress = await audioOutput.currentProgress(),
              progress.generationID == capturedGen
        else {
            return
        }

        var changed = false
        if activeChunkIndex != progress.chunkIndex {
            activeChunkIndex = progress.chunkIndex
            chunkStates[progress.chunkIndex] = .playing
            changed = true
        }
        if let wordIdx = WordTimingEstimator.activeWordIndex(
            at: progress.elapsedSeconds,
            in: progress.timings
        ), wordIdx != activeWordIndex {
            activeWordIndex = wordIdx
            changed = true
        }

        if changed {
            broadcastSnapshot()
        }
    }

    // MARK: - Work Item Construction & Snapshot Helpers

    private func buildWorkItems(startingAtChunk startChunkIndex: Int, wordIndex startWordIndex: Int) -> [WorkItem] {
        guard startChunkIndex >= 0, startChunkIndex < chunks.count else { return [] }

        var items: [WorkItem] = []
        var nextWorkIdx = 0

        if let firstSlice = chunks[startChunkIndex].sliced(fromWordIndex: startWordIndex) {
            if applyFastStartOnSeek && firstSlice.spokenText.count > chunker.fastStartMaxLength {
                let split = chunker.splitSliceForFastStart(firstSlice)
                if let remainder = split.remainder {
                    items.append(
                        WorkItem(
                            workIndex: nextWorkIdx,
                            chunkIndex: startChunkIndex,
                            slice: split.opening,
                            isFinalSliceOfChunk: false
                        )
                    )
                    nextWorkIdx += 1
                    items.append(
                        WorkItem(
                            workIndex: nextWorkIdx,
                            chunkIndex: startChunkIndex,
                            slice: remainder,
                            isFinalSliceOfChunk: true
                        )
                    )
                    nextWorkIdx += 1
                } else {
                    items.append(
                        WorkItem(
                            workIndex: nextWorkIdx,
                            chunkIndex: startChunkIndex,
                            slice: firstSlice,
                            isFinalSliceOfChunk: true
                        )
                    )
                    nextWorkIdx += 1
                }
            } else {
                items.append(
                    WorkItem(
                        workIndex: nextWorkIdx,
                        chunkIndex: startChunkIndex,
                        slice: firstSlice,
                        isFinalSliceOfChunk: true
                    )
                )
                nextWorkIdx += 1
            }
        }

        if startChunkIndex + 1 < chunks.count {
            for chunkIdx in (startChunkIndex + 1)..<chunks.count {
                if let slice = chunks[chunkIdx].sliced(fromWordIndex: 0) {
                    items.append(
                        WorkItem(
                            workIndex: nextWorkIdx,
                            chunkIndex: chunkIdx,
                            slice: slice,
                            isFinalSliceOfChunk: true
                        )
                    )
                    nextWorkIdx += 1
                }
            }
        }

        return items
    }

    private func resetChunkStates(beforeChunk startChunkIndex: Int) {
        chunkStates.removeAll(keepingCapacity: true)
        for chunk in chunks {
            chunkStates[chunk.chunkIndex] = chunk.chunkIndex < startChunkIndex ? .played : .idle
        }
    }

    private func makeSnapshot() -> PlaybackSnapshot {
        let lowestInFlightChunk = inFlightTasks.keys
            .compactMap { idx -> Int? in
                guard idx >= 0, idx < workItems.count else { return nil }
                return workItems[idx].chunkIndex
            }
            .min()

        return PlaybackSnapshot(
            isPlaying: isPlaying,
            activeChunkIndex: activeChunkIndex,
            activeWordIndex: activeWordIndex,
            inFlightChunkIndex: lowestInFlightChunk,
            chunkStates: chunkStates,
            activeEngineKind: activeEngineKind,
            speed: speed,
            generationID: generationID,
            isFinished: isFinished,
            lastErrorMessage: lastErrorMessage
        )
    }

    private func broadcastSnapshot() {
        let snapshot = makeSnapshot()
        for continuation in snapshotContinuations.values {
            continuation.yield(snapshot)
        }
    }
}
