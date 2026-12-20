import SwiftUI

/// Floating bottom Liquid Glass player capsule (`56pt` height) with optional
/// "Return to playback" secondary chip, transport controls, single-line Speed popover (`0.5×`–`3.0×`),
/// Voice & Language quick-switch popover (`EN` / `DE` + live preview), and compact progress readout.
struct PlayerCapsuleView: View {
    let viewModel: ReaderViewModel
    let onOpenSettings: () -> Void

    @State private var showingSpeedPopover: Bool = false
    @State private var showingVoicePopover: Bool = false
    @Namespace private var glassNamespace

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            VStack(alignment: .trailing, spacing: ReaderTheme.Spacing.gutterSM) {
                if viewModel.autoScrollPaused {
                    returnToPlaybackChip
                        .glassEffectID("return-chip", in: glassNamespace)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                mainCapsule
                    .glassEffectID("player-capsule", in: glassNamespace)
            }
        }
        .animation(.snappy(duration: 0.22), value: viewModel.autoScrollPaused)
    }

    private var returnToPlaybackChip: some View {
        Button {
            viewModel.returnToPlayback()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.counterclockwise")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ReaderTheme.primaryHighlight)
                Text("Return to playback")
                    .font(ReaderTheme.Typography.labelMedium)
                    .foregroundStyle(ReaderTheme.glassInk)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
        }
        .buttonStyle(.plain)
        .glassEffect(.regular.interactive(), in: .capsule)
        .overlay(
            Capsule()
                .strokeBorder(ReaderTheme.outlineVariant.opacity(0.6), lineWidth: 0.75)
        )
        .shadow(color: ReaderTheme.inkPrimary.opacity(0.10), radius: 10, y: 4)
        .padding(.trailing, 20)
    }

    private var mainCapsule: some View {
        HStack(spacing: 12) {
            // Transport Controls
            HStack(spacing: 6) {
                Button {
                    viewModel.previousSentence()
                } label: {
                    Image(systemName: "backward.end.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(ReaderTheme.glassInk)
                        .frame(width: 32, height: 32)
                        .contentShape(Circle())
                }
                .buttonStyle(CapsuleIconButtonStyle())
                .disabled(viewModel.chunks.isEmpty)
                .help("Previous Sentence (←)")

                Button {
                    viewModel.togglePlayPause()
                } label: {
                    Image(systemName: viewModel.snapshot.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(ReaderTheme.glassPlayIcon)
                        .offset(x: viewModel.snapshot.isPlaying ? 0 : 1)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(ReaderTheme.glassInk))
                }
                .buttonStyle(.plain)
                .disabled(viewModel.chunks.isEmpty)
                .help(viewModel.snapshot.isPlaying ? "Pause (Space)" : "Play (Space)")

                Button {
                    viewModel.nextSentence()
                } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(ReaderTheme.glassInk)
                        .frame(width: 32, height: 32)
                        .contentShape(Circle())
                }
                .buttonStyle(CapsuleIconButtonStyle())
                .disabled(viewModel.chunks.isEmpty)
                .help("Next Sentence (→)")
            }

            capsuleDivider

            // Speed Trigger Button (Popover 4A) — fixed width prevents capsule resizing across 0.5×–3.0×
            Button {
                showingVoicePopover = false
                showingSpeedPopover.toggle()
            } label: {
                Text(Self.formattedSpeed(viewModel.settings.playbackSpeed))
                    .font(ReaderTheme.Typography.labelLarge.monospacedDigit())
                    .foregroundStyle(showingSpeedPopover ? ReaderTheme.primaryHighlight : ReaderTheme.glassInk)
                    .lineLimit(1)
                    .frame(width: 58, height: 28)
                    .background(
                        Capsule()
                            .fill(showingSpeedPopover ? ReaderTheme.badgeTextBackground : Color.clear)
                    )
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Playback Speed (⌘+ / ⌘−)")
            .popover(isPresented: $showingSpeedPopover, arrowEdge: .top) {
                PlaybackSpeedPopoverContent(viewModel: viewModel)
                    .presentationBackground(ReaderTheme.surfaceContainerLowest)
            }

            // Voice & Language Trigger Button (Popover 4B)
            Button {
                showingSpeedPopover = false
                showingVoicePopover.toggle()
            } label: {
                HStack(spacing: 6) {
                    ZStack {
                        if viewModel.targetModelState.isDownloading {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Circle()
                                .fill(backendStatusColor)
                                .frame(width: 7.5, height: 7.5)
                        }
                    }
                    .frame(width: 12, height: 12)

                    Text(viewModel.activeBackendBadgeText)
                        .font(ReaderTheme.Typography.labelLarge)
                        .foregroundStyle(showingVoicePopover ? ReaderTheme.primaryHighlight : ReaderTheme.glassInk)
                        .lineLimit(1)
                        .fixedSize()

                    Image(systemName: showingVoicePopover ? "chevron.up" : "chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(showingVoicePopover ? ReaderTheme.primaryHighlight : ReaderTheme.inkSecondary)
                }
                .padding(.horizontal, 10)
                .frame(minWidth: 126, minHeight: 28)
                .background(
                    Capsule()
                        .fill(showingVoicePopover ? ReaderTheme.badgeTextBackground : Color.clear)
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .help("Switch Voice, Engine, or Language")
            .popover(isPresented: $showingVoicePopover, arrowEdge: .top) {
                VoiceQuickSwitchPopoverContent(
                    viewModel: viewModel,
                    onOpenSettings: {
                        showingVoicePopover = false
                        onOpenSettings()
                    }
                )
                .presentationBackground(ReaderTheme.surfaceContainerLowest)
            }

            capsuleDivider

            // Compact Progress Readout — fixed width prevents capsule resizing as speed alters ETA
            Text(viewModel.capsuleProgressText)
                .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                .foregroundStyle(ReaderTheme.inkCalmed)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
                .frame(width: 102, alignment: .trailing)
                .padding(.trailing, 4)
                .help("Progress · \(viewModel.progressReadout) sentences")
        }
        .padding(.horizontal, 14)
        .frame(height: 56)
        .glassEffect(.regular, in: .capsule)
        .overlay(
            Capsule()
                .strokeBorder(ReaderTheme.outlineVariant.opacity(0.65), lineWidth: 0.75)
        )
        .shadow(color: ReaderTheme.inkPrimary.opacity(0.14), radius: 18, y: 8)
    }

    private var capsuleDivider: some View {
        Rectangle()
            .fill(ReaderTheme.outlineVariant)
            .frame(width: 1, height: 20)
    }

    private var backendStatusColor: Color {
        if viewModel.snapshot.activeEngineKind == .systemFallback || !viewModel.targetModelState.isDownloaded {
            return ReaderTheme.fallbackDot
        }
        return ReaderTheme.readyDot
    }

    static func formattedSpeed(_ rate: Double) -> String {
        if abs(rate.rounded() - rate) < 0.01 {
            return String(format: "%.1f×", rate)
        }
        if abs((rate * 10).rounded() - (rate * 10)) < 0.05 {
            return String(format: "%.1f×", rate)
        }
        return String(format: "%.2f×", rate)
    }
}

private struct CapsuleIconButtonStyle: ButtonStyle {
    @State private var isHovering: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(
                Circle()
                    .fill(
                        configuration.isPressed
                            ? ReaderTheme.surfaceContainerHigh
                            : (isHovering ? ReaderTheme.surfaceContainerHigh.opacity(0.75) : Color.clear)
                    )
            )
            .onHover { hovering in
                withAnimation(.easeOut(duration: 0.12)) {
                    isHovering = hovering
                }
            }
    }
}

// MARK: - Popover 4A: Playback Speed Popover

/// Expanded speed popover (`400pt` wide) with continuous slider, subtle tick marks,
/// guaranteed single-line non-wrapping preset pills (`0.75×`–`3.0×`), and shortcut caption.
struct PlaybackSpeedPopoverContent: View {
    let viewModel: ReaderViewModel

    private let speedPresets: [Double] = [0.75, 1.0, 1.25, 1.5, 2.0, 2.5, 3.0]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Playback Speed")
                    .font(ReaderTheme.Typography.titleSmall)
                    .foregroundStyle(ReaderTheme.inkPrimary)
                Spacer()
                Text(PlayerCapsuleView.formattedSpeed(viewModel.settings.playbackSpeed))
                    .font(ReaderTheme.Typography.headlineMedium.monospacedDigit())
                    .foregroundStyle(ReaderTheme.primaryHighlight)
                    .frame(minWidth: 56, alignment: .trailing)
            }

            VStack(spacing: 5) {
                Slider(
                    value: Binding(
                        get: { viewModel.settings.playbackSpeed },
                        set: { viewModel.setSpeed($0) }
                    ),
                    in: AudioOutputEngine.minRate...AudioOutputEngine.maxRate,
                    step: 0.05
                )
                .tint(ReaderTheme.primary)

                HStack {
                    ForEach(0..<9, id: \.self) { index in
                        Capsule()
                            .fill(index.isMultiple(of: 2) ? ReaderTheme.outline : ReaderTheme.outlineVariant)
                            .frame(width: 1.5, height: index.isMultiple(of: 2) ? 6 : 4)
                        if index < 8 {
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.horizontal, 6)
            }

            // Evenly-sized single-line non-wrapping preset pill row
            HStack(spacing: 6) {
                ForEach(speedPresets, id: \.self) { preset in
                    let isSelected = abs(viewModel.settings.playbackSpeed - preset) < 0.03
                    Button {
                        viewModel.setSpeed(preset)
                    } label: {
                        Text(PlayerCapsuleView.formattedSpeed(preset))
                            .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                            .lineLimit(1)
                            .minimumScaleFactor(0.9)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                            .background(
                                Capsule()
                                    .fill(isSelected ? ReaderTheme.primary : ReaderTheme.surfaceContainer)
                            )
                            .foregroundStyle(isSelected ? ReaderTheme.onPrimary : ReaderTheme.inkPrimary)
                    }
                    .buttonStyle(.plain)
                }
            }

            Text("Pitch-preserved · Shortcuts: ⌘+ / ⌘−")
                .font(ReaderTheme.Typography.labelMedium)
                .foregroundStyle(ReaderTheme.inkSecondary)
        }
        .padding(20)
        .frame(width: 400)
        .background(ReaderTheme.surfaceContainerLowest)
    }
}

// MARK: - Popover 4B: Voice & Language Quick-Switch Popover

/// Per-document English / German language switcher, compact neural engine selector,
/// voice list with one-tap non-disruptive audio previews, and model readiness footer.
struct VoiceQuickSwitchPopoverContent: View {
    let viewModel: ReaderViewModel
    let onOpenSettings: () -> Void

    @State private var previewController = VoicePreviewController()

    private var activeEngine: TTSEngineKind {
        viewModel.documentLanguage == .german ? .supertonic3 : viewModel.settings.preferredEnglishEngine
    }

    private var activeVoices: [TTSVoice] {
        switch (viewModel.documentLanguage, activeEngine) {
        case (.english, .kokoro):
            return KokoroEngine.availableVoices
        case (.english, .supertonic3):
            return SupertonicEngine.availableVoices(for: .english)
        case (.german, _):
            return SupertonicEngine.availableVoices(for: .german)
        default:
            return KokoroEngine.availableVoices
        }
    }

    private var selectedVoiceID: String {
        switch (viewModel.documentLanguage, activeEngine) {
        case (.english, .kokoro):
            return viewModel.settings.kokoroVoiceID
        case (.english, .supertonic3):
            return viewModel.settings.supertonicEnglishVoiceID
        case (.german, _):
            return viewModel.settings.supertonicGermanVoiceID
        default:
            return viewModel.settings.kokoroVoiceID
        }
    }

    private var engineLabel: String {
        switch activeEngine {
        case .kokoro: "Kokoro-82M · 24 kHz"
        case .supertonic3: "Supertonic-3 · 44.1 kHz"
        case .systemFallback: "System Fallback"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Top 2-way Language Segmented Control
            HStack(spacing: 2) {
                languageSegment(.english, title: "English (EN)")
                languageSegment(.german, title: "Deutsch (DE)")
            }
            .padding(3)
            .background(
                RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                    .fill(ReaderTheme.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                    .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
            )

            // Compact Engine Row
            HStack {
                Text("Engine")
                    .font(ReaderTheme.Typography.labelMedium)
                    .foregroundStyle(ReaderTheme.inkSecondary)

                Spacer()

                if viewModel.documentLanguage == .english {
                    Menu {
                        Button {
                            viewModel.settings.preferredEnglishEngine = .kokoro
                            viewModel.syncSettingsToCoordinator()
                        } label: {
                            HStack {
                                Text("Kokoro-82M · 24 kHz (Fast)")
                                if viewModel.settings.preferredEnglishEngine == .kokoro {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }

                        Button {
                            viewModel.settings.preferredEnglishEngine = .supertonic3
                            viewModel.syncSettingsToCoordinator()
                        } label: {
                            HStack {
                                Text("Supertonic-3 · 44.1 kHz")
                                if viewModel.settings.preferredEnglishEngine == .supertonic3 {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(engineLabel)
                                .font(ReaderTheme.Typography.labelMedium)
                                .foregroundStyle(ReaderTheme.inkPrimary)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(ReaderTheme.inkSecondary)
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                } else {
                    Text(engineLabel)
                        .font(ReaderTheme.Typography.labelMedium)
                        .foregroundStyle(ReaderTheme.inkPrimary)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                    .fill(ReaderTheme.surfaceContainerLow)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                    .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
            )

            if let error = previewController.previewErrorMessage {
                Text(error)
                    .font(ReaderTheme.Typography.labelMedium)
                    .foregroundStyle(ReaderTheme.badgePDFText)
                    .fixedSize(horizontal: false, vertical: true)
            }

            // Scrollable Voice List (shows ~4 rows cleanly)
            ScrollView(.vertical) {
                VStack(spacing: 4) {
                    ForEach(activeVoices) { voice in
                        voiceRow(voice)
                    }
                }
            }
            .frame(maxHeight: 216)

            // Status Footer
            VStack(spacing: 0) {
                Rectangle()
                    .fill(ReaderTheme.outlineVariant)
                    .frame(height: 1)
                    .padding(.bottom, 10)

                HStack {
                    statusIndicator
                    Spacer()
                    Button("Open Settings…", action: onOpenSettings)
                        .buttonStyle(.plain)
                        .font(ReaderTheme.Typography.labelMedium)
                        .foregroundStyle(ReaderTheme.primaryHighlight)
                }
            }
        }
        .padding(16)
        .frame(width: 332)
        .background(ReaderTheme.surfaceContainerLowest)
        .onDisappear {
            previewController.stop()
        }
    }

    private func languageSegment(_ language: TextLanguage, title: String) -> some View {
        let isSelected = viewModel.documentLanguage == language
        return Button {
            withAnimation(.easeOut(duration: 0.12)) {
                viewModel.setDocumentLanguage(language)
            }
        } label: {
            Text(title)
                .font(ReaderTheme.Typography.labelMedium)
                .foregroundStyle(isSelected ? ReaderTheme.inkPrimary : ReaderTheme.inkSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.sm, style: .continuous)
                        .fill(isSelected ? ReaderTheme.surfaceContainerLowest : Color.clear)
                        .shadow(color: isSelected ? ReaderTheme.inkPrimary.opacity(0.06) : .clear, radius: 2, y: 1)
                )
        }
        .buttonStyle(.plain)
    }

    private func voiceRow(_ voice: TTSVoice) -> some View {
        let isSelected = voice.id == selectedVoiceID
        let previewKey = "\(voice.engine.rawValue)-\(voice.language.rawValue)-\(voice.id)"
        let isPreviewing = previewController.activePreviewID == previewKey
        let isModelReady = viewModel.targetModelState.isDownloaded

        return HStack(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(ReaderTheme.primaryHighlight)
                    .frame(width: 14)
                    .opacity(isSelected ? 1 : 0)

                VStack(alignment: .leading, spacing: 1) {
                    Text(voice.displayName)
                        .font(ReaderTheme.Typography.labelLarge)
                        .foregroundStyle(ReaderTheme.inkPrimary)
                        .lineLimit(1)
                    if let accent = voice.accentLabel, !accent.isEmpty {
                        Text("\(accent) · \(voice.engine.shortBadgeName)")
                            .font(ReaderTheme.Typography.labelMedium)
                            .foregroundStyle(ReaderTheme.inkSecondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture {
                selectVoice(voice)
            }

            Button {
                previewController.preview(
                    previewKey: previewKey,
                    engineKind: voice.engine,
                    voiceID: voice.id,
                    language: voice.language,
                    kokoroEngine: viewModel.kokoroEngine,
                    supertonicEngine: viewModel.supertonicEngine
                )
            } label: {
                Image(systemName: isPreviewing ? "stop.fill" : "play.fill")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(isSelected || isPreviewing ? ReaderTheme.primaryHighlight : ReaderTheme.inkSecondary)
                    .frame(width: 28, height: 28)
                    .background(
                        Circle()
                            .fill(ReaderTheme.surfaceContainerLowest)
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .disabled(!isModelReady && !isPreviewing)
            .opacity(isModelReady || isPreviewing ? 1 : 0.45)
            .help(isModelReady ? "Preview \(voice.displayName)" : "Download \(activeEngine.displayName) to preview")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(
            RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                .fill(isSelected ? ReaderTheme.badgeTextBackground : Color.clear)
        )
    }

    @ViewBuilder
    private var statusIndicator: some View {
        switch viewModel.targetModelState {
        case .downloaded:
            HStack(spacing: 6) {
                Circle()
                    .fill(ReaderTheme.readyDot)
                    .frame(width: 7, height: 7)
                Text("On-device ready")
                    .font(ReaderTheme.Typography.labelMedium)
                    .foregroundStyle(ReaderTheme.inkSecondary)
            }

        case .downloading(let progress, _):
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text("Downloading \(Int((progress * 100).rounded()))%")
                    .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                    .foregroundStyle(ReaderTheme.inkSecondary)
            }

        case .notDownloaded, .failed:
            Button {
                viewModel.downloadModel(viewModel.targetModelID)
            } label: {
                HStack(spacing: 6) {
                    Circle()
                        .fill(ReaderTheme.fallbackDot)
                        .frame(width: 7, height: 7)
                    Text("Download \(viewModel.targetModelID.displayName)")
                        .font(ReaderTheme.Typography.labelMedium)
                        .foregroundStyle(ReaderTheme.primaryHighlight)
                }
            }
            .buttonStyle(.plain)
        }
    }

    private func selectVoice(_ voice: TTSVoice) {
        switch (voice.language, voice.engine) {
        case (.english, .kokoro):
            viewModel.settings.kokoroVoiceID = voice.id
        case (.english, .supertonic3):
            viewModel.settings.supertonicEnglishVoiceID = voice.id
        case (.german, .supertonic3):
            viewModel.settings.supertonicGermanVoiceID = voice.id
        default:
            break
        }
        viewModel.syncSettingsToCoordinator()
    }
}
