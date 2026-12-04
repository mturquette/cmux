import AppKit
import PDFKit

/// What the Print command prints for the focused pane (BACKLOG 20, roadmap item 7).
enum PanePrintTarget: Equatable {
    /// The PDF shown in a file preview, through PDFKit's print operation.
    case pdfPreview
    /// A Markdown viewer, through a light copy of its page (``MarkdownPrintCopy``).
    case markdown
}

/// Decides what the Print command does for a pane. It works from ``Subject``, a description
/// of the pane that tests can build without a window.
enum PanePrintRouter {
    /// The parts of a pane that decide whether it can print.
    enum Subject: Equatable {
        case markdown
        /// A file preview; `printablePDF` is true when its PDF is loaded and unlocked.
        case filePreview(mode: FilePreviewMode, isFileUnavailable: Bool, printablePDF: Bool)
        /// Terminals, browsers and every other pane.
        case other
    }

    /// The print target for a pane, or `nil` when the pane cannot print (R3, R10).
    static func target(for subject: Subject?) -> PanePrintTarget? {
        switch subject {
        case .filePreview(mode: .pdf, isFileUnavailable: false, printablePDF: true):
            return .pdfPreview
        case .filePreview, .markdown, .other, nil:
            return nil
        }
    }

    /// Describes a live pane for ``target(for:)``.
    @MainActor
    static func subject(for panel: (any Panel)?) -> Subject? {
        guard let panel else { return nil }
        if panel is MarkdownPanel { return .markdown }
        if let preview = panel as? FilePreviewPanel {
            return .filePreview(
                mode: preview.previewMode,
                isFileUnavailable: preview.isFileUnavailable,
                printablePDF: preview.nativeViewSessions.pdf.printableDocument != nil
            )
        }
        return .other
    }
}

/// Builds the print operations the Print command runs.
@MainActor
enum PanePrinter {
    /// The print operation for a PDF, its paper starting at the first page's size as shown
    /// (R9). Pages print with the rotation the preview gave them, since the preview rotates
    /// the loaded document's pages.
    static func pdfOperation(for document: PDFDocument, printInfo: NSPrintInfo) -> NSPrintOperation? {
        guard document.pageCount > 0, !document.isLocked else { return nil }
        if let first = document.page(at: 0) {
            var size = first.bounds(for: .mediaBox).size
            if first.rotation % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
            if size.width > 0, size.height > 0 { printInfo.paperSize = size }
        }
        // No auto-rotation: each page prints the way the preview shows it.
        return document.printOperation(for: printInfo, scalingMode: .pageScaleToFit, autoRotate: false)
    }
}
