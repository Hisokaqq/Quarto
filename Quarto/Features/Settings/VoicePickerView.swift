@preconcurrency import AVFoundation
import Foundation
import Observation
import SwiftUI

/// Isolated preview player used exclusively by Settings and the Voice quick-switch popover
/// so tapping "Preview" speaks a short EN or DE sample sentence without disturbing the active
/// reader's queue, buffers, or cursor.
@MainActor
@Observable
final class VoicePreviewController: NSObject, AVSpeechSynthesizerDelegate {
    var activePreviewID: String?
    var previewErrorMessage: String?

    private let previewAudioEngine = AudioOutputEngine()
    private let previewSynthesizer = AVSpeechSynthesizer()
    private var previewTask: Task<Void, Never>?
    private var previewGeneration: UInt64 = 0

    override init() {
        super.init()
        previewSynthesizer.delegate = self
    }

    func preview(
        previewKey: String,
        engineKind: TTSEngineKind,
        voiceID: String,
        language: TextLanguage,
        kokoroEngine: KokoroEngine,
        supertonicEngine: SupertonicEngine
    ) {
        // Clicking the currently playing preview button stops it cleanly.
        if activePreviewID == previewKey {
            stop()
            return
        }

        stop()
        previewErrorMessage = nil
        activePreviewID = previewKey
        previewGeneration &+= 1
        let capturedGen = previewGeneration

        let sampleText: String = language == .german
            ? "Hallo! Das ist eine kurze Hörprobe der lokalen Sprachausgabe auf deinem Mac."
            : "Hello! This is a quick preview of local neural speech running on your Mac."

        if engineKind == .systemFallback {
            let utterance = AVSpeechUtterance(string: sampleText)
            utterance.voice = SystemFallbackEngine.bestSystemVoice(
                for: language,
                preferredVoiceID: voiceID.isEmpty ? nil : voiceID
            )
            utterance.rate = AVSpeechUtteranceDefaultSpeechRate
            previewSynthesizer.speak(utterance)
            return
        }

        previewTask = Task { [weak self] in
            guard let self else { return }
            do {
                let engine: any TTSEngine = (engineKind == .kokoro) ? kokoroEngine : supertonicEngine
                guard await engine.isReady() else {
                    self.activePreviewID = nil
                    self.previewErrorMessage = "Download \(engineKind.displayName) first to preview this voice."
                    return
                }

                let request = TTSSynthesisRequest(
                    text: sampleText,
                    language: language,
                    voiceID: voiceID,
                    chunkIndex: 0
                )
                let audio = try await engine.synthesize(request)
                guard !Task.isCancelled, self.previewGeneration == capturedGen else { return }

                await self.previewAudioEngine.stop(newGenerationID: capturedGen)
                await self.previewAudioEngine.setRate(1.0)
                try await self.previewAudioEngine.schedule(
                    audio: audio,
                    workIndex: 0,
                    chunkIndex: 0,
                    generationID: capturedGen,
                    timings: [],
                    onFinished: { [weak self] _, finishedGen in
                        Task { @MainActor in
                            guard let self, self.previewGeneration == finishedGen else { return }
                            self.activePreviewID = nil
                        }
                    }
                )
                try await self.previewAudioEngine.play()
            } catch is CancellationError {
                // Cancelled cleanly by stop() or another preview tap.
            } catch {
                if self.previewGeneration == capturedGen {
                    self.activePreviewID = nil
                    self.previewErrorMessage = error.localizedDescription
                }
            }
        }
    }

    func stop() {
        previewGeneration &+= 1
        let gen = previewGeneration
        previewTask?.cancel()
        previewTask = nil
        activePreviewID = nil

        if previewSynthesizer.isSpeaking || previewSynthesizer.isPaused {
            previewSynthesizer.stopSpeaking(at: .immediate)
        }
        Task {
            await previewAudioEngine.stop(newGenerationID: gen)
        }
    }

    // MARK: - AVSpeechSynthesizerDelegate

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.activePreviewID = nil
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.activePreviewID = nil
        }
    }
}

/// Warm Apple Books Editorial voice selection and reading-comfort preferences for English
/// (Kokoro-82M, Supertonic-3, System Fallback), German (Supertonic-3, System Fallback),
/// and PDF/Clean-Text comfort toggles — with one-tap non-disruptive audio previews.
struct VoicePickerView: View {
    @Bindable var viewModel: ReaderViewModel
    @State private var previewController = VoicePreviewController()

