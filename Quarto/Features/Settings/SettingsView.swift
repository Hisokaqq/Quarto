import AppKit
import ApplicationServices
import SwiftUI

/// Native macOS Settings window styled in the Warm Apple Books Editorial system with
/// inset-grouped cards across three tabs: Models, Voices (+ Reading Comfort), and
/// Shortcuts & Permissions.
struct SettingsView: View {
    @Bindable var viewModel: ReaderViewModel

    @State private var isAccessibilityTrusted: Bool = AXIsProcessTrusted()

    var body: some View {
        TabView {
            Tab("Models", systemImage: "cpu") {
                modelsTab
            }

            Tab("Voices", systemImage: "waveform") {
                voicesTab
            }

            Tab("Shortcuts & Permissions", systemImage: "keyboard") {
                shortcutsAndPermissionsTab
            }

            Tab("About", systemImage: "info.circle") {
                aboutTab
            }
        }
        .frame(width: 680, height: 540)
        .background(ReaderTheme.surfaceContainerLow)
        .tint(ReaderTheme.primary)
        .onAppear {
            isAccessibilityTrusted = AXIsProcessTrusted()
            Task {
                await viewModel.modelManager.refreshDiskStates()
            }
        }
    }

    // MARK: - Models Tab

    private var modelsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Local Neural TTS Models")
                            .font(ReaderTheme.Typography.headlineMedium)
                            .foregroundStyle(ReaderTheme.inkPrimary)
                        Spacer()
                        Text("Offline Neural Engines")
                            .font(ReaderTheme.Typography.labelMedium)
                            .foregroundStyle(ReaderTheme.inkSecondary)
                    }

                    Text("Models run 100% locally on Apple Neural Engine & CPU via Core ML. Weights download on demand into Application Support and are never bundled in the app.")
                        .font(ReaderTheme.Typography.bodyMedium)
                        .foregroundStyle(ReaderTheme.inkSecondary)
                }

                VStack(spacing: 12) {
                    ForEach(LocalTTSModelID.allCases) { model in
                        modelCard(for: model)
                    }
                }
            }
            .padding(24)
        }
        .background(ReaderTheme.surfaceContainerLow)
    }

    private func modelCard(for model: LocalTTSModelID) -> some View {
        let state = viewModel.modelStates[model] ?? .notDownloaded

        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(model.displayName)
                            .font(ReaderTheme.Typography.titleSmall)
                            .foregroundStyle(ReaderTheme.inkPrimary)

                        if case .downloaded = state {
                            EditorialBadge(
                                text: "Ready",
                                foreground: ReaderTheme.badgeQuickText,
                                background: ReaderTheme.badgeQuickBackground,
                                uppercase: false
                            )
                        }
                    }

                    Text(modelSubtitle(for: model, state: state))
                        .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                        .foregroundStyle(ReaderTheme.inkSecondary)
                }

                Spacer(minLength: 8)

                modelActionControls(for: model, state: state)
            }

            switch state {
            case .notDownloaded:
                HStack(spacing: 6) {
                    Image(systemName: "icloud.and.arrow.down")
                        .font(.system(size: 11))
                        .foregroundStyle(ReaderTheme.inkTertiary)
                    Text("Not downloaded — macOS System Fallback will speak automatically until installed.")
                        .font(ReaderTheme.Typography.labelMedium)
                        .foregroundStyle(ReaderTheme.inkSecondary)
                }

            case .downloading(let progress, let statusText):
                VStack(alignment: .leading, spacing: 6) {
                    EditorialProgressBar(fraction: progress, height: 6)
                    HStack {
                        Text(statusText)
                            .font(ReaderTheme.Typography.labelMedium)
                            .foregroundStyle(ReaderTheme.inkSecondary)
                        Spacer()
                        Text("\(Int((progress * 100).rounded()))%")
                            .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                            .foregroundStyle(ReaderTheme.primaryHighlight)
                    }
                }

            case .downloaded:
                EmptyView()

            case .failed(let message):
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(ReaderTheme.badgePDFText)
                    Text("Download failed: \(message)")
                        .font(ReaderTheme.Typography.labelMedium)
                        .foregroundStyle(ReaderTheme.badgePDFText)
                }
            }
        }
        .padding(16)
        .background(
            RoundedRectangle(cornerRadius: ReaderTheme.Radius.lg, style: .continuous)
                .fill(ReaderTheme.surfaceContainerLowest)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ReaderTheme.Radius.lg, style: .continuous)
                .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
        )
    }

    private func modelSubtitle(for model: LocalTTSModelID, state: ModelDownloadState) -> String {
        switch state {
        case .notDownloaded, .failed:
            return model.languageSummary
        case .downloading(let progress, _):
            let pct = Int((progress * 100).rounded())
            return "\(model.languageSummary) · Downloading \(pct)%"
        case .downloaded(let sizeBytes):
            let formattedSize = ByteCountFormatter.string(fromByteCount: sizeBytes, countStyle: .file)
            return "\(model.languageSummary) · \(formattedSize) on disk"
        }
    }

    @ViewBuilder
    private func modelActionControls(for model: LocalTTSModelID, state: ModelDownloadState) -> some View {
        switch state {
        case .notDownloaded, .failed:
            Button {
                viewModel.downloadModel(model)
            } label: {
                Text("Download")
                    .font(ReaderTheme.Typography.labelMedium)
                    .foregroundStyle(ReaderTheme.onPrimary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(ReaderTheme.primary))
            }
            .buttonStyle(.plain)

        case .downloading:
            Button {
                viewModel.cancelModelDownload(model)
            } label: {
                Text("Cancel")
                    .font(ReaderTheme.Typography.labelMedium)
                    .foregroundStyle(ReaderTheme.inkSecondary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(ReaderTheme.surfaceContainerLowest))
                    .overlay(Capsule().strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1))
            }
            .buttonStyle(.plain)

        case .downloaded:
            Button(role: .destructive) {
                viewModel.deleteModel(model)
            } label: {
                Text("Delete")
                    .font(ReaderTheme.Typography.labelMedium)
                    .foregroundStyle(ReaderTheme.badgePDFText)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(Capsule().fill(ReaderTheme.surfaceContainerLowest))
                    .overlay(Capsule().strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - Voices Tab

    private var voicesTab: some View {
        ScrollView {
            VoicePickerView(viewModel: viewModel)
                .padding(24)
        }
        .background(ReaderTheme.surfaceContainerLow)
    }

    // MARK: - Shortcuts & Permissions Tab

    private var shortcutsAndPermissionsTab: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                insetSection(title: "System Integration") {
                    VStack(spacing: 0) {
                        GlobalHotkeyRecorderRow(viewModel: viewModel)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)

                        Rectangle()
                            .fill(ReaderTheme.outlineVariant)
                            .frame(height: 1)

                        accessibilityPermissionRow
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                    }
                }

                insetSection(title: "In-App Keyboard Shortcuts") {
                    VStack(spacing: 0) {
                        shortcutRow("Space", "Play / Pause")
                        rowDivider
                        shortcutRow("← / →", "Previous / Next sentence")
                        rowDivider
                        shortcutRow("⌥ ← / ⌥ →", "Previous / Next word")
                        rowDivider
                        shortcutRow("⌘ + / ⌘ −", "Adjust speed by 0.25×")
                        rowDivider
                        shortcutRow("⌘ ⌥ + / ⌘ ⌥ −", "PDF Zoom In / Out")
                    }
                }
            }
            .padding(24)
        }
        .background(ReaderTheme.surfaceContainerLow)
    }

    private var accessibilityPermissionRow: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Accessibility Permission")
                        .font(ReaderTheme.Typography.bodyMedium)
                        .foregroundStyle(ReaderTheme.inkPrimary)
                    Text("Required for Quarto to capture selected text from other apps")
                        .font(ReaderTheme.Typography.labelMedium)
                        .foregroundStyle(ReaderTheme.inkSecondary)
                }

                Spacer(minLength: 8)

                if isAccessibilityTrusted {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(ReaderTheme.readyDot)
                            .frame(width: 7, height: 7)
                        Text("Granted")
                            .font(ReaderTheme.Typography.labelMedium)
                            .foregroundStyle(ReaderTheme.badgeQuickText)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(ReaderTheme.badgeQuickBackground))

                    Button {
                        isAccessibilityTrusted = AXIsProcessTrusted()
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(ReaderTheme.inkSecondary)
                            .frame(width: 26, height: 26)
                            .background(Circle().fill(ReaderTheme.surfaceContainer))
                    }
                    .buttonStyle(.plain)
                    .help("Refresh Accessibility status")
                } else {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(ReaderTheme.amberHighlight)
                            .frame(width: 7, height: 7)
                        Text("Required")
                            .font(ReaderTheme.Typography.labelMedium)
                            .foregroundStyle(ReaderTheme.badgePDFText)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(ReaderTheme.badgePDFBackground))
                }
            }

            if !isAccessibilityTrusted {
                HStack(spacing: 10) {
                    Button {
                        openAccessibilitySettings()
                    } label: {
                        Text("Open System Settings")
                            .font(ReaderTheme.Typography.labelMedium)
                            .foregroundStyle(ReaderTheme.onPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(ReaderTheme.primary))
                    }
                    .buttonStyle(.plain)

                    Button {
                        isAccessibilityTrusted = AXIsProcessTrusted()
                    } label: {
                        Text("Refresh Status")
                            .font(ReaderTheme.Typography.labelMedium)
                            .foregroundStyle(ReaderTheme.inkPrimary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(ReaderTheme.surfaceContainerLow))
                            .overlay(Capsule().strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func shortcutRow(_ keys: String, _ description: String) -> some View {
        HStack {
            Text(description)
                .font(ReaderTheme.Typography.bodyMedium)
                .foregroundStyle(ReaderTheme.inkPrimary)

            Spacer()

            Text(keys)
                .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                .foregroundStyle(ReaderTheme.inkPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.sm, style: .continuous)
                        .fill(ReaderTheme.surfaceContainer)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.sm, style: .continuous)
                        .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
                )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
    }

    private func insetSection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(ReaderTheme.Typography.titleSmall)
                .foregroundStyle(ReaderTheme.inkPrimary)
                .padding(.leading, 4)

            content()
                .background(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.lg, style: .continuous)
                        .fill(ReaderTheme.surfaceContainerLowest)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.lg, style: .continuous)
                        .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: ReaderTheme.Radius.lg, style: .continuous))
        }
    }

    private var rowDivider: some View {
        Rectangle()
            .fill(ReaderTheme.outlineVariant)
            .frame(height: 1)
    }

    // MARK: - About Tab

    private var aboutTab: some View {
        ScrollView {
            AboutQuartoContent()
                .padding(24)
        }
        .background(ReaderTheme.surfaceContainerLow)
    }

    private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }
}

