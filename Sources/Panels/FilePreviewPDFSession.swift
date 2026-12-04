import AppKit
import PDFKit

@MainActor
final class FilePreviewPDFSession {
    private let viewSession = PanelOwnedNativeViewSession(
        makeView: { FilePreviewPDFContainerView(frame: .zero) },
        closeView: { $0.close() }
    )

    deinit {
        // AppKit teardown is performed explicitly by close() on the main actor.
    }

    func view(
        panel: FilePreviewPanel,
        revision: Int,
        isVisibleInUI: Bool,
        backgroundColor: NSColor,
        drawsBackground: Bool
    ) -> FilePreviewPDFContainerView {
        viewSession.view {
            configure(
                $0,
                panel: panel,
                revision: revision,
                isVisibleInUI: isVisibleInUI,
                backgroundColor: backgroundColor,
                drawsBackground: drawsBackground
            )
        }
    }

    func update(
        _ view: FilePreviewPDFContainerView,
        panel: FilePreviewPanel,
        revision: Int,
        isVisibleInUI: Bool,
        backgroundColor: NSColor,
        drawsBackground: Bool
    ) {
        viewSession.update(view) {
            configure(
                $0,
                panel: panel,
                revision: revision,
                isVisibleInUI: isVisibleInUI,
                backgroundColor: backgroundColor,
                drawsBackground: drawsBackground
            )
        }
    }

    #if DEBUG
    /// The PDF view on screen, for the toolbar live check (BACKLOG 34).
    var debugContainerView: FilePreviewPDFContainerView? { viewSession.currentView }
    #endif

    /// The PDF on screen, when it is loaded and unlocked (BACKLOG 20, R10).
    var printableDocument: PDFDocument? {
        viewSession.currentView?.printableDocument
    }

    func close() {
        viewSession.close()
    }

    private func configure(
        _ view: FilePreviewPDFContainerView,
        panel: FilePreviewPanel,
        revision: Int,
        isVisibleInUI: Bool,
        backgroundColor: NSColor,
        drawsBackground: Bool
    ) {
        view.isHidden = !isVisibleInUI
        view.setBackgroundAppearance(backgroundColor: backgroundColor, drawsBackground: drawsBackground)
        view.setPanel(panel)
        view.setURL(panel.fileURL, revision: revision)
    }
}
