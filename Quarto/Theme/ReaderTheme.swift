import AppKit
import SwiftUI

/// Paper-tone tint options for comfortable PDF reading, especially in Dark Mode.
enum PDFPaperTone: String, CaseIterable, Identifiable, Sendable, Hashable {
    case original
    case warmSepia
    case dimmed

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .original: "Original"
        case .warmSepia: "Warm Sepia"
        case .dimmed: "Dimmed"
        }
    }

    var shortLabel: String {
        switch self {
        case .original: "Original"
        case .warmSepia: "Warm Sepia"
        case .dimmed: "Dimmed"
        }
    }

    var next: PDFPaperTone {
        switch self {
        case .original: .warmSepia
        case .warmSepia: .dimmed
        case .dimmed: .original
        }
    }

    /// Exact RGB target tint for rendered PDF pages (`nil` for `.original`).
    var overlayNSColor: NSColor? {
        switch self {
        case .original: nil
        case .warmSepia: ReaderTheme.nsColor(hex: 0xEFE5CF)
        case .dimmed: ReaderTheme.nsColor(hex: 0xD8D4CC)
        }
    }

    /// Standard source-over alpha tint matching `overlayNSColor` on white paper
    /// (`#EFE5CF` for Warm Sepia, `#D8D4CC` for Dimmed) with minimum opacity so dark ink
    /// stays high-contrast without requiring a Core Image `CALayer.compositingFilter`.
    var overlayTintNSColor: NSColor? {
        switch self {
        case .original:
            nil
        case .warmSepia:
            NSColor(srgbRed: 170.0 / 255.0, green: 117.0 / 255.0, blue: 0.0, alpha: 48.0 / 255.0)
        case .dimmed:
            NSColor(srgbRed: 60.0 / 255.0, green: 40.0 / 255.0, blue: 0.0, alpha: 51.0 / 255.0)
        }
    }
}