    private let kokoroVoices: [TTSVoice] = KokoroEngine.availableVoices
    private let supertonicEnglishVoices: [TTSVoice] = SupertonicEngine.availableVoices(for: .english)
    private let supertonicGermanVoices: [TTSVoice] = SupertonicEngine.availableVoices(for: .german)
    private let systemEnglishVoices: [TTSVoice] = SystemFallbackEngine.availableVoices(for: .english)
    private let systemGermanVoices: [TTSVoice] = SystemFallbackEngine.availableVoices(for: .german)

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            if let error = previewController.previewErrorMessage {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill")
                        .foregroundStyle(ReaderTheme.amberHighlight)
                    Text(error)
                        .font(ReaderTheme.Typography.labelMedium)
                        .foregroundStyle(ReaderTheme.inkPrimary)
                    Spacer()
                    Button("Dismiss") {
                        previewController.previewErrorMessage = nil
                    }
                    .buttonStyle(.plain)
                    .font(ReaderTheme.Typography.labelMedium)
                    .foregroundStyle(ReaderTheme.primaryHighlight)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .fill(ReaderTheme.amberHighlight.opacity(0.14))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .strokeBorder(ReaderTheme.amberHighlight.opacity(0.35), lineWidth: 1)
                )
            }

            // MARK: Section 1 — English (EN)
            settingsGroup(title: "English (EN)") {
                VStack(spacing: 0) {
                    englishEngineRow

                    rowDivider

                    voiceMenuRow(
                        label: "Kokoro-82M Voice",
                        voices: kokoroVoices,
                        selection: Binding(
                            get: { viewModel.settings.kokoroVoiceID },
                            set: { newVoice in
                                viewModel.settings.kokoroVoiceID = newVoice
                                viewModel.syncSettingsToCoordinator()
                            }
                        ),
                        previewKey: "en-kokoro",
                        engineKind: .kokoro,
                        language: .english,
                        modelDownloaded: viewModel.modelStates[.kokoroV3]?.isDownloaded == true
                    )

                    rowDivider

                    voiceMenuRow(
                        label: "Supertonic-3 Voice",
                        voices: supertonicEnglishVoices,
                        selection: Binding(
                            get: { viewModel.settings.supertonicEnglishVoiceID },
                            set: { newVoice in
                                viewModel.settings.supertonicEnglishVoiceID = newVoice
                                viewModel.syncSettingsToCoordinator()
                            }
                        ),
                        previewKey: "en-supertonic",
                        engineKind: .supertonic3,
                        language: .english,
                        modelDownloaded: viewModel.modelStates[.supertonic3V2]?.isDownloaded == true
                    )

                    rowDivider

                    systemFallbackMenuRow(
                        label: "System Fallback",
                        voices: systemEnglishVoices,
                        selection: Binding(
                            get: { viewModel.settings.systemEnglishVoiceID },
                            set: { newVoice in
                                viewModel.settings.systemEnglishVoiceID = newVoice
                                viewModel.syncSettingsToCoordinator()
                            }
                        ),
                        previewKey: "en-system",
                        language: .english
                    )
                }
            }

            // MARK: Section 2 — German (DE — Supertonic-3)
            settingsGroup(title: "German (DE — Supertonic-3)") {
                VStack(spacing: 0) {
                    voiceMenuRow(
                        label: "Supertonic-3 Voice",
                        voices: supertonicGermanVoices,
                        selection: Binding(
                            get: { viewModel.settings.supertonicGermanVoiceID },
                            set: { newVoice in
                                viewModel.settings.supertonicGermanVoiceID = newVoice
                                viewModel.syncSettingsToCoordinator()
                            }
                        ),
                        previewKey: "de-supertonic",
                        engineKind: .supertonic3,
                        language: .german,
                        modelDownloaded: viewModel.modelStates[.supertonic3V2]?.isDownloaded == true
                    )

                    rowDivider

                    systemFallbackMenuRow(
                        label: "System Fallback",
                        voices: systemGermanVoices,
                        selection: Binding(
                            get: { viewModel.settings.systemGermanVoiceID },
                            set: { newVoice in
                                viewModel.settings.systemGermanVoiceID = newVoice
                                viewModel.syncSettingsToCoordinator()
                            }
                        ),
                        previewKey: "de-system",
                        language: .german
                    )
                }
            }

            // MARK: Section 3 — Reading Comfort
            settingsGroup(title: "Reading Comfort") {
                VStack(spacing: 0) {
                    HStack(spacing: 16) {
                        Text("Dark-mode PDF paper tone")
                            .font(ReaderTheme.Typography.bodyMedium)
                            .foregroundStyle(ReaderTheme.inkPrimary)

                        Spacer(minLength: 8)

                        paperToneSegmentedControl
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)

                    rowDivider

                    HStack(spacing: 16) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Show upcoming chunk cue")
                                .font(ReaderTheme.Typography.bodyMedium)
                                .foregroundStyle(ReaderTheme.inkPrimary)
                            Text("Subtle buffering dot and dotted underline while synthesizing ahead")
                                .font(ReaderTheme.Typography.labelMedium)
                                .foregroundStyle(ReaderTheme.inkSecondary)
                        }

                        Spacer(minLength: 8)

                        Toggle(
                            "Show upcoming chunk cue",
                            isOn: Binding(
                                get: { viewModel.settings.showProcessingHighlight },
                                set: { viewModel.settings.showProcessingHighlight = $0 }
                            )
                        )
                        .labelsHidden()
                        .toggleStyle(.switch)
                        .tint(ReaderTheme.primary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
        }
        .onDisappear {
            previewController.stop()
        }
    }

    // MARK: - Subviews

    private var englishEngineRow: some View {
        HStack(spacing: 16) {
            Text("Default English Engine")
                .font(ReaderTheme.Typography.bodyMedium)
                .foregroundStyle(ReaderTheme.inkPrimary)

            Spacer(minLength: 8)

            HStack(spacing: 2) {
                engineSegmentButton(
                    title: "Kokoro-82M (Fast, 24 kHz)",
                    engine: .kokoro
                )
                engineSegmentButton(
                    title: "Supertonic-3 (44.1 kHz)",
                    engine: .supertonic3
                )
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                    .fill(ReaderTheme.surfaceContainer)
            )
            .overlay(
                RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                    .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
    }

    private func engineSegmentButton(title: String, engine: TTSEngineKind) -> some View {
        let isSelected = viewModel.settings.preferredEnglishEngine == engine
        return Button {
            viewModel.settings.preferredEnglishEngine = engine
            viewModel.syncSettingsToCoordinator()
        } label: {
            Text(title)
                .font(ReaderTheme.Typography.labelMedium)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.sm, style: .continuous)
                        .fill(isSelected ? ReaderTheme.primary : Color.clear)
                )
                .foregroundStyle(isSelected ? ReaderTheme.onPrimary : ReaderTheme.inkSecondary)
        }
        .buttonStyle(.plain)
    }

    private var paperToneSegmentedControl: some View {
        HStack(spacing: 2) {
            ForEach(PDFPaperTone.allCases) { tone in
                let isSelected = viewModel.settings.pdfPaperTone == tone
                Button {
                    viewModel.settings.pdfPaperTone = tone
                } label: {
                    Text(tone.displayName)
                        .font(ReaderTheme.Typography.labelMedium)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            RoundedRectangle(cornerRadius: ReaderTheme.Radius.sm, style: .continuous)
                                .fill(isSelected ? ReaderTheme.surfaceContainerLowest : Color.clear)
                                .shadow(
                                    color: isSelected ? Color.black.opacity(0.08) : .clear,
                                    radius: 2,
                                    y: 1
                                )
                        )
                        .foregroundStyle(isSelected ? ReaderTheme.inkPrimary : ReaderTheme.inkSecondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                .fill(ReaderTheme.surfaceContainer)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
        )
    }

    private func voiceMenuRow(
        label: String,
        voices: [TTSVoice],
        selection: Binding<String>,
        previewKey: String,
        engineKind: TTSEngineKind,
        language: TextLanguage,
        modelDownloaded: Bool
    ) -> some View {
        let selectedVoice = voices.first(where: { $0.id == selection.wrappedValue }) ?? voices.first
        let selectedTitle = selectedVoice.map { voiceDisplayLabel($0) } ?? "Default"

        return HStack(spacing: 12) {
            Text(label)
                .font(ReaderTheme.Typography.bodyMedium)
                .foregroundStyle(ReaderTheme.inkPrimary)

            Spacer(minLength: 8)

            Menu {
                ForEach(voices) { voice in
                    Button {
                        selection.wrappedValue = voice.id
                    } label: {
                        HStack {
                            Text(voiceDisplayLabel(voice))
                            if voice.id == selection.wrappedValue {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                warmMenuLabel(title: selectedTitle)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()

            previewPillButton(
                previewKey: previewKey,
                isEnabled: modelDownloaded || previewController.activePreviewID == previewKey,
                helpText: modelDownloaded
                    ? "Play a short sample without disturbing the reader"
                    : "Download \(engineKind.displayName) in the Models tab first"
            ) {
                previewController.preview(
                    previewKey: previewKey,
                    engineKind: engineKind,
                    voiceID: selection.wrappedValue,
                    language: language,
                    kokoroEngine: viewModel.kokoroEngine,
                    supertonicEngine: viewModel.supertonicEngine
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func systemFallbackMenuRow(
        label: String,
        voices: [TTSVoice],
        selection: Binding<String>,
        previewKey: String,
        language: TextLanguage
    ) -> some View {
        let selectedTitle: String = {
            if selection.wrappedValue.isEmpty {
                return "Automatic (Best Installed)"
            }
            if let voice = voices.first(where: { $0.id == selection.wrappedValue }) {
                return "\(voice.displayName) [\(voice.accentLabel ?? language.badgeText)]"
            }
            return "Automatic (Best Installed)"
        }()

        return HStack(spacing: 12) {
            Text(label)
                .font(ReaderTheme.Typography.bodyMedium)
                .foregroundStyle(ReaderTheme.inkPrimary)

            Spacer(minLength: 8)

            Menu {
                Button {
                    selection.wrappedValue = ""
                } label: {
                    HStack {
                        Text("Automatic (Best Installed)")
                        if selection.wrappedValue.isEmpty {
                            Image(systemName: "checkmark")
                        }
                    }
                }

                if !voices.isEmpty {
                    Divider()
                }

                ForEach(voices) { voice in
                    Button {
                        selection.wrappedValue = voice.id
                    } label: {
                        HStack {
                            Text("\(voice.displayName) [\(voice.accentLabel ?? language.badgeText)]")
                            if voice.id == selection.wrappedValue {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            } label: {
                warmMenuLabel(title: selectedTitle)
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()

            previewPillButton(
                previewKey: previewKey,
                isEnabled: true,
                helpText: "Play a short macOS System Fallback sample"
            ) {
                previewController.preview(
                    previewKey: previewKey,
                    engineKind: .systemFallback,
                    voiceID: selection.wrappedValue,
                    language: language,
                    kokoroEngine: viewModel.kokoroEngine,
                    supertonicEngine: viewModel.supertonicEngine
                )
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func warmMenuLabel(title: String) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(ReaderTheme.Typography.bodyMedium)
                .foregroundStyle(ReaderTheme.inkPrimary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 8)

            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(ReaderTheme.inkSecondary)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 5)
        .frame(width: 232)
        .background(
            RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                .fill(ReaderTheme.surfaceContainerLow)
        )
        .overlay(
            RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
        )
    }

    private func previewPillButton(
        previewKey: String,
        isEnabled: Bool,
        helpText: String,
        action: @escaping () -> Void
    ) -> some View {
        let isPlaying = previewController.activePreviewID == previewKey
        return Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: isPlaying ? "stop.fill" : "play.fill")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(isEnabled ? ReaderTheme.primaryHighlight : ReaderTheme.inkTertiary)
                Text(isPlaying ? "Stop" : "Preview")
                    .font(ReaderTheme.Typography.labelMedium)
                    .foregroundStyle(isEnabled ? ReaderTheme.inkPrimary : ReaderTheme.inkTertiary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .frame(minWidth: 78)
            .background(
                Capsule()
                    .fill(isPlaying ? ReaderTheme.badgeTextBackground : ReaderTheme.surfaceContainerLowest)
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        isPlaying ? ReaderTheme.primary.opacity(0.35) : ReaderTheme.outlineVariant,
                        lineWidth: 1
                    )
            )
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .help(helpText)
    }

    private func settingsGroup<Content: View>(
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

    private func voiceDisplayLabel(_ voice: TTSVoice) -> String {
        if let accent = voice.accentLabel, !accent.isEmpty {
            return "\(voice.displayName) — \(accent)"
        }
        return voice.displayName
    }
}
