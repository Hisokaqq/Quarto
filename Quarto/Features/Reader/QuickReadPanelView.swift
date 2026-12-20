import SwiftUI

/// Compact floating macOS utility panel (`460 × 310`) triggered by the global Quick Read
/// shortcut (`⌃⌥S` by default). Displays the captured selection on warm editorial paper with
/// live sentence/word highlighting, click-any-word seeking, compact transport controls,
/// speed/voice popovers, and a one-click "Save to Library" button.
struct QuickReadPanelView: View {
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.openSettings) private var openSettings

    @Bindable var viewModel: ReaderViewModel

    @State private var showingSpeedPopover = false
    @State private var showingVoicePopover = false

    private var hasChunks: Bool {
        !viewModel.chunks.isEmpty
    }

    private var backendStatusColor: Color {
        if viewModel.snapshot.activeEngineKind == .systemFallback || !viewModel.targetModelState.isDownloaded {
            return ReaderTheme.fallbackDot
        }
        return ReaderTheme.readyDot
    }

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            Rectangle()
                .fill(ReaderTheme.outlineVariant)
                .frame(height: 1)

            textRegion

            Rectangle()
                .fill(ReaderTheme.outlineVariant)
                .frame(height: 1)

            footerStrip
        }
        .frame(width: 460, height: 310)
        .background(ReaderTheme.quickReadPanelBackground)
        .toolbarVisibility(.hidden, for: .windowToolbar)
        .onKeyPress(.space) {
            guard hasChunks else { return .ignored }
            viewModel.togglePlayPause()
            return .handled
        }
        .onKeyPress(.leftArrow) {
            guard hasChunks else { return .ignored }
            viewModel.previousSentence()
            return .handled
        }
        .onKeyPress(.rightArrow) {
            guard hasChunks else { return .ignored }
            viewModel.nextSentence()
            return .handled
        }
        .onKeyPress(.escape) {
            closePanelAndDismissQuickRead()
            return .handled
        }
        .onDisappear {
            // If closed without saving to Library, stop ephemeral Quick Read playback cleanly.
            // When "Save to Library" is tapped, `quickReadSession` is already cleared so playback continues.
            if viewModel.quickReadSession != nil {
                Task {
                    await viewModel.dismissQuickRead()
                }
            }
        }
    }

    // MARK: - Slim Header Bar

    private var headerBar: some View {
        HStack(spacing: 8) {
            Button {
                closePanelAndDismissQuickRead()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 9, weight: .bold))
                    .foregroundStyle(ReaderTheme.inkSecondary)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(ReaderTheme.surfaceContainerHigh))
            }
            .buttonStyle(.plain)
            .help("Dismiss Quarto Quick Read (Esc)")

            Circle()
                .fill(backendStatusColor)
                .frame(width: 8, height: 8)

            Text("Quarto Quick Read")
                .font(ReaderTheme.Typography.titleSmall)
                .foregroundStyle(ReaderTheme.inkPrimary)
                .lineLimit(1)
                .fixedSize()

            EditorialBadge(
                text: "Captured via \(viewModel.currentHotkeyShortcut.symbolDisplayString)",
                foreground: ReaderTheme.badgeQuickText,
                background: ReaderTheme.badgeQuickBackground,
                uppercase: false
            )
            .help(capturedHelpText)

            EditorialBadge(
                text: viewModel.documentLanguage.badgeText,
                foreground: ReaderTheme.badgeLangText,
                background: ReaderTheme.badgeLangBackground
            )

            Spacer(minLength: 4)

            Button {
                viewModel.saveQuickReadToLibrary()
                dismissWindow(id: QuickReadWindowID.value)
            } label: {
                Text("Save to Library")
                    .font(ReaderTheme.Typography.labelMedium)
                    .foregroundStyle(ReaderTheme.inkPrimary)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(Capsule().fill(ReaderTheme.surfaceContainerLowest))
                    .overlay(Capsule().strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .disabled(viewModel.quickReadSession == nil)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(ReaderTheme.surfaceContainerLow)
    }

    private var capturedHelpText: String {
        if let appName = viewModel.quickReadSession?.sourceAppName, !appName.isEmpty {
            return "Captured from \(appName)"
        }
        return "Captured via global shortcut"
    }

    // MARK: - Scrollable Warm Paper Text Region

    private var textRegion: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                if viewModel.chunks.isEmpty {
                    VStack(spacing: 6) {
                        Text("No Quarto Quick Read text active")
                            .font(ReaderTheme.Typography.titleSmall)
                            .foregroundStyle(ReaderTheme.inkSecondary)
                        Text("Select text in any macOS app and press \(viewModel.currentHotkeyShortcut.symbolDisplayString) to read it in Quarto.")
                            .font(ReaderTheme.Typography.labelMedium)
                            .foregroundStyle(ReaderTheme.inkTertiary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 160)
                    .padding(.horizontal, 20)
                } else {
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(viewModel.chunks) { chunk in
                            QuickReadChunkRow(
                                chunk: chunk,
                                isActive: chunk.chunkIndex == viewModel.snapshot.activeChunkIndex,
                                activeWordIndex: chunk.chunkIndex == viewModel.snapshot.activeChunkIndex
                                    ? viewModel.snapshot.activeWordIndex
                                    : nil
                            )
                            .id(chunk.chunkIndex)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                }
            }
            .background(ReaderTheme.surface)
            .onChange(of: viewModel.snapshot.activeChunkIndex) { _, newChunkIndex in
                withAnimation(.easeInOut(duration: 0.22)) {
                    proxy.scrollTo(newChunkIndex, anchor: .center)
                }
            }
            .environment(
                \.openURL,
                OpenURLAction { url in
                    if handleWordClickURL(url) {
                        return .handled
                    }
                    return .systemAction
                }
            )
        }
    }

    private func handleWordClickURL(_ url: URL) -> Bool {
        guard url.scheme == "readerword",
              let host = url.host,
              let chunkIndex = Int(host) else {
            return false
        }
        let pathWord = url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard let wordIndex = Int(pathWord) else { return false }
        viewModel.seek(toChunkIndex: chunkIndex, wordIndex: wordIndex, autoPlay: true)
        return true
    }

    // MARK: - Compact Bottom Transport Strip + Full-Width Progress Bar

    private var footerStrip: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    Button {
                        viewModel.previousSentence()
                    } label: {
                        Image(systemName: "backward.end.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(hasChunks ? ReaderTheme.inkPrimary : ReaderTheme.inkTertiary)
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasChunks)
                    .help("Previous sentence (←)")

                    Button {
                        viewModel.togglePlayPause()
                    } label: {
                        Image(systemName: viewModel.snapshot.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(ReaderTheme.glassPlayIcon)
                            .offset(x: viewModel.snapshot.isPlaying ? 0 : 1)
                            .frame(width: 32, height: 32)
                            .background(Circle().fill(ReaderTheme.inkPrimary))
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasChunks)
                    .help(viewModel.snapshot.isPlaying ? "Pause (Space)" : "Play (Space)")

                    Button {
                        viewModel.nextSentence()
                    } label: {
                        Image(systemName: "forward.end.fill")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(hasChunks ? ReaderTheme.inkPrimary : ReaderTheme.inkTertiary)
                            .frame(width: 28, height: 28)
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!hasChunks)
                    .help("Next sentence (→)")
                }

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    Button {
                        showingSpeedPopover.toggle()
                    } label: {
                        Text(PlayerCapsuleView.formattedSpeed(viewModel.settings.playbackSpeed))
                            .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                            .foregroundStyle(ReaderTheme.inkPrimary)
                            .lineLimit(1)
                            .frame(width: 50, height: 24)
                            .background(Capsule().fill(ReaderTheme.surfaceContainerLowest))
                            .overlay(Capsule().strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1))
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showingSpeedPopover, arrowEdge: .top) {
                        PlaybackSpeedPopoverContent(viewModel: viewModel)
                            .presentationBackground(ReaderTheme.surfaceContainerLowest)
                    }

                    Button {
                        showingVoicePopover.toggle()
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(backendStatusColor)
                                .frame(width: 6, height: 6)
                            Text(viewModel.activeBackendBadgeText)
                                .font(ReaderTheme.Typography.labelMedium)
                                .foregroundStyle(ReaderTheme.inkPrimary)
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 8)
                        .frame(height: 24)
                        .background(Capsule().fill(ReaderTheme.surfaceContainerLowest))
                        .overlay(Capsule().strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1))
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .popover(isPresented: $showingVoicePopover, arrowEdge: .top) {
                        VoiceQuickSwitchPopoverContent(
                            viewModel: viewModel,
                            onOpenSettings: {
                                showingVoicePopover = false
                                openSettings()
                            }
                        )
                        .presentationBackground(ReaderTheme.surfaceContainerLowest)
                    }
                }

                Spacer(minLength: 4)

                Text(viewModel.quickReadProgressText)
                    .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                    .foregroundStyle(ReaderTheme.inkSecondary)
                    .lineLimit(1)
                    .frame(minWidth: 74, alignment: .trailing)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)

            EditorialProgressBar(
                fraction: viewModel.progressFraction,
                height: 4,
                cornerRadius: 0
            )
        }
        .background(ReaderTheme.surfaceContainerLow)
    }

    private func closePanelAndDismissQuickRead() {
        Task {
            await viewModel.dismissQuickRead()
            dismissWindow(id: QuickReadWindowID.value)
        }
    }
}