/// Page theme options for Clean Text, Markdown, and EPUB reading surfaces (persisted via `AppSettings`).
/// Preserves all 4 distinct reading highlight colors (slate sentence, apricot-amber word,
/// sage bookmark, butter-gold search) with tuned contrast on Light, Warm, and Dark paper.
enum ReaderPageTheme: String, CaseIterable, Identifiable, Sendable, Hashable {
    case light
    case warm
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .light: "Light"
        case .warm: "Warm"
        case .dark: "Dark"
        }
    }

    var paperBackground: Color {
        switch self {
        case .light: Color(nsColor: ReaderTheme.nsColor(hex: 0xFAF8F4))
        case .warm: Color(nsColor: ReaderTheme.nsColor(hex: 0xF1E7D2))
        case .dark: Color(nsColor: ReaderTheme.nsColor(hex: 0x1E1C18))
        }
    }

    var inkPrimary: Color {
        switch self {
        case .light: Color(nsColor: ReaderTheme.nsColor(hex: 0x24211D))
        case .warm: Color(nsColor: ReaderTheme.nsColor(hex: 0x2A231B))
        case .dark: Color(nsColor: ReaderTheme.nsColor(hex: 0xECE7DF))
        }
    }

    var inkSecondary: Color {
        switch self {
        case .light: Color(nsColor: ReaderTheme.nsColor(hex: 0x6B655D))
        case .warm: Color(nsColor: ReaderTheme.nsColor(hex: 0x6D6152))
        case .dark: Color(nsColor: ReaderTheme.nsColor(hex: 0xA8A095))
        }
    }

    var inkCalmed: Color {
        switch self {
        case .light: Color(nsColor: ReaderTheme.nsColor(hex: 0x575149))
        case .warm: Color(nsColor: ReaderTheme.nsColor(hex: 0x584E42))
        case .dark: Color(nsColor: ReaderTheme.nsColor(hex: 0xB8B0A4))
        }
    }

    var inkTertiary: Color {
        switch self {
        case .light: Color(nsColor: ReaderTheme.nsColor(hex: 0x968E83))
        case .warm: Color(nsColor: ReaderTheme.nsColor(hex: 0x8F8271))
        case .dark: Color(nsColor: ReaderTheme.nsColor(hex: 0x7A736A))
        }
    }

    var sentenceWash: Color {
        switch self {
        case .light: Color(nsColor: ReaderTheme.nsColor(hex: 0x3C5E8A, alpha: 0.11))
        case .warm: Color(nsColor: ReaderTheme.nsColor(hex: 0x3C5E8A, alpha: 0.13))
        case .dark: Color(nsColor: ReaderTheme.nsColor(hex: 0x3C5E8A, alpha: 0.26))
        }
    }

    var sentenceBar: Color {
        switch self {
        case .light, .warm: Color(nsColor: ReaderTheme.nsColor(hex: 0x3C5E8A))
        case .dark: Color(nsColor: ReaderTheme.nsColor(hex: 0x6E97CC))
        }
    }

    var wordPill: Color {
        switch self {
        case .light: Color(nsColor: ReaderTheme.nsColor(hex: 0xE8983E, alpha: 0.36))
        case .warm: Color(nsColor: ReaderTheme.nsColor(hex: 0xE8983E, alpha: 0.40))
        case .dark: Color(nsColor: ReaderTheme.nsColor(hex: 0xE8983E, alpha: 0.44))
        }
    }

    var bookmarkWash: Color {
        switch self {
        case .light: Color(nsColor: ReaderTheme.nsColor(hex: 0x4A7A5C, alpha: 0.14))
        case .warm: Color(nsColor: ReaderTheme.nsColor(hex: 0x4A7A5C, alpha: 0.16))
        case .dark: Color(nsColor: ReaderTheme.nsColor(hex: 0x4A7A5C, alpha: 0.28))
        }
    }

    var bookmarkAccent: Color {
        switch self {
        case .light, .warm: Color(nsColor: ReaderTheme.nsColor(hex: 0x366346))
        case .dark: Color(nsColor: ReaderTheme.nsColor(hex: 0x7DC795))
        }
    }

    var searchMatchWash: Color {
        switch self {
        case .light: Color(nsColor: ReaderTheme.nsColor(hex: 0xDAB34C, alpha: 0.28))
        case .warm: Color(nsColor: ReaderTheme.nsColor(hex: 0xDAB34C, alpha: 0.34))
        case .dark: Color(nsColor: ReaderTheme.nsColor(hex: 0xDAB34C, alpha: 0.32))
        }
    }

    var searchMatchActiveFill: Color {
        switch self {
        case .light: Color(nsColor: ReaderTheme.nsColor(hex: 0xDAB34C, alpha: 0.62))
        case .warm: Color(nsColor: ReaderTheme.nsColor(hex: 0xDAB34C, alpha: 0.66))
        case .dark: Color(nsColor: ReaderTheme.nsColor(hex: 0xDAB34C, alpha: 0.56))
        }
    }

    var selectionWash: Color {
        switch self {
        case .light: Color(nsColor: ReaderTheme.nsColor(hex: 0x3C5E8A, alpha: 0.18))
        case .warm: Color(nsColor: ReaderTheme.nsColor(hex: 0x3C5E8A, alpha: 0.20))
        case .dark: Color(nsColor: ReaderTheme.nsColor(hex: 0x6E97CC, alpha: 0.28))
        }
    }

    var bufferDot: Color {
        switch self {
        case .light, .warm: Color(nsColor: ReaderTheme.nsColor(hex: 0x3C5E8A, alpha: 0.44))
        case .dark: Color(nsColor: ReaderTheme.nsColor(hex: 0x6E97CC, alpha: 0.58))
        }
    }

    var codeBackground: Color {
        switch self {
        case .light: Color(nsColor: ReaderTheme.nsColor(hex: 0xEFECE4))
        case .warm: Color(nsColor: ReaderTheme.nsColor(hex: 0xE6DAC1))
        case .dark: Color(nsColor: ReaderTheme.nsColor(hex: 0x282520))
        }
    }

    var divider: Color {
        switch self {
        case .light: Color(nsColor: ReaderTheme.nsColor(hex: 0xE1DCD0))
        case .warm: Color(nsColor: ReaderTheme.nsColor(hex: 0xD9CCA8))
        case .dark: Color(nsColor: ReaderTheme.nsColor(hex: 0x35302A))
        }
    }

    var quoteBar: Color {
        switch self {
        case .light: Color(nsColor: ReaderTheme.nsColor(hex: 0xC6B8A3))
        case .warm: Color(nsColor: ReaderTheme.nsColor(hex: 0xB59F7E))
        case .dark: Color(nsColor: ReaderTheme.nsColor(hex: 0x5A5247))
        }
    }

    var swatchFill: Color { paperBackground }
    var swatchText: Color { inkPrimary }
}

