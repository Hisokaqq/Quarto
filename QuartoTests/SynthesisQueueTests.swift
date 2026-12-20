import AVFoundation
import Foundation
import Testing
@testable import Quarto

// MARK: - Deterministic Test Doubles

/// Configurable `TTSEngine` actor with per-chunk delays, failure injection, readiness toggling,
/// call recording, and cancellation tracking.
actor MockTTSEngine: TTSEngine {
    nonisolated let kind: TTSEngineKind
    nonisolated let supportedLanguages: Set<TextLanguage>

    private var ready: Bool
    private var perChunkDelays: [Int: Duration]
    private var defaultDelay: Duration
    private var failingChunks: Set<Int>
    private var failAll: Bool
    private var sampleRate: Double

    private(set) var synthesizedChunkIndices: [Int] = []
    private(set) var cancelledChunkIndices: [Int] = []
    private(set) var activeInFlightCount: Int = 0
    private(set) var callCount: Int = 0

    init(
        kind: TTSEngineKind = .kokoro,
        supportedLanguages: Set<TextLanguage> = [.english, .german],
        ready: Bool = true,
        defaultDelay: Duration = .milliseconds(5),
        perChunkDelays: [Int: Duration] = [:],
        failingChunks: Set<Int> = [],
        failAll: Bool = false,
        sampleRate: Double = 24_000
    ) {
        self.kind = kind
        self.supportedLanguages = supportedLanguages
        self.ready = ready
        self.defaultDelay = defaultDelay
        self.perChunkDelays = perChunkDelays
        self.failingChunks = failingChunks
        self.failAll = failAll
        self.sampleRate = sampleRate
    }

    func setReady(_ newValue: Bool) {
        ready = newValue
    }

    func isReady() async -> Bool {
        ready
    }

    func synthesize(_ request: TTSSynthesisRequest) async throws -> SynthesizedAudio {
        callCount += 1
        activeInFlightCount += 1
        defer { activeInFlightCount -= 1 }

        let delay = perChunkDelays[request.chunkIndex] ?? defaultDelay
        if delay > .zero {
            do {
                try await Task.sleep(for: delay)
            } catch is CancellationError {
                cancelledChunkIndices.append(request.chunkIndex)
                throw CancellationError()
            }
        }

        if Task.isCancelled {
            cancelledChunkIndices.append(request.chunkIndex)
            throw CancellationError()
        }

        if failAll || failingChunks.contains(request.chunkIndex) {
            throw TTSEngineError.synthesisFailed("Injected mock failure on chunk \(request.chunkIndex)")
        }

        synthesizedChunkIndices.append(request.chunkIndex)
        let sampleCount = max(240, Int(sampleRate * 0.25))
        return SynthesizedAudio(
            samples: Array(repeating: 0.1, count: sampleCount),
            sampleRate: sampleRate,
            duration: 0.25,
            engineKind: kind
        )
    }

    func unload() async {}
}

