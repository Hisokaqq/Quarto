import SwiftUI

/// Docked Apple Vision OCR status banner rendered cleanly below the top toolbar (never floating
/// over PDF page text). Displays:
/// - State (a): Scanned-PDF prompt (`Auto EN/DE` language menu, `Scan Page`, `Scan All`)
/// - State (b): Live progress strip (`Scanning p. 3 / 44 · 7%` + `Cancel`)
/// - State (b2): Subtle split-text heuristic tip (`Text layer looks split` + `Re-read Page with OCR` + `Dismiss`)
struct PDFOCRBannerView: View {
    let isRunningOCR: Bool
    let ocrCompletedPages: Int
    let ocrTotalPages: Int
    let ocrCurrentPageNumber: Int
    let showsScannedBanner: Bool
    let showsSplitTextTip: Bool
    let currentPDFPageNumber: Int
    @Binding var languageOption: OCRLanguageOption
    let onScanCurrentPage: () -> Void
    let onScanAllPages: () -> Void
    let onCancelScan: () -> Void
    let onDismissSplitTip: () -> Void

    private var progressFraction: Double {
        guard ocrTotalPages > 0 else { return 0 }
        return max(0, min(1, Double(ocrCompletedPages) / Double(ocrTotalPages)))
    }

    private var progressPercentage: Int {
        Int((progressFraction * 100).rounded())
    }