/// "Quarto — Warm Apple Books Editorial" design tokens for native macOS 26/27 SwiftUI.
/// Pairs warm linen/paper surfaces with deep espresso-charcoal ink, slate-blue focus,
/// and apricot-amber active word highlights across Light and Dark appearances.
enum ReaderTheme {

    // MARK: - Brand & Accent Colors

    /// Restrained slate blue (`#3C5E8A`) for primary focus, progress fills, and interactive toggles.
    static let primary = Color(nsColor: nsColor(hex: 0x3C5E8A))
    /// Deeper slate blue (`#2E4B70`) for pressed/hover primary states.
    static let primaryDeep = Color(nsColor: nsColor(hex: 0x2E4B70))
    /// Adaptive slate-blue accent that lifts slightly in dark mode for crisp 3pt bars & text legibility.
    static let primaryHighlight = dynamicColor(light: 0x3C5E8A, dark: 0x6E97CC)
    static let onPrimary = Color.white

    /// Soft apricot-amber (`#E8983E`) for active spoken word pills.
    static let amberHighlight = Color(nsColor: nsColor(hex: 0xE8983E))
    /// Healthy on-device neural readiness dot (`#3E8E5A` light / `#4FB073` dark).
    static let readyDot = dynamicColor(light: 0x3E8E5A, dark: 0x4FB073)
    /// Subtle warm amber status dot when downloading or using System Fallback.
    static let fallbackDot = Color(nsColor: nsColor(hex: 0xE8983E))

    static let pdfSepia = Color(nsColor: nsColor(hex: 0xEFE5CF))
    static let pdfDimmed = Color(nsColor: nsColor(hex: 0xD8D4CC))

    // MARK: - Surfaces & Warm Tonal Stepping

    /// Warm linen desk (`#F4F1EA`) / warm espresso canvas (`#1C1A17`).
    static let background = dynamicColor(light: 0xF4F1EA, dark: 0x1C1A17)
    /// Clean Text warm paper (`#FAF8F4`) / dark reading paper (`#201E1A`).
    static let surface = dynamicColor(light: 0xFAF8F4, dark: 0x201E1A)
    /// Elevated cards, inputs, popovers (`#FDFBF7` / `#171512`).
    static let surfaceContainerLowest = dynamicColor(light: 0xFDFBF7, dark: 0x171512)
    /// Toolbar pill and icon button surface (`#FDFBF7` light / `#23201C` dark) for lifted contrast on the toolbar.
    static let toolbarControlBackground = dynamicColor(light: 0xFDFBF7, dark: 0x23201C)
    /// Unified toolbar and subtle card hovers (`#F8F5EF` / `#1E1C18`).
    static let surfaceContainerLow = dynamicColor(light: 0xF8F5EF, dark: 0x1E1C18)
    /// Sidebar & segmented control tracks (`#EFECE4` / `#23201C`).
    static let surfaceContainer = dynamicColor(light: 0xEFECE4, dark: 0x23201C)
    /// Active filter chips & button hovers (`#E7E2D6` / `#2A2722`).
    static let surfaceContainerHigh = dynamicColor(light: 0xE7E2D6, dark: 0x2A2722)
    /// Floating Quick Read utility panel shell (`#FCF9F3` / `#201E1A`).
    static let quickReadPanelBackground = dynamicColor(light: 0xFCF9F3, dark: 0x201E1A)

    // MARK: - Ink Hierarchy

