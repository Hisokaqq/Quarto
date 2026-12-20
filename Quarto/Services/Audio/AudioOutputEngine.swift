@preconcurrency import AVFoundation
import Foundation
import os

/// Snapshot of the currently playing audio buffer's upstream timeline position.
struct AudioPlaybackProgress: Sendable, Equatable {
    let workIndex: Int
    let chunkIndex: Int
    let generationID: UInt64
    /// Unscaled elapsed seconds inside the current buffer, derived upstream of `AVAudioUnitTimePitch`.
    let elapsedSeconds: TimeInterval
    let timings: [WordTiming]
}

/// Abstraction over the `AVAudioEngine` playback graph so `SynthesisCoordinator` can be tested
/// deterministically without audio hardware.
protocol AudioOutputDriver: Sendable {
    func setRate(_ rate: Double) async
    func schedule(
        audio: SynthesizedAudio,
        workIndex: Int,
        chunkIndex: Int,
        generationID: UInt64,
        timings: [WordTiming],
        onFinished: @escaping @Sendable (Int, UInt64) -> Void
    ) async throws
    func play() async throws
    func pause() async
    func stop(newGenerationID: UInt64) async
    func currentProgress() async -> AudioPlaybackProgress?
}

enum AudioOutputError: Error, LocalizedError, Sendable {
    case invalidSourceFormat(Double)
    case converterCreationFailed(from: Double, to: Double)
    case bufferAllocationFailed
    case conversionFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidSourceFormat(let rate):
            return "Invalid audio sample rate: \(rate) Hz."
        case .converterCreationFailed(let from, let to):
            return "Could not create AVAudioConverter from \(from) Hz to \(to) Hz."
        case .bufferAllocationFailed:
            return "Failed to allocate AVAudioPCMBuffer."
        case .conversionFailed(let message):
            return "Audio sample-rate conversion failed: \(message)"
        }
    }
}