/// Deterministic `AudioOutputDriver` that records scheduled chunk order and lets tests
/// manually trigger buffer playback completion (including stale `generationID` callbacks!).
actor MockAudioOutputDriver: AudioOutputDriver {
    struct ScheduledRecord: Sendable {
        let workIndex: Int
        let chunkIndex: Int
        let generationID: UInt64
        let onFinished: @Sendable (Int, UInt64) -> Void
    }

    private(set) var scheduledChunkOrder: [Int] = []
    private(set) var scheduledRecords: [ScheduledRecord] = []
    private(set) var isPlaying = false
    private(set) var isPaused = false
    private(set) var rate: Double = 1.0
    private(set) var activeGenerationID: UInt64 = 0

    func setRate(_ rate: Double) async {
        self.rate = rate
    }

    func schedule(
        audio: SynthesizedAudio,
        workIndex: Int,
        chunkIndex: Int,
        generationID: UInt64,
        timings: [WordTiming],
        onFinished: @escaping @Sendable (Int, UInt64) -> Void
    ) async throws {
        scheduledChunkOrder.append(chunkIndex)
        scheduledRecords.append(
            ScheduledRecord(
                workIndex: workIndex,
                chunkIndex: chunkIndex,
                generationID: generationID,
                onFinished: onFinished
            )
        )
    }

    func play() async throws {
        isPlaying = true
        isPaused = false
    }

    func pause() async {
        isPlaying = false
        isPaused = true
    }

    func stop(newGenerationID: UInt64) async {
        activeGenerationID = newGenerationID
        isPlaying = false
        isPaused = false
        scheduledRecords.removeAll()
    }

    func currentProgress() async -> AudioPlaybackProgress? {
        nil
    }

    /// Manually completes the oldest scheduled record for the current generation.
    @discardableResult
    func finishNextScheduledBuffer() -> ScheduledRecord? {
        guard !scheduledRecords.isEmpty else { return nil }
        let record = scheduledRecords.removeFirst()
        record.onFinished(record.workIndex, record.generationID)
        return record
    }

    /// Captures the oldest scheduled record without firing it yet (for testing stale callbacks).
    func popFirstRecordWithoutFiring() -> ScheduledRecord? {
        guard !scheduledRecords.isEmpty else { return nil }
        return scheduledRecords.removeFirst()
    }
}

/// Deterministic `FallbackSpeechDriver` recording fallback utterances and firing word/finish callbacks.
actor MockFallbackSpeechDriver: FallbackSpeechDriver {
    struct SpokenCall: Sendable {
        let chunkIndex: Int
        let text: String
        let language: TextLanguage
        let generationID: UInt64
    }

    private(set) var spokenCalls: [SpokenCall] = []
    private(set) var stopCount: Int = 0
    private let autoCompleteDelay: Duration?

    init(autoCompleteDelay: Duration? = .milliseconds(10)) {
        self.autoCompleteDelay = autoCompleteDelay
    }

    func speak(
        slice: TextChunkSlice,
        language: TextLanguage,
        rateMultiplier: Double,
        preferredVoiceID: String?,
        generationID: UInt64,
        onWordHighlight: @escaping @Sendable (Int, UInt64) -> Void,
        onComplete: @escaping @Sendable (UInt64, Bool) -> Void
    ) async {
        spokenCalls.append(
            SpokenCall(
                chunkIndex: slice.chunkIndex,
                text: slice.spokenText,
                language: language,
                generationID: generationID
            )
        )

        if let firstWord = slice.words.first {
            onWordHighlight(firstWord.wordIndex, generationID)
        }

        if let delay = autoCompleteDelay {
            Task {
                try? await Task.sleep(for: delay)
                if let lastWord = slice.words.last {
                    onWordHighlight(lastWord.wordIndex, generationID)
                }
                onComplete(generationID, true)
            }
        }
    }

    func pause() async {}
    func resume() async {}
    func stop() async {
        stopCount += 1
    }
}

// MARK: - Helpers

private func makeTestChunks(count: Int) -> [TextChunk] {
    let sentences = (0..<count).map { "Sentence number \($0) has several distinct words." }
    let text = sentences.joined(separator: " ")
    return TextChunker().chunk(text, applyFastStart: false)
}

private func waitUntil(
    timeout: Duration = .seconds(2),
    pollInterval: Duration = .milliseconds(10),
    condition: @Sendable () async -> Bool
) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() {
            return true
        }
        try? await Task.sleep(for: pollInterval)
    }
    return await condition()
}

// MARK: - Test Suite

@Suite("SynthesisCoordinator & AudioOutputEngine")
struct SynthesisQueueTests {