    /// Primary espresso ink (`#24211D` / `#ECE7DF`).
    static let inkPrimary = dynamicColor(light: 0x24211D, dark: 0xECE7DF)
    /// Secondary muted ink (`#6B655D` / `#A8A095`).
    static let inkSecondary = dynamicColor(light: 0x6B655D, dark: 0xA8A095)
    /// Tertiary quiet ink (`#968E83` / `#7A736A`).
    static let inkTertiary = dynamicColor(light: 0x968E83, dark: 0x7A736A)
    /// Calmed reading ink for non-active paragraphs (`#575149` / `#B8B0A4`).
    static let inkCalmed = dynamicColor(light: 0x575149, dark: 0xB8B0A4)
    /// High-legibility ink inside floating Liquid Glass capsules (`#24211D` / `#F2EDE4`).
    static let glassInk = dynamicColor(light: 0x24211D, dark: 0xF2EDE4)
    /// Inverse ink for primary play/pause circle (`#FFFFFF` / `#1C1A17`).
    static let glassPlayIcon = dynamicColor(light: 0xFFFFFF, dark: 0x1C1A17)

    // MARK: - Borders & Tracks

    /// Stronger warm hairline (`#CEC6B8` / `#4A443C`).
    static let outline = dynamicColor(light: 0xCEC6B8, dark: 0x4A443C)
    /// Subtle divider & card border (`#E1DCD0` / `#35302A`).
    static let outlineVariant = dynamicColor(light: 0xE1DCD0, dark: 0x35302A)
    /// Progress bar track (`#DED8CC` / `#3A352F`).
    static let track = dynamicColor(light: 0xDED8CC, dark: 0x3A352F)

    // MARK: - Semantic Badges

    static let badgePDFText = dynamicColor(light: 0x9C3F31, dark: 0xE5988B)
    static let badgePDFBackground = dynamicColor(light: 0xEFE0DC, dark: 0x3A2724)

    static let badgeTextText = dynamicColor(light: 0x305078, dark: 0x8FB7E8)
    static let badgeTextBackground = dynamicColor(light: 0xE0E6EC, dark: 0x243040)

    static let badgeQuickText = dynamicColor(light: 0x366346, dark: 0x7DC795)
    static let badgeQuickBackground = dynamicColor(light: 0xDFE7E0, dark: 0x233328)

    static let badgeLangText = dynamicColor(light: 0x4E4942, dark: 0xB8B0A4)
    static let badgeLangBackground = dynamicColor(light: 0xE6E2DA, dark: 0x2A2722)

    /// Muted plum EPUB source badge (`#5E4266` / `#ECE4EE` light).
    static let badgeEPUBText = dynamicColor(light: 0x5E4266, dark: 0xC9A6D4)
    static let badgeEPUBBackground = dynamicColor(light: 0xECE4EE, dark: 0x312636)

    /// Muted slate-teal Markdown source badge (`#2E5E63` / `#DFEAEC` light).
    static let badgeMDText = dynamicColor(light: 0x2E5E63, dark: 0x86C5CC)
    static let badgeMDBackground = dynamicColor(light: 0xDFEAEC, dark: 0x203336)

    /// Warm bronze Apple Vision OCR micro-badge (`#855A18` / `#F2EAD9` light).
    static let badgeOCRText = dynamicColor(light: 0x855A18, dark: 0xE2B566)
    static let badgeOCRBackground = dynamicColor(light: 0xF2EAD9, dark: 0x382D1C)

    // MARK: - Highlights & Selection Washes

    static let sidebarActiveFill = dynamicColor(
        light: 0x3C5E8A, lightAlpha: 0.13,
        dark: 0x3C5E8A, darkAlpha: 0.24
    )
    static let cleanTextSentenceWash = dynamicColor(
        light: 0x3C5E8A, lightAlpha: 0.11,
        dark: 0x3C5E8A, darkAlpha: 0.22
    )
    static let cleanTextWordPill = dynamicColor(
        light: 0xE8983E, lightAlpha: 0.36,
        dark: 0xE8983E, darkAlpha: 0.42
    )
    static let bufferDot = dynamicColor(
        light: 0x3C5E8A, lightAlpha: 0.42,
        dark: 0x6E97CC, darkAlpha: 0.55
    )

