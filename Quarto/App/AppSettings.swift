import Foundation
import Observation

/// Global user preferences backed by `UserDefaults` (`@AppStorage`-compatible keys)
/// and observable across SwiftUI views and `ReaderViewModel`.
@MainActor
@Observable
final class AppSettings {
    enum Keys {
        static let englishEngineRaw = "englishEngineRaw"
        static let kokoroVoiceID = "kokoroVoiceID"
        static let supertonicEnglishVoiceID = "supertonicEnglishVoiceID"
        static let supertonicGermanVoiceID = "supertonicGermanVoiceID"
        static let systemEnglishVoiceID = "systemEnglishVoiceID"
        static let systemGermanVoiceID = "systemGermanVoiceID"
        static let playbackSpeed = "playbackSpeed"
        static let showProcessingHighlight = "showProcessingHighlight"
        static let hotkeyKeyCode = "hotkeyKeyCode"
        static let hotkeyModifiers = "hotkeyModifiers"
        static let pdfPaperToneRaw = "pdfPaperToneRaw"
        static let cleanTextFontSize = "cleanTextFontSize"
        static let cleanTextUseSerif = "cleanTextUseSerif"
        static let cleanTextLineSpacing = "cleanTextLineSpacing"
        static let readerPageThemeRaw = "readerPageThemeRaw"
    }

    /// Default Carbon virtual key code for `'S'` (`kVK_ANSI_S == 1`).
    static let defaultHotkeyKeyCode: Int = 1
    /// Default Carbon modifier mask: `controlKey | optionKey` (`0x1000 | 0x0800 = 6144`).
    static let defaultHotkeyModifiers: Int = 0x1000 | 0x0800

    private let defaults: UserDefaults

    var englishEngineRaw: String {
        didSet { defaults.set(englishEngineRaw, forKey: Keys.englishEngineRaw) }
    }

    var kokoroVoiceID: String {
        didSet { defaults.set(kokoroVoiceID, forKey: Keys.kokoroVoiceID) }
    }

    var supertonicEnglishVoiceID: String {
        didSet { defaults.set(supertonicEnglishVoiceID, forKey: Keys.supertonicEnglishVoiceID) }
    }

    var supertonicGermanVoiceID: String {
        didSet { defaults.set(supertonicGermanVoiceID, forKey: Keys.supertonicGermanVoiceID) }
    }

    var systemEnglishVoiceID: String {
        didSet { defaults.set(systemEnglishVoiceID, forKey: Keys.systemEnglishVoiceID) }
    }

    var systemGermanVoiceID: String {
        didSet { defaults.set(systemGermanVoiceID, forKey: Keys.systemGermanVoiceID) }
    }

    var playbackSpeed: Double {
        didSet {
            let clamped = max(AudioOutputEngine.minRate, min(AudioOutputEngine.maxRate, playbackSpeed))
            if clamped != playbackSpeed {
                playbackSpeed = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.playbackSpeed)
        }
    }

    var showProcessingHighlight: Bool {
        didSet { defaults.set(showProcessingHighlight, forKey: Keys.showProcessingHighlight) }
    }

    var hotkeyKeyCode: Int {
        didSet { defaults.set(hotkeyKeyCode, forKey: Keys.hotkeyKeyCode) }
    }

    var hotkeyModifiers: Int {
        didSet { defaults.set(hotkeyModifiers, forKey: Keys.hotkeyModifiers) }
    }

    var pdfPaperTone: PDFPaperTone {
        didSet { defaults.set(pdfPaperTone.rawValue, forKey: Keys.pdfPaperToneRaw) }
    }

    var cleanTextFontSize: Double {
        didSet {
            let clamped = max(14.0, min(28.0, cleanTextFontSize))
            if clamped != cleanTextFontSize {
                cleanTextFontSize = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.cleanTextFontSize)
        }
    }

    var cleanTextUseSerif: Bool {
        didSet { defaults.set(cleanTextUseSerif, forKey: Keys.cleanTextUseSerif) }
    }

    var cleanTextLineSpacing: Double {
        didSet {
            let clamped = max(6.0, min(18.0, cleanTextLineSpacing))
            if clamped != cleanTextLineSpacing {
                cleanTextLineSpacing = clamped
                return
            }
            defaults.set(clamped, forKey: Keys.cleanTextLineSpacing)
        }
    }