    @Test("Maintains bounded 2–3 chunk lookahead without synthesizing entire document and drops consumed buffers")
    func boundedLookaheadAndBufferDrop() async {
        let chunks = makeTestChunks(count: 10)
        #expect(chunks.count == 10)

        let engine = MockTTSEngine(kind: .kokoro, defaultDelay: .milliseconds(5))
        let audio = MockAudioOutputDriver()
        let fallback = MockFallbackSpeechDriver()

        let coordinator = SynthesisCoordinator(
            engines: [.kokoro: engine],
            audioOutput: audio,
            fallbackDriver: fallback,
            lookaheadCount: 3,
            maxConcurrentSyntheses: 2,
            applyFastStartOnSeek: false
        )

        await coordinator.loadDocument(chunks: chunks, language: .english)
        await coordinator.play()

        // Active chunk 0 + 3 lookahead chunks = 4 chunks synthesized max (chunks 0, 1, 2, 3).
        let reachedInitialWindow = await waitUntil {
            await audio.scheduledChunkOrder.count == 4
        }
        #expect(reachedInitialWindow)
        #expect(await audio.scheduledChunkOrder == [0, 1, 2, 3])
        #expect(await engine.callCount == 4)
        #expect(await coordinator.readyBufferCount() == 0)
        #expect(await coordinator.scheduledBufferCount() == 4)

        // Ensure it stays bounded and does NOT synthesize chunk 4..9 while chunk 0 is still playing.
        try? await Task.sleep(for: .milliseconds(60))
        #expect(await engine.callCount == 4)

        // Finish chunk 0: its buffer is dropped, chunk 0 becomes `.played`, and chunk 4 is synthesized.
        await audio.finishNextScheduledBuffer()
        let synthesizedChunk4 = await waitUntil {
            await audio.scheduledChunkOrder.count == 5
        }
        #expect(synthesizedChunk4)
        #expect(await audio.scheduledChunkOrder == [0, 1, 2, 3, 4])
        #expect(await coordinator.scheduledBufferCount() == 4)

        let snapshot = await coordinator.currentSnapshot()
        #expect(snapshot.activeChunkIndex == 1)
        #expect(snapshot.chunkStates[0] == .played)
        #expect(snapshot.chunkStates[1] == .playing)
    }

    @Test("Tracks inFlightChunkIndex and synthesizing state transitions")
    func tracksInFlightStateTransitions() async {
        let chunks = makeTestChunks(count: 5)
        let engine = MockTTSEngine(
            kind: .kokoro,
            defaultDelay: .milliseconds(120)
        )
        let audio = MockAudioOutputDriver()
        let fallback = MockFallbackSpeechDriver()

        let coordinator = SynthesisCoordinator(
            engines: [.kokoro: engine],
            audioOutput: audio,
            fallbackDriver: fallback,
            lookaheadCount: 2,
            maxConcurrentSyntheses: 1,
            applyFastStartOnSeek: false
        )

        await coordinator.loadDocument(chunks: chunks, language: .english)
        await coordinator.play()

        let sawChunk0Synthesizing = await waitUntil {
            let snap = await coordinator.currentSnapshot()
            return snap.inFlightChunkIndex == 0 && snap.chunkStates[0] == .synthesizing
        }
        #expect(sawChunk0Synthesizing)

        // Wait for chunk 0 to start playing and chunk 1 to become in-flight synthesizing.
        let sawChunk1Synthesizing = await waitUntil {
            let snap = await coordinator.currentSnapshot()
            return snap.chunkStates[0] == .playing
                && snap.inFlightChunkIndex == 1
                && snap.chunkStates[1] == .synthesizing
        }
        #expect(sawChunk1Synthesizing)
    }

