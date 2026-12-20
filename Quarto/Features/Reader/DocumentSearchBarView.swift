import AppKit
import SwiftUI

/// Docked `40pt` in-document search bar (`⌘F`) positioned directly beneath the unified top toolbar.
/// Pushes the reader canvas down cleanly rather than floating over document text.
struct DocumentSearchBarView: View {
    @Binding var query: String
    @Binding var scope: DocumentSearchScope
    let showsScopePicker: Bool
    let matchCount: Int
    let activeMatchIndex: Int
    let focusTrigger: Int
    let onPreviousMatch: () -> Void
    let onNextMatch: () -> Void
    let onReadFromMatch: () -> Void
    let onClose: () -> Void

    @State private var isFieldFocused: Bool = false
    @State private var localFocusTrigger: Int = 0

    private var counterLabel: String {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        guard matchCount > 0 else { return "0 / 0" }
        let displayIndex = min(matchCount, max(1, activeMatchIndex + 1))
        return "\(displayIndex) / \(matchCount)"
    }

    var body: some View {
        HStack(spacing: ReaderTheme.Spacing.gutterMD) {
            // Left cluster: search input + live counter + prev/next arrows
            HStack(spacing: ReaderTheme.Spacing.gutterSM) {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(ReaderTheme.inkSecondary)

                    AutoFocusSearchInput(
                        text: $query,
                        isFocused: $isFieldFocused,
                        placeholder: "Find in document…",
                        focusTrigger: focusTrigger + localFocusTrigger,
                        onSubmit: { isReverse in
                            if isReverse {
                                onPreviousMatch()
                            } else {
                                onNextMatch()
                            }
                        },
                        onCancel: onClose
                    )
                    .frame(height: 18)

                    if !query.isEmpty {
                        Button {
                            query = ""
                            localFocusTrigger &+= 1
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 12))
                                .foregroundStyle(ReaderTheme.inkTertiary)
                        }
                        .buttonStyle(.plain)
                        .help("Clear search")
                    }
                }
                .padding(.horizontal, 9)
                .frame(height: 28)
                .frame(minWidth: 180, maxWidth: 300)
                .background(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .fill(ReaderTheme.surfaceContainerLow)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .strokeBorder(isFieldFocused ? ReaderTheme.primary : ReaderTheme.outline, lineWidth: 1)
                )

                if !counterLabel.isEmpty {
                    Text(counterLabel)
                        .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                        .foregroundStyle(matchCount > 0 ? ReaderTheme.inkCalmed : ReaderTheme.badgePDFText)
                        .fixedSize()
                }

                HStack(spacing: 0) {
                    Button(action: onPreviousMatch) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(matchCount > 0 ? ReaderTheme.inkSecondary : ReaderTheme.inkTertiary)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .disabled(matchCount == 0)
                    .help("Previous Match (⇧Return)")

                    Rectangle()
                        .fill(ReaderTheme.outlineVariant)
                        .frame(width: 1, height: 14)

                    Button(action: onNextMatch) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(matchCount > 0 ? ReaderTheme.inkSecondary : ReaderTheme.inkTertiary)
                            .frame(width: 26, height: 26)
                    }
                    .buttonStyle(.plain)
                    .disabled(matchCount == 0)
                    .help("Next Match (Return)")
                }
                .background(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .fill(ReaderTheme.surfaceContainerLow)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
                )
                .fixedSize()
            }

            Spacer(minLength: 8)

            // Right cluster: scope menu (PDF only) + Read from match CTA + Close
            HStack(spacing: ReaderTheme.Spacing.gutterSM) {
                if showsScopePicker {
                    Menu {
                        ForEach(DocumentSearchScope.allCases) { option in
                            Button {
                                scope = option
                            } label: {
                                HStack {
                                    Text(option.rawValue)
                                    if scope == option {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(scope.rawValue)
                                .font(ReaderTheme.Typography.labelMedium)
                            Image(systemName: "chevron.down")
                                .font(.system(size: 9, weight: .semibold))
                                .foregroundStyle(ReaderTheme.inkSecondary)
                        }
                        .foregroundStyle(ReaderTheme.inkPrimary)
                        .padding(.horizontal, 10)
                        .frame(height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                                .fill(ReaderTheme.surfaceContainerLow)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                                .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
                        )
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .fixedSize()
                }

                Button(action: onReadFromMatch) {
                    HStack(spacing: 5) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 10, weight: .semibold))
                        Text("Read from match")
                            .font(ReaderTheme.Typography.labelMedium)
                    }
                    .foregroundStyle(ReaderTheme.onPrimary)
                    .padding(.horizontal, 12)
                    .frame(height: 28)
                    .background(Capsule().fill(ReaderTheme.primary))
                }
                .buttonStyle(.plain)
                .disabled(matchCount == 0)
                .opacity(matchCount == 0 ? 0.45 : 1.0)
                .help("Start audio playback from the highlighted match")

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(ReaderTheme.inkSecondary)
                        .frame(width: 28, height: 28)
                        .background(
                            RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                                .fill(Color.clear)
                        )
                }
                .buttonStyle(.plain)
                .help("Close Find Bar (Esc)")
            }
        }
        .padding(.horizontal, ReaderTheme.Spacing.gutterXL)
        .frame(height: 40)
        .background(ReaderTheme.surfaceContainerLowest)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(ReaderTheme.outlineVariant)
                .frame(height: 1)
        }
        .onExitCommand {
            onClose()
        }
    }
}