/// Interactive global shortcut recorder allowing the user to customize the Carbon
/// `RegisterEventHotKey` combination directly in Settings.
private struct GlobalHotkeyRecorderRow: View {
    @Bindable var viewModel: ReaderViewModel

    @State private var isRecording: Bool = false
    @State private var recorderHint: String?
    @State private var keyMonitor: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Quick Read Selection")
                        .font(ReaderTheme.Typography.bodyMedium)
                        .foregroundStyle(ReaderTheme.inkPrimary)
                    Text("Capture selected text from any app into Quarto")
                        .font(ReaderTheme.Typography.labelMedium)
                        .foregroundStyle(ReaderTheme.inkSecondary)
                }

                Spacer(minLength: 8)

                Button {
                    if isRecording {
                        stopRecording(resumeRegistration: true)
                    } else {
                        startRecording()
                    }
                } label: {
                    Text(
                        isRecording
                            ? "Press shortcut… (Esc)"
                            : spacedSymbols(viewModel.currentHotkeyShortcut.symbolDisplayString)
                    )
                    .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                    .foregroundStyle(isRecording ? ReaderTheme.primaryHighlight : ReaderTheme.inkPrimary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(
                        RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                            .fill(isRecording ? ReaderTheme.badgeTextBackground : ReaderTheme.surfaceContainer)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                            .strokeBorder(
                                isRecording ? ReaderTheme.primary : ReaderTheme.outlineVariant,
                                lineWidth: isRecording ? 1.5 : 1
                            )
                    )
                }
                .buttonStyle(.plain)
                .help("Click to record a new global shortcut (\(viewModel.currentHotkeyShortcut.readableDisplayString))")

                if viewModel.currentHotkeyShortcut != .default {
                    Button("Reset") {
                        stopRecording(resumeRegistration: false)
                        viewModel.resetGlobalHotkeyToDefault()
                    }
                    .buttonStyle(.plain)
                    .font(ReaderTheme.Typography.labelMedium)
                    .foregroundStyle(ReaderTheme.primaryHighlight)
                }
            }

            if let hint = recorderHint {
                Text(hint)
                    .font(ReaderTheme.Typography.labelMedium)
                    .foregroundStyle(ReaderTheme.amberHighlight)
            } else if let regError = viewModel.hotkeyRegistrationError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 11))
                    Text(regError)
                }
                .font(ReaderTheme.Typography.labelMedium)
                .foregroundStyle(ReaderTheme.badgePDFText)
            }
        }
        .onDisappear {
            if isRecording {
                stopRecording(resumeRegistration: true)
            }
        }
    }

    private func spacedSymbols(_ raw: String) -> String {
        raw.map(String.init).joined(separator: " ")
    }

    private func startRecording() {
        recorderHint = nil
        isRecording = true
        viewModel.pauseGlobalHotkeyForRecording()

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Escape cancels recording without changing the current shortcut.
            if event.keyCode == 53 {
                stopRecording(resumeRegistration: true)
                return nil
            }

            let relevantModifiers = event.modifierFlags.intersection([.control, .option, .shift, .command])
            let primaryModifiers = event.modifierFlags.intersection([.control, .option, .command])
            guard !primaryModifiers.isEmpty else {
                recorderHint = "Include at least one modifier key (Control, Option, or Command)."
                return nil
            }

            let carbonMask = GlobalHotkeyShortcut.carbonModifiers(from: relevantModifiers)
            let newShortcut = GlobalHotkeyShortcut(
                keyCode: UInt32(event.keyCode),
                carbonModifiers: carbonMask
            )

            stopRecording(resumeRegistration: false)
            viewModel.updateGlobalHotkey(newShortcut)
            return nil
        }
    }

    private func stopRecording(resumeRegistration: Bool) {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        isRecording = false
        recorderHint = nil
        if resumeRegistration {
            viewModel.resumeGlobalHotkeyAfterRecording()
        }
    }
}