    var body: some View {
        if isRunningOCR || showsScannedBanner || showsSplitTextTip {
            VStack(spacing: 0) {
                if isRunningOCR {
                    progressStrip
                } else if showsScannedBanner {
                    scannedPDFBanner
                } else if showsSplitTextTip {
                    splitTextTipBanner
                }

                Rectangle()
                    .fill(ReaderTheme.outlineVariant)
                    .frame(height: 1)
            }
            .background(ReaderTheme.surfaceContainerLowest)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private var scannedPDFBanner: some View {
        HStack(spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: "doc.text.viewfinder")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(ReaderTheme.badgeOCRText)

                Text("Scanned PDF detected — Apple Vision OCR runs offline on this Mac.")
                    .font(ReaderTheme.Typography.bodyMedium)
                    .foregroundStyle(ReaderTheme.inkPrimary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            HStack(spacing: 8) {
                Menu {
                    ForEach(OCRLanguageOption.allCases) { option in
                        Button {
                            languageOption = option
                        } label: {
                            HStack {
                                Text(option.menuLabel)
                                if languageOption == option {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(languageOption.shortBadgeLabel)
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
                .help("Vision OCR recognition language")

                Button(action: onScanCurrentPage) {
                    Text("Scan Page")
                        .font(ReaderTheme.Typography.labelMedium)
                        .foregroundStyle(ReaderTheme.inkPrimary)
                        .padding(.horizontal, 12)
                        .frame(height: 28)
                        .background(Capsule().fill(ReaderTheme.surfaceContainerLow))
                        .overlay(Capsule().strokeBorder(ReaderTheme.outline, lineWidth: 1))
                }
                .buttonStyle(.plain)
                .fixedSize()

                Button(action: onScanAllPages) {
                    Text("Scan All")
                        .font(ReaderTheme.Typography.labelMedium)
                        .foregroundStyle(ReaderTheme.onPrimary)
                        .padding(.horizontal, 13)
                        .frame(height: 28)
                        .background(Capsule().fill(ReaderTheme.primary))
                }
                .buttonStyle(.plain)
                .fixedSize()
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    private var progressStrip: some View {
        HStack(spacing: 12) {
            Image(systemName: "doc.text.viewfinder")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(ReaderTheme.badgeOCRText)

            Text("Apple Vision OCR")
                .font(ReaderTheme.Typography.labelMedium)
                .foregroundStyle(ReaderTheme.inkPrimary)
                .fixedSize()

            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(ReaderTheme.track)
                    Capsule()
                        .fill(ReaderTheme.badgeOCRText)
                        .frame(width: max(6, proxy.size.width * progressFraction))
                }
            }
            .frame(maxWidth: 260)
            .frame(height: 6)

            Text("Scanning p. \(max(1, ocrCurrentPageNumber)) / \(max(1, ocrTotalPages)) · \(progressPercentage)%")
                .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                .foregroundStyle(ReaderTheme.inkCalmed)
                .fixedSize()

            Spacer(minLength: 8)

            Button(action: onCancelScan) {
                Text("Cancel")
                    .font(ReaderTheme.Typography.labelMedium)
                    .foregroundStyle(ReaderTheme.inkPrimary)
                    .padding(.horizontal, 11)
                    .frame(height: 26)
                    .background(Capsule().fill(ReaderTheme.surfaceContainerLow))
                    .overlay(Capsule().strokeBorder(ReaderTheme.outline, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    private var splitTextTipBanner: some View {
        HStack(spacing: 10) {
            HStack(spacing: 6) {
                Image(systemName: "sparkles")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(ReaderTheme.badgeOCRText)
                Text("Text layer looks split on p. \(currentPDFPageNumber)")
                    .font(ReaderTheme.Typography.labelMedium)
                    .foregroundStyle(ReaderTheme.badgeOCRText)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Capsule().fill(ReaderTheme.badgeOCRBackground))

            Text("Re-reading with Apple Vision OCR can restore clean sentences.")
                .font(ReaderTheme.Typography.labelMedium)
                .foregroundStyle(ReaderTheme.inkSecondary)
                .lineLimit(1)
                .truncationMode(.tail)

            Spacer(minLength: 8)

            Button(action: onScanCurrentPage) {
                Text("Re-read Page with OCR")
                    .font(ReaderTheme.Typography.labelMedium)
                    .foregroundStyle(ReaderTheme.inkPrimary)
                    .padding(.horizontal, 11)
                    .frame(height: 26)
                    .background(Capsule().fill(ReaderTheme.surfaceContainerLow))
                    .overlay(Capsule().strokeBorder(ReaderTheme.outline, lineWidth: 1))
            }
            .buttonStyle(.plain)
            .fixedSize()

            Button(action: onDismissSplitTip) {
                Text("Dismiss")
                    .font(ReaderTheme.Typography.labelMedium)
                    .foregroundStyle(ReaderTheme.inkSecondary)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
            }
            .buttonStyle(.plain)
            .fixedSize()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 7)
    }
}

/// State (c): Toolbar `OCR ▾` popover matching Stitch Screen 12 for switching between
/// `Vision OCR` and `Original PDF` layers, choosing OCR recognition language, and
/// scanning/re-reading pages on-device.
struct PDFOCRPopoverView: View {
    @Binding var layerSource: OCRTextLayerSource
    @Binding var languageOption: OCRLanguageOption
    let recognizedPageCount: Int
    let totalPageCount: Int
    let currentPDFPageNumber: Int
    let isCurrentPageRecognized: Bool
    let isRunningOCR: Bool
    let onScanCurrentPage: () -> Void
    let onScanAllPages: () -> Void
    let onCancelScan: () -> Void
    let onClearCachedOCR: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            // LAYER SOURCE (Vision OCR | Original PDF)
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("LAYER SOURCE")
                        .font(ReaderTheme.Typography.labelSmall)
                        .tracking(0.8)
                        .foregroundStyle(ReaderTheme.inkSecondary)
                    Spacer()
                    if recognizedPageCount > 0 {
                        Text("\(recognizedPageCount) / \(max(1, totalPageCount)) pp")
                            .font(ReaderTheme.Typography.labelMedium.monospacedDigit())
                            .foregroundStyle(ReaderTheme.badgeOCRText)
                    }
                }

                HStack(spacing: 2) {
                    ForEach(OCRTextLayerSource.allCases) { source in
                        let isSelected = layerSource == source
                        let isDisabled = (source == .visionOCR && recognizedPageCount == 0)
                        Button {
                            layerSource = source
                        } label: {
                            Text(source.rawValue)
                                .font(ReaderTheme.Typography.labelMedium)
                                .foregroundStyle(
                                    isDisabled
                                        ? ReaderTheme.inkTertiary
                                        : (isSelected ? ReaderTheme.inkPrimary : ReaderTheme.inkCalmed)
                                )
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.sm, style: .continuous)
                                        .fill(isSelected ? ReaderTheme.surfaceContainerLowest : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                        .disabled(isDisabled)
                    }
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .fill(ReaderTheme.surfaceContainerHigh)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
                )
            }

            // OCR LANGUAGE (Auto | EN | DE)
            VStack(alignment: .leading, spacing: 6) {
                Text("OCR LANGUAGE")
                    .font(ReaderTheme.Typography.labelSmall)
                    .tracking(0.8)
                    .foregroundStyle(ReaderTheme.inkSecondary)

                HStack(spacing: 2) {
                    ForEach(OCRLanguageOption.allCases) { option in
                        let isSelected = languageOption == option
                        Button {
                            languageOption = option
                        } label: {
                            Text(option.rawValue)
                                .font(ReaderTheme.Typography.labelMedium)
                                .foregroundStyle(isSelected ? ReaderTheme.inkPrimary : ReaderTheme.inkCalmed)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 5)
                                .background(
                                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.sm, style: .continuous)
                                        .fill(isSelected ? ReaderTheme.surfaceContainerLowest : Color.clear)
                                )
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(2)
                .background(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .fill(ReaderTheme.surfaceContainerHigh)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: ReaderTheme.Radius.standard, style: .continuous)
                        .strokeBorder(ReaderTheme.outlineVariant, lineWidth: 1)
                )
            }

            // Actions
            VStack(spacing: 8) {
                if isRunningOCR {
                    Button(action: onCancelScan) {
                        HStack(spacing: 6) {
                            Image(systemName: "xmark.circle")
                                .font(.system(size: 13, weight: .medium))
                            Text("Cancel Vision OCR Scan")
                                .font(ReaderTheme.Typography.labelMedium)
                        }
                        .foregroundStyle(ReaderTheme.badgePDFText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(ReaderTheme.badgePDFBackground))
                    }
                    .buttonStyle(.plain)
                } else {
                    Button(action: onScanCurrentPage) {
                        HStack(spacing: 6) {
                            Image(systemName: isCurrentPageRecognized ? "arrow.clockwise" : "doc.text.viewfinder")
                                .font(.system(size: 12, weight: .medium))
                            Text(isCurrentPageRecognized
                                ? "Re-read p. \(currentPDFPageNumber) with Vision OCR"
                                : "Scan p. \(currentPDFPageNumber) with Vision OCR")
                                .font(ReaderTheme.Typography.labelMedium)
                        }
                        .foregroundStyle(ReaderTheme.inkPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(ReaderTheme.surfaceContainerLow))
                        .overlay(Capsule().strokeBorder(ReaderTheme.outline, lineWidth: 1))
                    }
                    .buttonStyle(.plain)

                    Button(action: onScanAllPages) {
                        HStack(spacing: 6) {
                            Image(systemName: "doc.viewfinder")
                                .font(.system(size: 12, weight: .medium))
                            Text(recognizedPageCount >= totalPageCount && totalPageCount > 0
                                ? "Re-scan All \(totalPageCount) Pages"
                                : "Scan All \(max(1, totalPageCount)) Pages Offline")
                                .font(ReaderTheme.Typography.labelMedium)
                        }
                        .foregroundStyle(ReaderTheme.onPrimary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(ReaderTheme.primary))
                    }
                    .buttonStyle(.plain)
                }

                if recognizedPageCount > 0 && !isRunningOCR {
                    Button(action: onClearCachedOCR) {
                        Text("Clear Cached OCR")
                            .font(ReaderTheme.Typography.labelMedium)
                            .foregroundStyle(ReaderTheme.inkSecondary)
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                }
            }
        }
        .padding(16)
        .frame(width: 280)
        .background(ReaderTheme.surfaceContainerLowest)
    }
}
