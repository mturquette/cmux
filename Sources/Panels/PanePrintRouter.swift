import AppKit
import PDFKit

/// What the Print command prints for the focused pane (BACKLOG 20, roadmap item 7).
enum PanePrintTarget: Equatable {
    /// The PDF shown in a file preview, through PDFKit's print operation.
    case pdfPreview
    /// A Markdown viewer, through a light copy of its page (``MarkdownPrintCopy``).
    case markdown
    /// A browser pane, through WebKit's print with the site's own print layout (Q-X1 a).
    case browser
}

/// Decides what the Print command does for a pane. It works from ``Subject``, a description
/// of the pane that tests can build without a window.
enum PanePrintRouter {
    /// The parts of a pane that decide whether it can print.
    enum Subject: Equatable {
        case markdown
        /// A browser pane; a PDF shown in it prints through the same operation.
        case browser
        /// A file preview; `printablePDF` is true when its PDF is loaded and unlocked.
        case filePreview(mode: FilePreviewMode, isFileUnavailable: Bool, printablePDF: Bool)
        /// Terminals and every other pane.
        case other
    }

    /// The print target for a pane, or `nil` when the pane cannot print (R3, R10).
    static func target(for subject: Subject?) -> PanePrintTarget? {
        switch subject {
        case .filePreview(mode: .pdf, isFileUnavailable: false, printablePDF: true):
            return .pdfPreview
        case .markdown:
            return .markdown
        case .browser:
            return .browser
        case .filePreview, .other, nil:
            return nil
        }
    }

    /// Describes a live pane for ``target(for:)``.
    @MainActor
    static func subject(for panel: (any Panel)?) -> Subject? {
        guard let panel else { return nil }
        if panel is MarkdownPanel { return .markdown }
        if panel is BrowserPanel { return .browser }
        if let preview = panel as? FilePreviewPanel {
            return .filePreview(
                mode: preview.previewMode,
                // The menu reads this often, so it trusts the file watcher; printing itself checks
                // that the file is still there (R10, review F121 and F128).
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
        // A PDF that forbids printing is refused, as Preview refuses it (review F122).
        guard document.pageCount > 0, !document.isLocked, document.allowsPrinting else { return nil }
        if let first = document.page(at: 0) {
            var size = first.bounds(for: .mediaBox).size
            if first.rotation % 180 != 0 { size = CGSize(width: size.height, height: size.width) }
            if size.width > 0, size.height > 0 { printInfo.paperSize = size }
        }
        // No auto-rotation: each page prints the way the preview shows it.
        return document.printOperation(for: printInfo, scalingMode: .pageScaleToFit, autoRotate: false)
    }
}

/// Tells SwiftUI that the focused pane's ability to print may have changed, so the File menu's
/// "Print…" item is redrawn enabled or greyed out (R3, review F120). The menu reads
/// ``AppDelegate/canPrintFocusedPane(in:)``, which SwiftUI does not observe by itself.
@MainActor
final class PanePrintAvailability: ObservableObject {
    static let shared = PanePrintAvailability()

    /// Posted when a pane's printable content changes, such as a PDF finishing loading.
    static let contentDidChange = Notification.Name("cmux.panePrintContentDidChange")

    /// Bumped on every event that can change the answer; the menu reads it to subscribe.
    @Published private(set) var revision = 0

    /// Asks the File menu to read the Print item's state again.
    func refresh() {
        revision &+= 1
    }

    private var observers: [NSObjectProtocol] = []

    private init() {
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            .tabManagerFocusHistoryRevisionDidChange,
            .ghosttyDidFocusSurface,
            Self.contentDidChange,
        ]
        for name in names {
            observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // Bump on the next main-actor turn: the notifications arrive while the focus or
                // document change is still being applied, and the menu must read the settled state.
                Task { @MainActor in self?.refresh() }
            })
        }
    }
}
