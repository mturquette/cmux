import AppKit
import SwiftUI

struct FilePreviewPDFZoomChromeView: View {
    /// The buttons after the zoom and rotate groups, in the order shown.
    enum TrailingButton: Equatable {
        case refresh
        case share
        case open
    }

    let chromeStyleVariant: FilePreviewPDFChromeStyleVariant
    let fileURL: URL?
    let zoomOut: () -> Void
    let actualSize: () -> Void
    let zoomIn: () -> Void
    let zoomToFit: () -> Void
    let rotateLeft: () -> Void
    let rotateRight: () -> Void
    let refresh: () -> Void
    let share: (NSView, FilePreviewPDFShareActivation) -> Void
    /// How much of the row fits in the pane (BACKLOG 34).
    var fit: FilePreviewPDFToolbarFit = .full
    /// Pops up the More menu with what the row hides.
    var showMoreMenu: () -> Void = {}

    /// The trailing buttons a toolbar shows for a PDF with or without a file on disk. The
    /// control-group style always shows Refresh; the others show nothing without a file. The
    /// open button gives "Open in <app>", "Open With" and "Reveal in Finder", as the header of
    /// other previews does; the PDF preview hides that header (BACKLOG 20).
    static func trailingButtons(
        variant: FilePreviewPDFChromeStyleVariant,
        fileURL: URL?
    ) -> [TrailingButton] {
        guard fileURL != nil else {
            return variant == .systemControlGroup ? [.refresh] : []
        }
        return [.refresh, .share, .open]
    }

    var body: some View {
        let allTrailing = Self.trailingButtons(variant: chromeStyleVariant, fileURL: fileURL)
        let trailing = fit.rowTrailingButtons(allTrailing)
        let showsMore = fit.showsMoreButton(trailingCount: allTrailing.count)
        if chromeStyleVariant == .systemControlGroup {
            ControlGroup {
                zoomButtons(includeDividers: false)
                if fit.showsRotateGroup {
                    secondaryButtons(includeDividers: false)
                }
                ForEach(trailing, id: \.self) { button in
                    trailingButton(button)
                }
                if showsMore {
                    moreButton
                }
            } label: {
                Label(
                    String(localized: "filePreview.pdf.zoomControls", defaultValue: "Zoom Controls"),
                    systemImage: "magnifyingglass"
                )
            }
            .controlSize(.regular)
        } else {
            HStack(spacing: 10) {
                HStack(spacing: 0) {
                    zoomButtons(includeDividers: true)
                }
                .frame(height: chromeStyleVariant == .liquidGlass ? 40 : 36)
                .modifier(FilePreviewPDFChromeStyleModifier(variant: chromeStyleVariant))

                if fit.showsRotateGroup {
                    HStack(spacing: 0) {
                        secondaryButtons(includeDividers: true)
                    }
                    .frame(height: chromeStyleVariant == .liquidGlass ? 40 : 36)
                    .modifier(FilePreviewPDFChromeStyleModifier(variant: chromeStyleVariant))
                }

                ForEach(trailing, id: \.self) { button in
                    HStack(spacing: 0) {
                        trailingButton(button)
                    }
                    .frame(width: 40, height: 40)
                    .modifier(FilePreviewPDFStandaloneChromeStyleModifier(variant: chromeStyleVariant))
                }

                if showsMore {
                    HStack(spacing: 0) {
                        moreButton
                    }
                    .frame(width: 40, height: 40)
                    .modifier(FilePreviewPDFStandaloneChromeStyleModifier(variant: chromeStyleVariant))
                }
            }
        }
    }

    /// Opens the More menu with the buttons the row has no room for (BACKLOG 34).
    private var moreButton: some View {
        chromeButton(
            systemName: "ellipsis.circle",
            label: String(localized: "browser.moreActions", defaultValue: "More Actions"),
            action: showMoreMenu
        )
    }

    @ViewBuilder
    private func trailingButton(_ button: TrailingButton) -> some View {
        switch button {
        case .refresh:
            refreshButton
        case .share:
            shareButton
        case .open:
            if let fileURL {
                FileExternalOpenMenu(fileURL: fileURL, style: .chrome)
            }
        }
    }

    private var refreshButton: some View {
        chromeButton(
            systemName: "arrow.clockwise",
            label: String(localized: "filePreview.refresh", defaultValue: "Refresh"),
            action: refresh
        )
    }

    private var shareButton: some View {
        FilePreviewPDFShareButton(
            label: String(localized: "filePreview.share", defaultValue: "Share"),
            action: share
        )
        .frame(width: 40, height: 40)
    }

    @ViewBuilder
    private func zoomButtons(includeDividers: Bool) -> some View {
        chromeButton(
            systemName: "minus.magnifyingglass",
            label: String(localized: "filePreview.pdf.zoomOut", defaultValue: "Zoom Out"),
            action: zoomOut
        )
        if includeDividers {
            chromeDivider
        }
        chromeButton(
            systemName: "1.magnifyingglass",
            label: String(localized: "filePreview.pdf.actualSize", defaultValue: "Actual Size"),
            action: actualSize
        )
        if includeDividers {
            chromeDivider
        }
        chromeButton(
            systemName: "plus.magnifyingglass",
            label: String(localized: "filePreview.pdf.zoomIn", defaultValue: "Zoom In"),
            action: zoomIn
        )
    }

    @ViewBuilder
    private func secondaryButtons(includeDividers: Bool) -> some View {
        chromeButton(
            systemName: "arrow.up.left.and.arrow.down.right",
            label: String(localized: "filePreview.pdf.zoomToFit", defaultValue: "Zoom to Fit"),
            action: zoomToFit
        )
        if includeDividers {
            chromeDivider
        }
        chromeButton(
            systemName: "rotate.left",
            label: String(localized: "filePreview.pdf.rotateLeft", defaultValue: "Rotate Left"),
            action: rotateLeft
        )
        if includeDividers {
            chromeDivider
        }
        chromeButton(
            systemName: "rotate.right",
            label: String(localized: "filePreview.pdf.rotateRight", defaultValue: "Rotate Right"),
            action: rotateRight
        )
    }

    @ViewBuilder
    private func chromeButton(
        systemName: String,
        label: String,
        action: @escaping () -> Void
    ) -> some View {
        if chromeStyleVariant == .liquidGlass {
            FilePreviewChromeIconButton(systemName: systemName, label: label, action: action)
        } else {
            Button(action: action) {
                Image(systemName: systemName)
                    .cmuxFont(size: 16, weight: .regular)
                    .frame(width: 38, height: 36)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(label)
            .help(label)
        }
    }

    private var chromeDivider: some View {
        Divider()
            .frame(width: 1, height: 20)
            .overlay(
                chromeStyleVariant == .liquidGlass
                    ? Color.white.opacity(0.18)
                    : Color.clear
            )
    }
}