    @Test("Preserves strict sequential output order when chunk N+1 finishes faster than N")
    func preservesOrderWhenNextChunkFinishesFaster() async {
        let chunks = makeTestChunks(count: 4)
        // Chunk 0 is intentionally much slower than Chunk 1.
        let engine = MockTTSEngine(
            kind: .kokoro,
            defaultDelay: .milliseconds(10),
            perChunkDelays: [
                0: .milliseconds(140),
                1: .milliseconds(10),
                2: .milliseconds(10)
            ]
        )
        let audio = MockAudioOutputDriver()
        let fallback = MockFallbackSpeechDriver()

        let coordinator = SynthesisCoordinator(
            engines: [.kokoro: engine],
            audioOutput: audio,
            fallbackDriver: fallback,
            lookaheadCount: 2,
            maxConcurrentSyntheses: 2,
            applyFastStartOnSeek: false
        )

        await coordinator.loadDocument(chunks: chunks, language: .english)
        await coordinator.play()

        // Confirm chunk 1 finishes synthesis before chunk 0, yet is held in `readyBuffers` instead of scheduled early.
        let chunk1ReadyBeforeChunk0 = await waitUntil {
            let synthesized = await engine.synthesizedChunkIndices
            return synthesized.contains(1) && !synthesized.contains(0)
        }
        #expect(chunk1ReadyBeforeChunk0)
        #expect(await audio.scheduledChunkOrder.isEmpty)
        #expect(await coordinator.readyBufferCount() == 1)

        // Once chunk 0 finishes, audio scheduling flushes strictly in order [0, 1, 2].
        let flushedInOrder = await waitUntil {
            await audio.scheduledChunkOrder.count >= 3
        }
        #expect(flushedInOrder)
        #expect(await audio.scheduledChunkOrder == [0, 1, 2])
    }

    @Test("Ignores stale completion callbacks after seek via generationID")
    func ignoresStaleCallbacksAfterSeek() async {
        let chunks = makeTestChunks(count: 6)
        let engine = MockTTSEngine(kind: .kokoro, defaultDelay: .milliseconds(5))
        let audio = MockAudioOutputDriver()
        let fallback = MockFallbackSpeechDriver()

        let coordinator = SynthesisCoordinator(
            engines: [.kokoro: engine],
            audioOutput: audio,
            fallbackDriver: fallback,
            lookaheadCount: 2,
            maxConcurrentSyntheses: 2,
            applyFastStartOnSeek: false
        )

        await coordinator.loadDocument(chunks: chunks, language: .english)
        await coordinator.play()

        let scheduledInitial = await waitUntil {
            await audio.scheduledRecords.count >= 1
        }
        #expect(scheduledInitial)

        // Capture generation 1's completion callback before seeking away.
        let staleRecord = await audio.popFirstRecordWithoutFiring()
        #expect(staleRecord != nil)
        let oldGeneration = await coordinator.currentGenerationID()

        // Seek to chunk 4 (increments generationID).
        await coordinator.seek(toChunkIndex: 4, wordIndex: 2, autoPlay: true)
        let newGeneration = await coordinator.currentGenerationID()
        #expect(newGeneration > oldGeneration)

        let scheduledNew = await waitUntil {
            await audio.scheduledRecords.first?.chunkIndex == 4
        }
        #expect(scheduledNew)

        // Fire the stale callback from generation 1 — it MUST be ignored completely!
        staleRecord?.onFinished(staleRecord!.workIndex, staleRecord!.generationID)
        try? await Task.sleep(for: .milliseconds(40))

        let snap = await coordinator.currentSnapshot()
        #expect(snap.generationID == newGeneration)
        #expect(snap.activeChunkIndex == 4)
        #expect(snap.isPlaying)
        #expect(snap.chunkStates[4] == .playing)
    }

    @Test("Cancels in-flight synthesis tasks cleanly on pause and stop")
    func cancelsTasksOnPauseAndStop() async {
        let chunks = makeTestChunks(count: 5)
        let engine = MockTTSEngine(kind: .kokoro, defaultDelay: .seconds(5))
        let audio = MockAudioOutputDriver()
        let fallback = MockFallbackSpeechDriver()

        let coordinator = SynthesisCoordinator(
            engines: [.kokoro: engine],
            audioOutput: audio,
            fallbackDriver: fallback,
            lookaheadCount: 2,
            maxConcurrentSyntheses: 2,
            applyFastStartOnSeek: false
        )

        await coordinator.loadDocument(chunks: chunks, language: .english)
        await coordinator.play()

        let started = await waitUntil {
            let coordInFlight = await coordinator.inFlightTaskCount()
            let engineInFlight = await engine.activeInFlightCount
            return coordInFlight > 0 && engineInFlight > 0
        }
        #expect(started)

        await coordinator.pause()
        #expect(await coordinator.inFlightTaskCount() == 0)
        #expect(await coordinator.currentSnapshot().isPlaying == false)

        let sawCancellation = await waitUntil {
            !(await engine.cancelledChunkIndices.isEmpty)
        }
        #expect(sawCancellation)

        // Also verify stop() cancels cleanly and clears all state.
        await coordinator.play()
        let restarted = await waitUntil {
            await coordinator.inFlightTaskCount() > 0
        }
        #expect(restarted)

        await coordinator.stop()
        #expect(await coordinator.inFlightTaskCount() == 0)
        #expect(await coordinator.readyBufferCount() == 0)
        #expect(await coordinator.scheduledBufferCount() == 0)
    }