    /// Saved bookmark sage wash (`rgba(74, 122, 92, 0.14)`) and `#366346` ribbon accent.
    static let bookmarkAccent = dynamicColor(light: 0x366346, dark: 0x7DC795)
    static let bookmarkWash = dynamicColor(
        light: 0x4A7A5C, lightAlpha: 0.14,
        dark: 0x4A7A5C, darkAlpha: 0.26
    )
    static let bookmarkCardFill = dynamicColor(
        light: 0x4A7A5C, lightAlpha: 0.09,
        dark: 0x4A7A5C, darkAlpha: 0.16
    )
    static let bookmarkCardBorder = dynamicColor(
        light: 0x4A7A5C, lightAlpha: 0.24,
        dark: 0x7DC795, darkAlpha: 0.30
    )

    /// In-document search butter-gold highlights (`0.28` all matches, `0.62` active + `#8A6518` border).
    static let searchMatchWash = dynamicColor(
        light: 0xDAB34C, lightAlpha: 0.28,
        dark: 0xDAB34C, darkAlpha: 0.32
    )
    static let searchMatchActiveFill = dynamicColor(
        light: 0xDAB34C, lightAlpha: 0.62,
        dark: 0xDAB34C, darkAlpha: 0.56
    )
    static let searchMatchBorder = dynamicColor(light: 0x8A6518, dark: 0xE2B95A)

    /// Subtle slate selection wash when inspecting a sentence via the selection pill.
    static let textSelectionWash = dynamicColor(
        light: 0x3C5E8A, lightAlpha: 0.18,
        dark: 0x6E97CC, darkAlpha: 0.28
    )

    // MARK: - AppKit Dynamic NSColors (for PDFView & Overlay Drawing)

    enum AppKitColors {
        static var deskBackground: NSColor {
            dynamicNSColor(light: 0xF4F1EA, dark: 0x1C1A17)
        }

        /// Slate-blue sentence wash over bright white or warm sepia PDF pages.
        static var pdfSentenceWash: NSColor {
            nsColor(hex: 0x3C5E8A, alpha: 0.14)
        }

        /// Soft apricot-amber active word pill over PDF pages.
        static var pdfWordPillFill: NSColor {
            nsColor(hex: 0xE8983E, alpha: 0.38)
        }

        static var pdfWordPillBorder: NSColor {
            nsColor(hex: 0xE8983E, alpha: 0.55)
        }

        /// Subtle lookahead / buffering cue on upcoming PDF sentence.
        static var pdfLookaheadFill: NSColor {
            nsColor(hex: 0x3C5E8A, alpha: 0.05)
        }

        static var pdfLookaheadDash: NSColor {
            nsColor(hex: 0x3C5E8A, alpha: 0.36)
        }

        /// Soft sage saved-bookmark wash over White, Warm Sepia, and Dimmed PDF pages.
        static var pdfBookmarkWash: NSColor {
            nsColor(hex: 0x4A7A5C, alpha: 0.14)
        }

        /// Sage ribbon indicator drawn in the left margin next to bookmarked PDF lines.
        static var pdfBookmarkRibbon: NSColor {
            nsColor(hex: 0x366346, alpha: 0.94)
        }

        /// Butter-gold fill for all search matches on PDF pages.
        static var pdfSearchMatchFill: NSColor {
            nsColor(hex: 0xDAB34C, alpha: 0.28)
        }

        /// Stronger butter-gold fill + warm bronze border for the currently focused search match.
        static var pdfSearchMatchActiveFill: NSColor {
            nsColor(hex: 0xDAB34C, alpha: 0.62)
        }

        static var pdfSearchMatchActiveBorder: NSColor {
            nsColor(hex: 0x8A6518, alpha: 0.95)
        }
    }

    // MARK: - Typography Scale

    enum Typography {
        static let displayLarge = Font.system(size: 34, weight: .semibold, design: .serif)
        static let displayMedium = Font.system(size: 28, weight: .semibold, design: .serif)
        static let headlineLarge = Font.system(size: 22, weight: .semibold, design: .default)
        static let headlineMedium = Font.system(size: 16, weight: .semibold, design: .default)
        static let titleSmall = Font.system(size: 14, weight: .semibold, design: .default)