/// Shared scene identifier for the standalone About Quarto window.
enum AboutWindowID {
    static let value = "about-quarto-window"
}

/// Standalone warm editorial About Quarto window opened from `Quarto > About Quarto`.
struct AboutQuartoView: View {
    var body: some View {
        AboutQuartoContent()
            .padding(28)
            .frame(width: 420)
            .background(ReaderTheme.surfaceContainerLow)
            .toolbarVisibility(.hidden, for: .windowToolbar)
    }
}

/// Reusable Quarto branding and version summary shared between the About window and Settings.
struct AboutQuartoContent: View {
    private var versionSummary: String {
        let info = Bundle.main.infoDictionary
        let shortVersion = info?["CFBundleShortVersionString"] as? String ?? "1.0"
        let build = info?["CFBundleVersion"] as? String ?? "1"
        return "Version \(shortVersion) (\(build))"
    }

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 10) {
                Image("QuartoLogo")
                    .resizable()
                    .scaledToFit()
                    .frame(height: 40)
                    .accessibilityLabel("Quarto")

                Text(versionSummary)
                    .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                    .foregroundStyle(ReaderTheme.inkSecondary)

                Text("Private, 100% on-device neural reading for PDF, EPUB, Markdown, and text on macOS.")
                    .font(ReaderTheme.Typography.bodyMedium)
                    .foregroundStyle(ReaderTheme.inkSecondary)
                    .multilineTextAlignment(.center)
                    .lineSpacing(3)
                    .frame(maxWidth: 340)
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 8)

            VStack(spacing: 0) {
                aboutInfoRow("Neural Speech", "Core ML & Apple Neural Engine")
                Rectangle()
                    .fill(ReaderTheme.outlineVariant)
                    .frame(height: 1)
                aboutInfoRow("Scanned PDFs", "Apple Vision OCR, offline")
                Rectangle()
                    .fill(ReaderTheme.outlineVariant)
                    .frame(height: 1)
                aboutInfoRow("Privacy", "Documents and audio stay on this Mac")
            }
            .background(
                RoundedRectangle(cornerRadius: ReaderTheme.Radius.lg, style: .continuous)
                    .fill(ReaderTheme.surfaceContainerLowest)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ReaderTheme.Radius.lg, style: .continuous)
                    .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: ReaderTheme.Radius.lg, style: .continuous))
        }
    }

    private func aboutInfoRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(ReaderTheme.Typography.bodyMedium)
                .foregroundStyle(ReaderTheme.inkPrimary)
            Spacer(minLength: 12)
            Text(value)
                .font(ReaderTheme.Typography.labelMedium)
                .foregroundStyle(ReaderTheme.inkSecondary)
                .multilineTextAlignment(.trailing)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}