/// Native macOS audio graph (`AVAudioPlayerNode` -> `AVAudioUnitTimePitch` -> `mainMixerNode`)
/// with unified 44.1 kHz mono Float32 conversion via `AVAudioConverter`, pitch-preserved speed
/// control (`0.5×`–`3.0×`), upstream timing for speed-invariant word highlights, and
/// `generationID`-guarded cancellation safety. Never uses iOS-only `AVAudioSession`.
actor AudioOutputEngine: AudioOutputDriver {
    static let canonicalSampleRate: Double = 44_100
    static let minRate: Double = 0.5
    static let maxRate: Double = 3.0

    private struct ScheduledBufferEntry: Sendable {
        let workIndex: Int
        let chunkIndex: Int
        let generationID: UInt64
        let startSampleTime: AVAudioFramePosition
        let frameCount: AVAudioFramePosition
        let timings: [WordTiming]
    }

    private let engine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let timePitch = AVAudioUnitTimePitch()
    private let canonicalFormat: AVAudioFormat

    private var activeGenerationID: UInt64 = 0
    private var currentRate: Double = 1.0
    private var isPaused = false
    private var scheduledEntries: [ScheduledBufferEntry] = []
    private var nextStartSampleTime: AVAudioFramePosition = 0

    init() {
        let format = AVAudioFormat(
            standardFormatWithSampleRate: Self.canonicalSampleRate,
            channels: 1
        )!
        self.canonicalFormat = format

        engine.attach(playerNode)
        engine.attach(timePitch)
        engine.connect(playerNode, to: timePitch, format: format)
        engine.connect(timePitch, to: engine.mainMixerNode, format: format)
        timePitch.rate = 1.0
        timePitch.pitch = 0.0
    }

    func setRate(_ rate: Double) async {
        let clamped = max(Self.minRate, min(Self.maxRate, rate))
        currentRate = clamped
        timePitch.rate = Float(clamped)
    }

    func schedule(
        audio: SynthesizedAudio,
        workIndex: Int,
        chunkIndex: Int,
        generationID: UInt64,
        timings: [WordTiming],
        onFinished: @escaping @Sendable (Int, UInt64) -> Void
    ) async throws {
        // Ignore stale schedule requests arriving after a newer seek/stop.
        if generationID < activeGenerationID {
            return
        }
        activeGenerationID = generationID

        let pcmBuffer = try Self.convertToCanonicalBuffer(
            samples: audio.samples,
            sourceSampleRate: audio.sampleRate
        )
        let frameCount = AVAudioFramePosition(pcmBuffer.frameLength)
        guard frameCount > 0 else {
            onFinished(workIndex, generationID)
            return
        }

        try startEngineIfNeeded()

        let startSample = nextStartSampleTime
        nextStartSampleTime += frameCount

        let entry = ScheduledBufferEntry(
            workIndex: workIndex,
            chunkIndex: chunkIndex,
            generationID: generationID,
            startSampleTime: startSample,
            frameCount: frameCount,
            timings: timings
        )
        scheduledEntries.append(entry)

        playerNode.scheduleBuffer(pcmBuffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task {
                await self?.handleBufferPlayedBack(
                    workIndex: workIndex,
                    generationID: generationID,
                    onFinished: onFinished
                )
            }
        }
    }

    func play() async throws {
        try startEngineIfNeeded()
        isPaused = false
        if !playerNode.isPlaying {
            playerNode.play()
        }
    }

    func pause() async {
        isPaused = true
        if playerNode.isPlaying {
            playerNode.pause()
        }
    }

    func stop(newGenerationID: UInt64) async {
        activeGenerationID = newGenerationID
        isPaused = false
        scheduledEntries.removeAll()
        nextStartSampleTime = 0
        playerNode.stop()
        playerNode.reset()
    }

    func currentProgress() async -> AudioPlaybackProgress? {
        guard !scheduledEntries.isEmpty,
              let lastRenderTime = playerNode.lastRenderTime,
              let playerTime = playerNode.playerTime(forNodeTime: lastRenderTime)
        else {
            return nil
        }

        // `playerTime` is measured upstream of `AVAudioUnitTimePitch`, so `sampleTime` advances
        // strictly in unscaled source frames at `canonicalSampleRate` even when speed changes mid-word.
        let currentSample = playerTime.sampleTime

        let activeEntry: ScheduledBufferEntry
        if let matching = scheduledEntries.first(where: {
            currentSample >= $0.startSampleTime && currentSample < ($0.startSampleTime + $0.frameCount)
        }) {
            activeEntry = matching
        } else if let first = scheduledEntries.first, currentSample < first.startSampleTime {
            activeEntry = first
        } else if let last = scheduledEntries.last {
            activeEntry = last
        } else {
            return nil
        }

        let localFrames = max(0, currentSample - activeEntry.startSampleTime)
        let elapsedSeconds = min(
            Double(activeEntry.frameCount) / Self.canonicalSampleRate,
            Double(localFrames) / Self.canonicalSampleRate
        )

        return AudioPlaybackProgress(
            workIndex: activeEntry.workIndex,
            chunkIndex: activeEntry.chunkIndex,
            generationID: activeEntry.generationID,
            elapsedSeconds: elapsedSeconds,
            timings: activeEntry.timings
        )
    }

    // MARK: - Sample-Rate Unification (Kokoro 24 kHz & Supertonic-3 44.1 kHz -> 44.1 kHz mono Float32)

    nonisolated static func convertToCanonicalBuffer(
        samples: [Float],
        sourceSampleRate: Double
    ) throws -> AVAudioPCMBuffer {
        guard sourceSampleRate > 0, !samples.isEmpty else {
            throw AudioOutputError.invalidSourceFormat(sourceSampleRate)
        }

        guard let targetFormat = AVAudioFormat(
            standardFormatWithSampleRate: canonicalSampleRate,
            channels: 1
        ) else {
            throw AudioOutputError.bufferAllocationFailed
        }

        // Fast path: already at canonical 44.1 kHz mono Float32 (e.g., Supertonic-3).
        if abs(sourceSampleRate - canonicalSampleRate) < 1.0 {
            let frameCount = AVAudioFrameCount(samples.count)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: frameCount),
                  let channelData = buffer.floatChannelData?[0]
            else {
                throw AudioOutputError.bufferAllocationFailed
            }
            buffer.frameLength = frameCount
            samples.withUnsafeBufferPointer { src in
                if let base = src.baseAddress {
                    channelData.update(from: base, count: samples.count)
                }
            }
            return buffer
        }

        // Resample via `AVAudioConverter` (e.g., Kokoro 24 kHz -> 44.1 kHz mono Float32).
        guard let sourceFormat = AVAudioFormat(
            standardFormatWithSampleRate: sourceSampleRate,
            channels: 1
        ) else {
            throw AudioOutputError.invalidSourceFormat(sourceSampleRate)
        }

        let sourceFrameCount = AVAudioFrameCount(samples.count)
        guard let sourceBuffer = AVAudioPCMBuffer(pcmFormat: sourceFormat, frameCapacity: sourceFrameCount),
              let sourceChannelData = sourceBuffer.floatChannelData?[0]
        else {
            throw AudioOutputError.bufferAllocationFailed
        }
        sourceBuffer.frameLength = sourceFrameCount
        samples.withUnsafeBufferPointer { src in
            if let base = src.baseAddress {
                sourceChannelData.update(from: base, count: samples.count)
            }
        }

        guard let converter = AVAudioConverter(from: sourceFormat, to: targetFormat) else {
            throw AudioOutputError.converterCreationFailed(from: sourceSampleRate, to: canonicalSampleRate)
        }

        let ratio = canonicalSampleRate / sourceSampleRate
        let estimatedOutputFrames = AVAudioFrameCount(ceil(Double(sourceFrameCount) * ratio)) + 64
        guard let outputBuffer = AVAudioPCMBuffer(
            pcmFormat: targetFormat,
            frameCapacity: estimatedOutputFrames
        ) else {
            throw AudioOutputError.bufferAllocationFailed
        }

        let providedInput = OSAllocatedUnfairLock(initialState: false)
        var conversionError: NSError?

        let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
            let alreadyProvided = providedInput.withLock { flag -> Bool in
                if flag { return true }
                flag = true
                return false
            }
            if alreadyProvided {
                outStatus.pointee = .endOfStream
                return nil
            }
            outStatus.pointee = .haveData
            return sourceBuffer
        }

        if let conversionError {
            throw AudioOutputError.conversionFailed(conversionError.localizedDescription)
        }
        if status == .error || outputBuffer.frameLength == 0 {
            throw AudioOutputError.conversionFailed("Converter returned status \(status.rawValue).")
        }

        return outputBuffer
    }

    // MARK: - Private Helpers

    private func startEngineIfNeeded() throws {
        if !engine.isRunning {
            engine.prepare()
            try engine.start()
        }
    }

    private func handleBufferPlayedBack(
        workIndex: Int,
        generationID: UInt64,
        onFinished: @escaping @Sendable (Int, UInt64) -> Void
    ) {
        // Discard stale completion callbacks triggered by `playerNode.stop()` after seek/pause.
        guard generationID == activeGenerationID else {
            return
        }
        if let idx = scheduledEntries.firstIndex(where: { $0.workIndex == workIndex && $0.generationID == generationID }) {
            scheduledEntries.remove(at: idx)
        }
        onFinished(workIndex, generationID)
    }
}
