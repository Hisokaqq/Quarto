import Foundation
import MediaPlayer

/// Callbacks wired to macOS hardware media keys (F7/F8/F9), AirPods controls,
/// and the macOS Control Center Now Playing widget.
struct NowPlayingCommandHandlers: Sendable {
    let onPlay: @MainActor @Sendable () -> Void
    let onPause: @MainActor @Sendable () -> Void
    let onTogglePlayPause: @MainActor @Sendable () -> Void
    let onNextSentence: @MainActor @Sendable () -> Void
    let onPreviousSentence: @MainActor @Sendable () -> Void
}

/// Integrates `MPRemoteCommandCenter.shared()` and `MPNowPlayingInfoCenter.default()`,
/// explicitly maintaining `playbackState` (`.playing`, `.paused`, `.stopped`) as required
/// on macOS for reliable hardware media key and Control Center routing.
@MainActor
final class NowPlayingController {
    private let commandCenter: MPRemoteCommandCenter
    private let infoCenter: MPNowPlayingInfoCenter

    private var commandTokens: [(MPRemoteCommand, Any)] = []
    private var isConfigured = false

    init(
        commandCenter: MPRemoteCommandCenter = .shared(),
        infoCenter: MPNowPlayingInfoCenter = .default()
    ) {
        self.commandCenter = commandCenter
        self.infoCenter = infoCenter
    }

    func configure(handlers: NowPlayingCommandHandlers) {
        teardown()

        register(commandCenter.playCommand) {
            Task { @MainActor in handlers.onPlay() }
            return .success
        }
        register(commandCenter.pauseCommand) {
            Task { @MainActor in handlers.onPause() }
            return .success
        }
        register(commandCenter.togglePlayPauseCommand) {
            Task { @MainActor in handlers.onTogglePlayPause() }
            return .success
        }
        register(commandCenter.nextTrackCommand) {
            Task { @MainActor in handlers.onNextSentence() }
            return .success
        }
        register(commandCenter.previousTrackCommand) {
            Task { @MainActor in handlers.onPreviousSentence() }
            return .success
        }

        // Disable unsupported scrubbing / bookmarking commands so Control Center stays clean.
        commandCenter.changePlaybackPositionCommand.isEnabled = false
        commandCenter.skipForwardCommand.isEnabled = false
        commandCenter.skipBackwardCommand.isEnabled = false

        isConfigured = true
        infoCenter.playbackState = .stopped
    }

    /// Updates Now Playing metadata and explicit `playbackState` for Control Center and media keys.
    func update(
        title: String,
        subtitle: String,
        isPlaying: Bool,
        hasActiveDocument: Bool,
        playbackRate: Double,
        activeChunkIndex: Int,
        totalChunks: Int,
        estimatedElapsedSeconds: TimeInterval,
        estimatedTotalSeconds: TimeInterval
    ) {
        guard hasActiveDocument else {
            clear()
            return
        }

        let clampedDuration = max(1.0, estimatedTotalSeconds)
        let clampedElapsed = max(0.0, min(estimatedElapsedSeconds, clampedDuration))

        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: subtitle,
            MPMediaItemPropertyPlaybackDuration: clampedDuration,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: clampedElapsed,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? playbackRate : 0.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue
        ]

        if totalChunks > 0 {
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = totalChunks
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = max(0, min(activeChunkIndex, totalChunks - 1))
        }

        infoCenter.nowPlayingInfo = info
        infoCenter.playbackState = isPlaying ? .playing : .paused

        commandCenter.nextTrackCommand.isEnabled = totalChunks > 1 && activeChunkIndex < totalChunks - 1
        commandCenter.previousTrackCommand.isEnabled = totalChunks > 1 && activeChunkIndex > 0
    }

    func clear() {
        infoCenter.nowPlayingInfo = nil
        infoCenter.playbackState = .stopped
    }

    func teardown() {
        guard isConfigured else { return }
        for (command, token) in commandTokens {
            command.removeTarget(token)
            command.isEnabled = false
        }
        commandTokens.removeAll()
        isConfigured = false
        clear()
    }

    // MARK: - Private Helpers

    private func register(
        _ command: MPRemoteCommand,
        handler: @escaping @Sendable () -> MPRemoteCommandHandlerStatus
    ) {
        command.isEnabled = true
        let token = command.addTarget { _ in
            handler()
        }
        commandTokens.append((command, token))
    }
}