        static func readingBody(size: CGFloat = 19, useSerif: Bool = true) -> Font {
            .system(size: size, weight: .regular, design: useSerif ? .serif : .default)
        }

        static let readingSerifSmall = Font.system(size: 15, weight: .regular, design: .serif)
        static let bodyMedium = Font.system(size: 13, weight: .regular, design: .default)
        static let labelLarge = Font.system(size: 13, weight: .medium, design: .default)
        static let labelMedium = Font.system(size: 12, weight: .medium, design: .default)
        static let labelSmall = Font.system(size: 11, weight: .semibold, design: .default)
        static let badgeXS = Font.system(size: 10.5, weight: .semibold, design: .default)
        static let monoSmall = Font.system(size: 12, weight: .regular, design: .monospaced)
    }

    // MARK: - Spacing & Radii

    enum Spacing {
        static let gutterXS: CGFloat = 4
        static let gutterSM: CGFloat = 8
        static let gutterMD: CGFloat = 12
        static let gutterLG: CGFloat = 16
        static let gutterXL: CGFloat = 24
        static let pageV: CGFloat = 28
        static let pageH: CGFloat = 40
        static let sidebarWidth: CGFloat = 276
        static let toolbarHeight: CGFloat = 52
    }

    enum Radius {
        static let xs: CGFloat = 4
        static let sm: CGFloat = 6
        static let standard: CGFloat = 8
        static let md: CGFloat = 10
        static let lg: CGFloat = 12
        static let xl: CGFloat = 14
        static let xxl: CGFloat = 16
    }

    // MARK: - Badge Style Lookup

    static func sourceBadgeColors(for sourceType: DocumentSourceType) -> (foreground: Color, background: Color) {
        switch sourceType {
        case .pdf:
            return (badgePDFText, badgePDFBackground)
        case .epub:
            return (badgeEPUBText, badgeEPUBBackground)
        case .markdown:
            return (badgeMDText, badgeMDBackground)
        case .paste, .txt:
            return (badgeTextText, badgeTextBackground)
        case .hotkey:
            return (badgeQuickText, badgeQuickBackground)
        }
    }

    // MARK: - Hex Color Helpers

    static func nsColor(hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    static func dynamicNSColor(
        light: UInt32,
        lightAlpha: CGFloat = 1.0,
        dark: UInt32,
        darkAlpha: CGFloat = 1.0
    ) -> NSColor {
        NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.darkAqua, .aqua])
            if match == .darkAqua {
                return nsColor(hex: dark, alpha: darkAlpha)
            }
            return nsColor(hex: light, alpha: lightAlpha)
        }
    }

    static func dynamicColor(
        light: UInt32,
        lightAlpha: CGFloat = 1.0,
        dark: UInt32,
        darkAlpha: CGFloat = 1.0
    ) -> Color {
        Color(nsColor: dynamicNSColor(light: light, lightAlpha: lightAlpha, dark: dark, darkAlpha: darkAlpha))
    }
}

/// Reusable semantic capsule badge matching the Stitch Warm Apple Books Editorial spec.
struct EditorialBadge: View {
    let text: String
    let foreground: Color
    let background: Color
    var uppercase: Bool = true

    var body: some View {
        Text(uppercase ? text.uppercased() : text)
            .font(ReaderTheme.Typography.badgeXS)
            .tracking(uppercase ? 0.4 : 0.1)
            .foregroundStyle(foreground)
            .padding(.horizontal, 7)
            .padding(.vertical, 2.5)
            .background(Capsule().fill(background))
            .fixedSize()
    }
}

/// Reusable warm progress bar (`4pt` or `6pt` rounded track + slate-blue fill).
struct EditorialProgressBar: View {
    let fraction: Double
    var height: CGFloat = 4
    var cornerRadius: CGFloat = 999

    private var clamped: Double {
        max(0, min(1, fraction))
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(ReaderTheme.track)
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .fill(ReaderTheme.primary)
                    .frame(width: max(0, proxy.size.width * clamped))
            }
        }
        .frame(height: height)
    }
}