    @Test("Triggers AVSpeechSynthesizer fallback on mock failure and re-enters Core ML at next chunk boundary")
    func fallbackOnFailureAndSeamlessCoreMLReentry() async {
        let chunks = makeTestChunks(count: 3)
        // Chunk 0 fails neural synthesis; chunks 1 and 2 succeed!
        let engine = MockTTSEngine(
            kind: .supertonic3,
            supportedLanguages: [.english, .german],
            ready: true,
            defaultDelay: .milliseconds(5),
            failingChunks: [0],
            sampleRate: 44_100
        )
        let audio = MockAudioOutputDriver()
        let fallback = MockFallbackSpeechDriver(autoCompleteDelay: .milliseconds(25))

        let coordinator = SynthesisCoordinator(
            engines: [.supertonic3: engine],
            audioOutput: audio,
            fallbackDriver: fallback,
            voiceConfig: PlaybackVoiceConfig(language: .german),
            lookaheadCount: 2,
            maxConcurrentSyntheses: 1,
            applyFastStartOnSeek: false
        )

        await coordinator.loadDocument(chunks: chunks, language: .german)
        await coordinator.play()

        // Chunk 0 must fall back to SystemFallback while chunk 1 switches seamlessly back to Supertonic-3!
        let completedFallbackAndReentered = await waitUntil {
            let fallbackCount = await fallback.spokenCalls.count
            let audioScheduled = await audio.scheduledChunkOrder
            return fallbackCount == 1 && audioScheduled.contains(1)
        }
        #expect(completedFallbackAndReentered)

        let spokenCalls = await fallback.spokenCalls
        #expect(spokenCalls.count == 1)
        #expect(spokenCalls[0].chunkIndex == 0)
        #expect(spokenCalls[0].language == .german)

        let scheduledOrder = await audio.scheduledChunkOrder
        #expect(scheduledOrder.first == 1)
        #expect(await coordinator.currentSnapshot().activeEngineKind == .supertonic3)
    }

    @Test("AudioOutputEngine unifies 24 kHz Kokoro and 44.1 kHz Supertonic-3 samples to 44.1 kHz mono Float32")
    func audioFormatUnification() throws {
        // 24 kHz (Kokoro) -> 44.1 kHz canonical buffer.
        let kokoroSamples = (0..<2_400).map { sin(Float($0) * 0.1) * 0.25 }
        let resampled = try AudioOutputEngine.convertToCanonicalBuffer(
            samples: kokoroSamples,
            sourceSampleRate: 24_000
        )
        #expect(resampled.format.sampleRate == 44_100)
        #expect(resampled.format.channelCount == 1)
        #expect(resampled.frameLength >= 4_350 && resampled.frameLength <= 4_500)

        // 44.1 kHz (Supertonic-3) -> fast-path 44.1 kHz canonical buffer.
        let supertonicSamples = (0..<4_410).map { cos(Float($0) * 0.05) * 0.25 }
        let direct = try AudioOutputEngine.convertToCanonicalBuffer(
            samples: supertonicSamples,
            sourceSampleRate: 44_100
        )
        #expect(direct.format.sampleRate == 44_100)
        #expect(direct.format.channelCount == 1)
        #expect(direct.frameLength == 4_410)
    }
}