/// Native AppKit `NSTextField` wrapper that immediately claims `NSWindow.makeFirstResponder`
/// on window attachment and whenever `focusTrigger` increments (e.g., `⌘F` while `PDFView`
/// or another control holds focus), allowing zero-delay typing.
private struct AutoFocusSearchInput: NSViewRepresentable {
    @Binding var text: String
    @Binding var isFocused: Bool
    let placeholder: String
    let focusTrigger: Int
    let onSubmit: (Bool) -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> AutoFocusSearchTextField {
        let field = AutoFocusSearchTextField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = NSFont.systemFont(ofSize: 13, weight: .regular)
        field.textColor = NSColor(ReaderTheme.inkPrimary)
        field.placeholderString = placeholder
        field.usesSingleLineMode = true
        field.lineBreakMode = .byTruncatingTail
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.stringValue = text
        field.onFocusStateChanged = { [weak coordinator = context.coordinator] focused in
            coordinator?.updateFocusState(focused)
        }
        context.coordinator.lastFocusTrigger = focusTrigger
        return field
    }

    func updateNSView(_ nsView: AutoFocusSearchTextField, context: Context) {
        context.coordinator.parent = self

        if nsView.stringValue != text {
            nsView.stringValue = text
        }
        nsView.textColor = NSColor(ReaderTheme.inkPrimary)
        nsView.placeholderString = placeholder

        if context.coordinator.lastFocusTrigger != focusTrigger {
            context.coordinator.lastFocusTrigger = focusTrigger
            nsView.claimFirstResponder(selectAll: true)
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: AutoFocusSearchInput
        var lastFocusTrigger: Int = 0

        init(_ parent: AutoFocusSearchInput) {
            self.parent = parent
        }

        func updateFocusState(_ focused: Bool) {
            if parent.isFocused != focused {
                parent.isFocused = focused
            }
        }

        func controlTextDidBeginEditing(_ obj: Notification) {
            updateFocusState(true)
        }

        func controlTextDidEndEditing(_ obj: Notification) {
            updateFocusState(false)
        }

        func controlTextDidChange(_ obj: Notification) {
            guard let field = obj.object as? NSTextField else { return }
            if parent.text != field.stringValue {
                parent.text = field.stringValue
            }
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
            if commandSelector == #selector(NSResponder.insertNewline(_:)) {
                let isReverse = NSEvent.modifierFlags.contains(.shift)
                parent.onSubmit(isReverse)
                return true
            }
            if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
                parent.onCancel()
                return true
            }
            return false
        }
    }
}

private final class AutoFocusSearchTextField: NSTextField {
    var onFocusStateChanged: ((Bool) -> Void)?
    private var hasClaimedInitialFocus = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !hasClaimedInitialFocus else { return }
        hasClaimedInitialFocus = true
        claimFirstResponder(selectAll: true)
    }

    override func becomeFirstResponder() -> Bool {
        let didBecome = super.becomeFirstResponder()
        if didBecome {
            onFocusStateChanged?(true)
        }
        return didBecome
    }

    func claimFirstResponder(selectAll: Bool) {
        let focusNow = { [weak self] (shouldSelectAll: Bool) in
            guard let self, let window = self.window else { return }
            let alreadyFocused = (window.firstResponder === self)
                || (self.currentEditor() != nil && window.firstResponder === self.currentEditor())
            if !alreadyFocused {
                window.makeFirstResponder(self)
            }
            if shouldSelectAll {
                self.currentEditor()?.selectAll(nil)
            }
            self.onFocusStateChanged?(true)
        }

        // Claim synchronously so even an immediate keystroke lands in the field.
        focusNow(selectAll)

        // Confirm on the next main runloop turn in case an active PDFView or SwiftUI
        // layout transition completes after viewDidMoveToWindow().
        DispatchQueue.main.async { [weak self] in
            guard let self, let window = self.window else { return }
            let alreadyFocused = (window.firstResponder === self)
                || (self.currentEditor() != nil && window.firstResponder === self.currentEditor())
            if !alreadyFocused {
                window.makeFirstResponder(self)
                if selectAll {
                    self.currentEditor()?.selectAll(nil)
                }
                self.onFocusStateChanged?(true)
            }
        }
    }
}
