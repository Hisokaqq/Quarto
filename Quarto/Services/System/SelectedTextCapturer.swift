import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

/// Outcome of attempting to capture selected text from whichever macOS app is currently frontmost.
enum SelectedTextCaptureResult: Sendable, Equatable {
    case captured(text: String, sourceAppName: String?)
    case accessibilityPermissionRequired
    case noSelection(sourceAppName: String?)
}

/// Captures selected text from the frontmost macOS application using a two-step strategy:
/// 1. Direct Accessibility query (`kAXFocusedUIElementAttribute` -> `kAXSelectedTextAttribute`).
/// 2. Clipboard-preserving `CGEvent` `Cmd+C` fallback for browsers/Electron apps where
///    `kAXSelectedTextAttribute` is empty or unsupported — snapshotting all `NSPasteboard.general`
///    items before posting `Cmd+C`, waiting ~120–150 ms for `changeCount` to advance, reading the
///    copied text, and restoring the user's original clipboard contents immediately afterward.
@MainActor
final class SelectedTextCapturer {
    private struct PasteboardItemSnapshot {
        let payloads: [(NSPasteboard.PasteboardType, Data)]
    }

    /// Captures selected text from the currently focused app.
    func captureSelectedText() async -> SelectedTextCaptureResult {
        guard AXIsProcessTrusted() else {
            return .accessibilityPermissionRequired
        }

        let frontApp = NSWorkspace.shared.frontmostApplication
        let sourceAppName = frontApp?.localizedName

        // Step 1: Fast, non-intrusive AXUIElement selected-text read.
        if let axText = readSelectedTextViaAccessibility() {
            let trimmed = axText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return .captured(text: trimmed, sourceAppName: sourceAppName)
            }
        }

        // Step 2: Clipboard-preserving CGEvent Cmd+C fallback for Electron/browser/custom views.
        if let clipboardText = await readSelectedTextViaClipboardFallback() {
            let trimmed = clipboardText.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return .captured(text: trimmed, sourceAppName: sourceAppName)
            }
        }

        return .noSelection(sourceAppName: sourceAppName)
    }

    // MARK: - Step 1: AXUIElement

    private func readSelectedTextViaAccessibility() -> String? {
        let systemWide = AXUIElementCreateSystemWide()
        var focusedRef: CFTypeRef?
        let focusStatus = AXUIElementCopyAttributeValue(
            systemWide,
            kAXFocusedUIElementAttribute as CFString,
            &focusedRef
        )
        guard focusStatus == .success, let focusedRef else {
            return nil
        }

        // Verify CFType matches AXUIElement before downcasting.
        guard CFGetTypeID(focusedRef) == AXUIElementGetTypeID() else {
            return nil
        }
        let focusedElement = unsafeDowncast(focusedRef, to: AXUIElement.self)

        var selectedTextRef: CFTypeRef?
        let textStatus = AXUIElementCopyAttributeValue(
            focusedElement,
            kAXSelectedTextAttribute as CFString,
            &selectedTextRef
        )
        if textStatus == .success, let text = selectedTextRef as? String, !text.isEmpty {
            return text
        }

        // Fallback AX path: some native text views expose `kAXSelectedTextRangeAttribute` + `kAXValueAttribute`.
        var rangeRef: CFTypeRef?
        var valueRef: CFTypeRef?
        if AXUIElementCopyAttributeValue(focusedElement, kAXSelectedTextRangeAttribute as CFString, &rangeRef) == .success,
           AXUIElementCopyAttributeValue(focusedElement, kAXValueAttribute as CFString, &valueRef) == .success,
           let rangeRef,
           CFGetTypeID(rangeRef) == AXValueGetTypeID(),
           let fullValue = valueRef as? String {
            let axValue = unsafeDowncast(rangeRef, to: AXValue.self)
            var cfRange = CFRange(location: 0, length: 0)
            if AXValueGetValue(axValue, .cfRange, &cfRange), cfRange.length > 0 {
                let nsString = fullValue as NSString
                let start = max(0, cfRange.location)
                let length = min(cfRange.length, max(0, nsString.length - start))
                if length > 0 {
                    return nsString.substring(with: NSRange(location: start, length: length))
                }
            }
        }

        return nil
    }

    // MARK: - Step 2: Clipboard-Preserving CGEvent Cmd+C Fallback

    private func readSelectedTextViaClipboardFallback() async -> String? {
        let pasteboard = NSPasteboard.general
        let savedItems = snapshotPasteboard(pasteboard)
        let baselineChangeCount = pasteboard.changeCount

        // Give the user's hotkey modifiers a brief moment to settle, then synthesize a clean Cmd+C.
        try? await Task.sleep(for: .milliseconds(25))
        postSyntheticCommandC()

        // Poll up to ~150 ms for the frontmost app to write the selection to NSPasteboard.general.
        var copiedText: String?
        let pollAttempts = 10
        for _ in 0..<pollAttempts {
            try? await Task.sleep(for: .milliseconds(15))
            if pasteboard.changeCount != baselineChangeCount {
                copiedText = pasteboard.string(forType: .string)
                break
            }
        }

        // Restore original clipboard contents immediately so the user's clipboard is untouched.
        if pasteboard.changeCount != baselineChangeCount {
            restorePasteboard(pasteboard, from: savedItems)
        }

        return copiedText
    }

    private func postSyntheticCommandC() {
        guard let source = CGEventSource(stateID: .combinedSessionState) else { return }
        let cKeyCode = CGKeyCode(kVK_ANSI_C)

        guard let keyDown = CGEvent(keyboardEventSource: source, virtualKey: cKeyCode, keyDown: true),
              let keyUp = CGEvent(keyboardEventSource: source, virtualKey: cKeyCode, keyDown: false) else {
            return
        }

        // Explicitly apply only `.maskCommand` so held hotkey modifiers (e.g., Control/Option)
        // do not turn Cmd+C into Control+Option+Cmd+C.
        keyDown.flags = .maskCommand
        keyUp.flags = .maskCommand

        keyDown.post(tap: .cghidEventTap)
        keyUp.post(tap: .cghidEventTap)
    }

    private func snapshotPasteboard(_ pasteboard: NSPasteboard) -> [PasteboardItemSnapshot] {
        guard let items = pasteboard.pasteboardItems, !items.isEmpty else { return [] }
        return items.compactMap { item in
            var payloads: [(NSPasteboard.PasteboardType, Data)] = []
            for type in item.types {
                if let data = item.data(forType: type) {
                    payloads.append((type, data))
                }
            }
            return payloads.isEmpty ? nil : PasteboardItemSnapshot(payloads: payloads)
        }
    }

    private func restorePasteboard(_ pasteboard: NSPasteboard, from snapshots: [PasteboardItemSnapshot]) {
        pasteboard.clearContents()
        guard !snapshots.isEmpty else { return }

        var restoredItems: [NSPasteboardItem] = []
        restoredItems.reserveCapacity(snapshots.count)

        for snapshot in snapshots {
            let item = NSPasteboardItem()
            for (type, data) in snapshot.payloads {
                item.setData(data, forType: type)
            }
            restoredItems.append(item)
        }
        pasteboard.writeObjects(restoredItems)
    }
}