    var readerPageTheme: ReaderPageTheme {
        didSet { defaults.set(readerPageTheme.rawValue, forKey: Keys.readerPageThemeRaw) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults

        let storedEngine = defaults.string(forKey: Keys.englishEngineRaw) ?? TTSEngineKind.kokoro.rawValue
        self.englishEngineRaw = (storedEngine == TTSEngineKind.supertonic3.rawValue)
            ? TTSEngineKind.supertonic3.rawValue
            : TTSEngineKind.kokoro.rawValue

        self.kokoroVoiceID = defaults.string(forKey: Keys.kokoroVoiceID) ?? KokoroEngine.defaultVoiceID
        self.supertonicEnglishVoiceID = defaults.string(forKey: Keys.supertonicEnglishVoiceID)
            ?? SupertonicEngine.defaultEnglishVoiceID
        self.supertonicGermanVoiceID = defaults.string(forKey: Keys.supertonicGermanVoiceID)
            ?? SupertonicEngine.defaultGermanVoiceID
        self.systemEnglishVoiceID = defaults.string(forKey: Keys.systemEnglishVoiceID) ?? ""
        self.systemGermanVoiceID = defaults.string(forKey: Keys.systemGermanVoiceID) ?? ""

        if defaults.object(forKey: Keys.playbackSpeed) != nil {
            let stored = defaults.double(forKey: Keys.playbackSpeed)
            self.playbackSpeed = max(AudioOutputEngine.minRate, min(AudioOutputEngine.maxRate, stored))
        } else {
            self.playbackSpeed = 1.0
        }

        if defaults.object(forKey: Keys.showProcessingHighlight) != nil {
            self.showProcessingHighlight = defaults.bool(forKey: Keys.showProcessingHighlight)
        } else {
            self.showProcessingHighlight = true
        }

        if defaults.object(forKey: Keys.hotkeyKeyCode) != nil {
            self.hotkeyKeyCode = defaults.integer(forKey: Keys.hotkeyKeyCode)
        } else {
            self.hotkeyKeyCode = Self.defaultHotkeyKeyCode
        }

        if defaults.object(forKey: Keys.hotkeyModifiers) != nil {
            self.hotkeyModifiers = defaults.integer(forKey: Keys.hotkeyModifiers)
        } else {
            self.hotkeyModifiers = Self.defaultHotkeyModifiers
        }

        if let storedTone = defaults.string(forKey: Keys.pdfPaperToneRaw),
           let parsedTone = PDFPaperTone(rawValue: storedTone) {
            self.pdfPaperTone = parsedTone
        } else {
            self.pdfPaperTone = .original
        }

        if defaults.object(forKey: Keys.cleanTextFontSize) != nil {
            let stored = defaults.double(forKey: Keys.cleanTextFontSize)
            self.cleanTextFontSize = max(14.0, min(28.0, stored))
        } else {
            self.cleanTextFontSize = 19.0
        }

        if defaults.object(forKey: Keys.cleanTextUseSerif) != nil {
            self.cleanTextUseSerif = defaults.bool(forKey: Keys.cleanTextUseSerif)
        } else {
            self.cleanTextUseSerif = true
        }

        if defaults.object(forKey: Keys.cleanTextLineSpacing) != nil {
            let stored = defaults.double(forKey: Keys.cleanTextLineSpacing)
            self.cleanTextLineSpacing = max(6.0, min(18.0, stored))
        } else {
            self.cleanTextLineSpacing = 10.0
        }

        if let storedTheme = defaults.string(forKey: Keys.readerPageThemeRaw),
           let parsedTheme = ReaderPageTheme(rawValue: storedTheme) {
            self.readerPageTheme = parsedTheme
        } else {
            self.readerPageTheme = .light
        }
    }

    var preferredEnglishEngine: TTSEngineKind {
        get {
            englishEngineRaw == TTSEngineKind.supertonic3.rawValue ? .supertonic3 : .kokoro
        }
        set {
            englishEngineRaw = (newValue == .supertonic3) ? TTSEngineKind.supertonic3.rawValue : TTSEngineKind.kokoro.rawValue
        }
    }

    func makeVoiceConfig(for language: TextLanguage) -> PlaybackVoiceConfig {
        PlaybackVoiceConfig(
            language: language,
            preferredEnglishEngine: preferredEnglishEngine,
            kokoroVoiceID: kokoroVoiceID,
            supertonicEnglishVoiceID: supertonicEnglishVoiceID,
            supertonicGermanVoiceID: supertonicGermanVoiceID,
            systemEnglishVoiceID: systemEnglishVoiceID,
            systemGermanVoiceID: systemGermanVoiceID
        )
    }
}
