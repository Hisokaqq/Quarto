import AppKit
import Carbon.HIToolbox
import Foundation

/// Value representation of a system-wide Carbon keyboard shortcut (`keyCode` + Carbon modifier mask).
struct GlobalHotkeyShortcut: Sendable, Equatable, Hashable {
    let keyCode: UInt32
    let carbonModifiers: UInt32

    static let `default` = GlobalHotkeyShortcut(
        keyCode: UInt32(kVK_ANSI_S),
        carbonModifiers: UInt32(controlKey | optionKey)
    )

    init(keyCode: UInt32, carbonModifiers: UInt32) {
        self.keyCode = keyCode
        self.carbonModifiers = carbonModifiers
    }

    init(keyCode: Int, carbonModifiers: Int) {
        self.keyCode = UInt32(max(0, keyCode))
        self.carbonModifiers = UInt32(max(0, carbonModifiers))
    }

    /// Converts AppKit `NSEvent.ModifierFlags` into Carbon's `RegisterEventHotKey` modifier mask.
    static func carbonModifiers(from flags: NSEvent.ModifierFlags) -> UInt32 {
        var mask: UInt32 = 0
        if flags.contains(.control) { mask |= UInt32(controlKey) }
        if flags.contains(.option) { mask |= UInt32(optionKey) }
        if flags.contains(.shift) { mask |= UInt32(shiftKey) }
        if flags.contains(.command) { mask |= UInt32(cmdKey) }
        return mask
    }

    /// Compact macOS symbol representation (e.g. `"⌃⌥S"`).
    var symbolDisplayString: String {
        var parts = ""
        if (carbonModifiers & UInt32(controlKey)) != 0 { parts += "⌃" }
        if (carbonModifiers & UInt32(optionKey)) != 0 { parts += "⌥" }
        if (carbonModifiers & UInt32(shiftKey)) != 0 { parts += "⇧" }
        if (carbonModifiers & UInt32(cmdKey)) != 0 { parts += "⌘" }
        parts += Self.keyLabel(for: keyCode)
        return parts
    }

    /// Readable representation (e.g. `"Control + Option + S"`).
    var readableDisplayString: String {
        var tokens: [String] = []
        if (carbonModifiers & UInt32(controlKey)) != 0 { tokens.append("Control") }
        if (carbonModifiers & UInt32(optionKey)) != 0 { tokens.append("Option") }
        if (carbonModifiers & UInt32(shiftKey)) != 0 { tokens.append("Shift") }
        if (carbonModifiers & UInt32(cmdKey)) != 0 { tokens.append("Command") }
        tokens.append(Self.keyLabel(for: keyCode))
        return tokens.joined(separator: " + ")
    }

    static func keyLabel(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_A: "A"
        case kVK_ANSI_B: "B"
        case kVK_ANSI_C: "C"
        case kVK_ANSI_D: "D"
        case kVK_ANSI_E: "E"
        case kVK_ANSI_F: "F"
        case kVK_ANSI_G: "G"
        case kVK_ANSI_H: "H"
        case kVK_ANSI_I: "I"
        case kVK_ANSI_J: "J"
        case kVK_ANSI_K: "K"
        case kVK_ANSI_L: "L"
        case kVK_ANSI_M: "M"
        case kVK_ANSI_N: "N"
        case kVK_ANSI_O: "O"
        case kVK_ANSI_P: "P"
        case kVK_ANSI_Q: "Q"
        case kVK_ANSI_R: "R"
        case kVK_ANSI_S: "S"
        case kVK_ANSI_T: "T"
        case kVK_ANSI_U: "U"
        case kVK_ANSI_V: "V"
        case kVK_ANSI_W: "W"
        case kVK_ANSI_X: "X"
        case kVK_ANSI_Y: "Y"
        case kVK_ANSI_Z: "Z"
        case kVK_ANSI_0: "0"
        case kVK_ANSI_1: "1"
        case kVK_ANSI_2: "2"
        case kVK_ANSI_3: "3"
        case kVK_ANSI_4: "4"
        case kVK_ANSI_5: "5"
        case kVK_ANSI_6: "6"
        case kVK_ANSI_7: "7"
        case kVK_ANSI_8: "8"
        case kVK_ANSI_9: "9"
        case kVK_Space: "Space"
        case kVK_Return: "Return"
        case kVK_Tab: "Tab"
        case kVK_F1: "F1"
        case kVK_F2: "F2"
        case kVK_F3: "F3"
        case kVK_F4: "F4"
        case kVK_F5: "F5"
        case kVK_F6: "F6"
        case kVK_F7: "F7"
        case kVK_F8: "F8"
        case kVK_F9: "F9"
        case kVK_F10: "F10"
        case kVK_F11: "F11"
        case kVK_F12: "F12"
        default: "Key \(keyCode)"
        }
    }
}

