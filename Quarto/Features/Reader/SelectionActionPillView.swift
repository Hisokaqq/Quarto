import SwiftUI

/// Compact elevated micro-selection pill rendered above dragged PDF text selections
/// or explicitly inspected Clean Text sentences (`Bookmark | Add note | Start here | Copy`).
struct SelectionActionPillView: View {
    let isAlreadyBookmarked: Bool
    let onBookmark: () -> Void
    let onAddNote: () -> Void
    let onStartHere: () -> Void
    let onCopy: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            pillButton(
                icon: isAlreadyBookmarked ? "bookmark.fill" : "bookmark",
                title: isAlreadyBookmarked ? "Bookmarked" : "Bookmark",
                foreground: ReaderTheme.bookmarkAccent,
                hoverFill: ReaderTheme.badgeQuickBackground,
                action: onBookmark
            )

            divider

            pillButton(
                icon: "square.and.pencil",
                title: "Add note",
                foreground: ReaderTheme.inkPrimary,
                hoverFill: ReaderTheme.surfaceContainerHigh,
                action: onAddNote
            )

            divider

            pillButton(
                icon: "play.fill",
                title: "Start here",
                foreground: ReaderTheme.primaryHighlight,
                hoverFill: ReaderTheme.badgeTextBackground,
                action: onStartHere
            )

            divider

            pillButton(
                icon: "doc.on.doc",
                title: "Copy",
                foreground: ReaderTheme.inkPrimary,
                hoverFill: ReaderTheme.surfaceContainerHigh,
                action: onCopy
            )
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            Capsule()
                .fill(ReaderTheme.surfaceContainerLowest.opacity(0.96))
                .shadow(color: ReaderTheme.inkPrimary.opacity(0.16), radius: 14, y: 6)
        )
        .overlay(
            Capsule()
                .strokeBorder(ReaderTheme.outline.opacity(0.6), lineWidth: 1)
        )
        .fixedSize()
    }

    private var divider: some View {
        Rectangle()
            .fill(ReaderTheme.outlineVariant)
            .frame(width: 1, height: 14)
            .padding(.horizontal, 1)
    }

    private func pillButton(
        icon: String,
        title: String,
        foreground: Color,
        hoverFill: Color,
        action: @escaping () -> Void
    ) -> some View {
        SelectionPillButton(
            icon: icon,
            title: title,
            foreground: foreground,
            hoverFill: hoverFill,
            action: action
        )
    }
}

private struct SelectionPillButton: View {
    let icon: String
    let title: String
    let foreground: Color
    let hoverFill: Color
    let action: () -> Void

    @State private var isHovering: Bool = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: icon)
                    .font(.system(size: 11, weight: .medium))
                Text(title)
                    .font(ReaderTheme.Typography.labelMedium)
            }
            .foregroundStyle(foreground)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(isHovering ? hoverFill : Color.clear)
            )
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.1)) {
                isHovering = hovering
            }
        }
    }
}

/// Compact editorial note editor sheet for adding or editing a personal note on a bookmark.
struct BookmarkNoteEditorSheet: View {
    @Environment(\.dismiss) private var dismiss

    let quoteText: String
    let locationLabel: String
    @State private var draftNote: String
    let onSave: (String) -> Void

    init(quoteText: String, locationLabel: String, initialNote: String, onSave: @escaping (String) -> Void) {
        self.quoteText = quoteText
        self.locationLabel = locationLabel
        _draftNote = State(initialValue: initialNote)
        self.onSave = onSave
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 8) {
                Image(systemName: "bookmark.fill")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(ReaderTheme.bookmarkAccent)
                Text("Bookmark Note")
                    .font(ReaderTheme.Typography.titleSmall)
                    .foregroundStyle(ReaderTheme.inkPrimary)
                Spacer()
                Text(locationLabel)
                    .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                    .foregroundStyle(ReaderTheme.inkSecondary)
            }

            Text("“\(quoteText)”")
                .font(.system(size: 13, weight: .regular, design: .serif))
                .foregroundStyle(ReaderTheme.inkCalmed)
                .lineLimit(3)
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .fill(ReaderTheme.bookmarkCardFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .strokeBorder(ReaderTheme.bookmarkCardBorder, lineWidth: 1)
                )

            TextEditor(text: $draftNote)
                .font(ReaderTheme.Typography.bodyMedium)
                .foregroundStyle(ReaderTheme.inkPrimary)
                .scrollContentBackground(.hidden)
                .padding(8)
                .frame(height: 92)
                .background(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .fill(ReaderTheme.surfaceContainerLowest)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
                )

            HStack {
                Spacer()
                Button("Cancel") {
                    dismiss()
                }
                .keyboardShortcut(.cancelAction)

                Button("Save Note") {
                    onSave(draftNote.trimmingCharacters(in: .whitespacesAndNewlines))
                    dismiss()
                }
                .buttonStyle(.borderedProminent)
                .tint(ReaderTheme.primary)
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(18)
        .frame(width: 420)
        .background(ReaderTheme.surfaceContainerLow)
    }
}
