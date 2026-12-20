import SwiftUI

/// Modal editor sheet for pasting or typing text, styled in the Warm Apple Books Editorial theme,
/// with editable title (auto-suggested from the first line when left blank) and live EN/DE detection.
struct PasteTextSheet: View {
    @Environment(\.dismiss) private var dismiss

    let onCreate: (String, String, TextLanguage, Bool) -> Void

    @State private var title: String = ""
    @State private var bodyText: String = ""
    @State private var manualLanguageOverride: TextLanguage?

    private var detectedLanguage: TextLanguage {
        LanguageDetector.detect(bodyText)
    }

    private var effectiveLanguage: TextLanguage {
        manualLanguageOverride ?? detectedLanguage
    }

    private var placeholderTitle: String {
        let trimmed = bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "Title (auto-suggested from first line)" }
        return ReaderViewModel.suggestedTitle(explicitTitle: "", text: trimmed)
    }

    private var canSubmit: Bool {
        !bodyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Paste or Type Text")
                    .font(ReaderTheme.Typography.headlineMedium)
                    .foregroundStyle(ReaderTheme.inkPrimary)
                Spacer()
                languagePicker
            }

            TextField(placeholderTitle, text: $title)
                .textFieldStyle(.plain)
                .font(ReaderTheme.Typography.bodyMedium)
                .foregroundStyle(ReaderTheme.inkPrimary)
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .fill(ReaderTheme.surfaceContainerLowest)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
                )

            TextEditor(text: $bodyText)
                .font(ReaderTheme.Typography.readingSerifSmall)
                .foregroundStyle(ReaderTheme.inkPrimary)
                .scrollContentBackground(.hidden)
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.md, style: .continuous)
                        .fill(ReaderTheme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.md, style: .continuous)
                        .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
                )
                .frame(minHeight: 260)

            HStack {
                let wordCount = bodyText.split(whereSeparator: { $0.isWhitespace || $0.isNewline }).count
                Text("\(wordCount.formatted()) \(wordCount == 1 ? "word" : "words") · \(effectiveLanguage.displayName)")
                    .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                    .foregroundStyle(ReaderTheme.inkSecondary)

                Spacer()

                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Save & Open") {
                    submit(autoPlay: false)
                }
                .disabled(!canSubmit)

                Button("Save & Read") {
                    submit(autoPlay: true)
                }
                .buttonStyle(.borderedProminent)
                .tint(ReaderTheme.primary)
                .disabled(!canSubmit)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(minWidth: 560, idealWidth: 620, minHeight: 420)
        .background(ReaderTheme.surfaceContainerLow)
    }

    private var languagePicker: some View {
        HStack(spacing: 2) {
            ForEach(TextLanguage.allCases) { lang in
                let isSelected = effectiveLanguage == lang
                Button {
                    manualLanguageOverride = lang
                } label: {
                    Text("\(lang.displayName) (\(lang.badgeText))")
                        .font(ReaderTheme.Typography.labelMedium)
                        .foregroundStyle(isSelected ? ReaderTheme.inkPrimary : ReaderTheme.inkSecondary)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(
                            RoundedRectangle(cornerRadius: ReaderTheme.Radius.sm, style: .continuous)
                                .fill(isSelected ? ReaderTheme.surfaceContainerLowest : Color.clear)
                        )
                        .fixedSize()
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

    private func submit(autoPlay: Bool) {
        let trimmed = bodyText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        onCreate(title, trimmed, effectiveLanguage, autoPlay)
        dismiss()
    }
}