/// Compact sentence row inside the Quick Read floating utility panel with click-any-word
/// seeking, slate-blue active sentence wash, and apricot-amber active word pill.
private struct QuickReadChunkRow: View {
    let chunk: TextChunk
    let isActive: Bool
    let activeWordIndex: Int?

    var body: some View {
        Text(attributedSentence)
            .font(ReaderTheme.Typography.readingSerifSmall)
            .lineSpacing(6)
            .tint(isActive ? ReaderTheme.inkPrimary : ReaderTheme.inkCalmed)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, isActive ? 8 : 0)
            .padding(.vertical, isActive ? 5 : 1)
            .background {
                if isActive {
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.sm, style: .continuous)
                        .fill(ReaderTheme.cleanTextSentenceWash)
                }
            }
            .padding(.horizontal, isActive ? -8 : 0)
            .animation(.easeOut(duration: 0.14), value: isActive)
    }

    private var attributedSentence: AttributedString {
        let baseText = chunk.displayText
        var attributed = AttributedString(baseText)
        attributed.foregroundColor = isActive ? ReaderTheme.inkPrimary : ReaderTheme.inkCalmed

        let utf16View = baseText.utf16
        let totalUTF16 = utf16View.count

        for word in chunk.words {
            let start = word.rangeInChunk.location
            let end = word.rangeInChunk.endLocation
            guard start >= 0, end <= totalUTF16, start < end else { continue }

            let utf16Start = utf16View.index(utf16View.startIndex, offsetBy: start)
            let utf16End = utf16View.index(utf16View.startIndex, offsetBy: end)
            guard let stringStart = utf16Start.samePosition(in: baseText),
                  let stringEnd = utf16End.samePosition(in: baseText),
                  let attrStart = AttributedString.Index(stringStart, within: attributed),
                  let attrEnd = AttributedString.Index(stringEnd, within: attributed),
                  attrStart < attrEnd else {
                continue
            }

            let attrRange = attrStart..<attrEnd
            if let wordURL = URL(string: "readerword://\(chunk.chunkIndex)/\(word.wordIndex)") {
                attributed[attrRange].link = wordURL
            }
            attributed[attrRange].underlineStyle = nil

            if let activeWordIndex, word.wordIndex == activeWordIndex {
                attributed[attrRange].backgroundColor = ReaderTheme.cleanTextWordPill
                attributed[attrRange].foregroundColor = ReaderTheme.inkPrimary
                attributed[attrRange].inlinePresentationIntent = .stronglyEmphasized
            }
        }

        return attributed
    }
}
