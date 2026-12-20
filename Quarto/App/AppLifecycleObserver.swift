import AppKit
import Foundation

/// Observes application lifecycle events (`NSApplication.willTerminateNotification` and
/// `NSApplication.willResignActiveNotification`) to guarantee playback position is persisted
/// cleanly on quit and system integrations (`GlobalHotkeyManager`, `NowPlayingController`)
/// tear down safely.
@MainActor
final class AppLifecycleObserver {
    private var tokens: [NSObjectProtocol] = []

    func start(
        onSaveProgress: @escaping @MainActor () -> Void,
        onWillTerminate: @escaping @MainActor () -> Void
    ) {
        stop()

        let center = NotificationCenter.default

        let resignToken = center.addObserver(
            forName: NSApplication.willResignActiveNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                onSaveProgress()
            }
        }
        tokens.append(resignToken)

        let terminateToken = center.addObserver(
            forName: NSApplication.willTerminateNotification,
            object: nil,
            queue: .main
        ) { _ in
            // Execute synchronously on main thread during termination so SwiftData save
            // completes before the process exits.
            MainActor.assumeIsolated {
                onSaveProgress()
                onWillTerminate()
            }
        }
        tokens.append(terminateToken)
    }

    func stop() {
        let center = NotificationCenter.default
        for token in tokens {
            center.removeObserver(token)
        }
        tokens.removeAll()
    }
}