/// Registers a system-wide global hotkey via Carbon's `RegisterEventHotKey` so pressing the
/// configured shortcut from any macOS app triggers selected-text capture without needing a raw event tap.
@MainActor
final class GlobalHotkeyManager {
    private static let hotkeySignature: OSType = 0x4C524452 // 'LRDR'
    private static let hotkeyIdentifier: UInt32 = 1

    /// Active manager receiving Carbon `kEventHotKeyPressed` notifications on the main actor.
    private static weak var activeInstance: GlobalHotkeyManager?

    private var eventHandlerRef: EventHandlerRef?
    private var hotKeyRef: EventHotKeyRef?
    private var onTrigger: (@MainActor () -> Void)?
    private(set) var registeredShortcut: GlobalHotkeyShortcut?
    private(set) var lastRegistrationError: String?

    /// Installs the Carbon hotkey event handler and registers `shortcut`.
    @discardableResult
    func register(
        shortcut: GlobalHotkeyShortcut,
        onTrigger: @escaping @MainActor () -> Void
    ) -> Bool {
        self.onTrigger = onTrigger
        Self.activeInstance = self
        installHandlerIfNeeded()
        return reregister(shortcut: shortcut)
    }

    /// Updates the active global shortcut without tearing down the event handler.
    @discardableResult
    func reregister(shortcut: GlobalHotkeyShortcut) -> Bool {
        unregisterHotKeyOnly()
        installHandlerIfNeeded()

        let hotKeyID = EventHotKeyID(
            signature: Self.hotkeySignature,
            id: Self.hotkeyIdentifier
        )

        var newRef: EventHotKeyRef?
        let status = RegisterEventHotKey(
            shortcut.keyCode,
            shortcut.carbonModifiers,
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &newRef
        )

        if status == noErr, let newRef {
            hotKeyRef = newRef
            registeredShortcut = shortcut
            lastRegistrationError = nil
            return true
        } else {
            hotKeyRef = nil
            registeredShortcut = nil
            lastRegistrationError = "Could not register global shortcut \(shortcut.symbolDisplayString) (OSStatus \(status)). It may already be in use by another app."
            return false
        }
    }

    /// Temporarily unregisters the active hotkey (e.g., while recording a new shortcut in Settings).
    func pauseRegistration() {
        unregisterHotKeyOnly()
    }

    /// Completely tears down hotkey registration and the Carbon event handler.
    func unregisterAll() {
        unregisterHotKeyOnly()
        if let handler = eventHandlerRef {
            RemoveEventHandler(handler)
            eventHandlerRef = nil
        }
        onTrigger = nil
        if Self.activeInstance === self {
            Self.activeInstance = nil
        }
    }

    // MARK: - Private

    private func unregisterHotKeyOnly() {
        if let ref = hotKeyRef {
            UnregisterEventHotKey(ref)
            hotKeyRef = nil
        }
    }

    private func installHandlerIfNeeded() {
        guard eventHandlerRef == nil else { return }

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        var handlerRef: EventHandlerRef?
        let status = InstallEventHandler(
            GetApplicationEventTarget(),
            Self.carbonHotKeyCallback,
            1,
            &eventSpec,
            nil,
            &handlerRef
        )

        if status == noErr {
            eventHandlerRef = handlerRef
        }
    }

    private func handleHotKeyPressed() {
        onTrigger?()
    }

    private static let carbonHotKeyCallback: EventHandlerUPP = { _, event, _ in
        guard let event else { return noErr }
        var hotKeyID = EventHotKeyID()
        let status = GetEventParameter(
            event,
            EventParamName(kEventParamDirectObject),
            EventParamType(typeEventHotKeyID),
            nil,
            MemoryLayout<EventHotKeyID>.size,
            nil,
            &hotKeyID
        )

        guard status == noErr,
              hotKeyID.signature == GlobalHotkeyManager.hotkeySignature,
              hotKeyID.id == GlobalHotkeyManager.hotkeyIdentifier else {
            return noErr
        }

        Task { @MainActor in
            GlobalHotkeyManager.activeInstance?.handleHotKeyPressed()
        }
        return noErr
    }
}
