import AppKit
import PDFKit

/// The Print command: File menu, Command Palette and its shortcut (BACKLOG 20, roadmap item 7).
extension AppDelegate {
    /// The focused pane of a main window and what printing it means, or `nil` when the window
    /// is not a main window or its focused pane cannot print (R3).
    func focusedPanePrintTarget(
        in window: NSWindow?
    ) -> (window: NSWindow, panel: any Panel, target: PanePrintTarget)? {
        guard let window,
              let context = contextForMainWindow(window),
              let workspace = context.tabManager.selectedWorkspace,
              let panelId = workspace.focusedPanelId,
              let panel = workspace.panels[panelId],
              let target = PanePrintRouter.target(for: PanePrintRouter.subject(for: panel))
        else { return nil }
        return (window, panel, target)
    }

    /// The window the Print command acts on: the key window, which has nothing to print when
    /// it is not a main window, such as Settings (A7). When cmux is not the active app there is
    /// no key window, and the frontmost main window is used, so the File menu's state is
    /// already right when cmux comes to the front.
    func printCommandWindow() -> NSWindow? {
        if let key = NSApp.keyWindow { return contextForMainWindow(key) != nil ? key : nil }
        if let main = NSApp.mainWindow, contextForMainWindow(main) != nil { return main }
        return NSApp.orderedWindows.first { contextForMainWindow($0) != nil }
    }

    /// Whether the Print command can run now.
    func canPrintFocusedPane(in window: NSWindow? = nil) -> Bool {
        focusedPanePrintTarget(in: window ?? printCommandWindow()) != nil
    }

    /// Opens the print sheet for the focused pane of `window` (``printCommandWindow()`` by default).
    /// With `url`, it saves the printout there as a PDF without any dialog instead; the
    /// debug socket uses this for the live checks.
    ///
    /// - Parameter completion: Called once the printout is saved or the sheet closes, with
    ///   whether it printed. Not called when this returns false.
    /// - Returns: false when nothing can print there, so a shortcut goes on to the pane (R3).
    @discardableResult
    func printFocusedPane(
        in window: NSWindow? = nil,
        savingTo url: URL? = nil,
        completion: @escaping @MainActor (Bool) -> Void = { _ in }
    ) -> Bool {
        guard let resolved = focusedPanePrintTarget(in: window ?? printCommandWindow()) else { return false }
        // One print sheet per window: a second request while one is open does nothing (A3).
        guard url != nil || resolved.window.attachedSheet == nil else { return true }
        let printInfo = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        if let url {
            printInfo.jobDisposition = .save
            printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        }
        switch resolved.target {
        case .browser:
            // WebKit's own print, so the page's print stylesheet decides the layout (Q-X1 a).
            guard let browser = resolved.panel as? BrowserPanel else { return false }
            let webView = browser.webView
            let operation = webView.printOperation(with: printInfo)
            // WebKit prints a blank page unless the operation's view has the web view's size.
            operation.view?.frame = webView.bounds
            PanePrinter.run(operation, in: resolved.window, showingPanel: url == nil, completion: completion)
        case .pdfPreview:
            // The menu trusts the file watcher; the file is checked here, once (review F128).
            guard let preview = resolved.panel as? FilePreviewPanel,
                  FileManager.default.fileExists(atPath: preview.filePath),
                  let document = preview.nativeViewSessions.pdf.printableDocument,
                  let operation = PanePrinter.pdfOperation(for: document, printInfo: printInfo)
            else { return false }
            PanePrinter.run(operation, in: resolved.window, showingPanel: url == nil, completion: completion)
        case .markdown:
            guard let markdown = resolved.panel as? MarkdownPanel else { return false }
            let window = resolved.window
            // The copy renders for a moment before the sheet opens; a second request for the
            // same window meanwhile does nothing (A3).
            guard PanePrinter.beginPreparing(window) else { return true }
            let copy = MarkdownPrintCopy(
                markdown: markdown.content,
                filePath: markdown.filePath,
                viewerTheme: MarkdownViewerTheme.resolvedDefault(),
                fontSize: markdown.fontSize,
                fontFamily: markdown.fontFamily,
                pageWidth: printInfo.paperSize.width - printInfo.leftMargin - printInfo.rightMargin
            )
            Task { @MainActor in
                _ = await copy.waitUntilRendered()
                PanePrinter.endPreparing(window)
                let operation = copy.printOperation(printInfo: printInfo)
                PanePrinter.run(operation, in: window, showingPanel: url == nil) { printed in
                    copy.close()
                    completion(printed)
                }
            }
        }
        return true
    }
}

extension PanePrinter {
    /// Windows whose Markdown print copy is still rendering.
    private static var preparingWindows: Set<ObjectIdentifier> = []

    /// Marks `window` as preparing a printout; false when it already is.
    static func beginPreparing(_ window: NSWindow) -> Bool {
        preparingWindows.insert(ObjectIdentifier(window)).inserted
    }

    static func endPreparing(_ window: NSWindow) {
        preparingWindows.remove(ObjectIdentifier(window))
    }
}

extension PanePrinter {
    /// Runs `operation` for `window`, as a sheet or without any panel when `showingPanel` is
    /// false, and reports whether it printed.
    ///
    /// It always goes through `runModal(for:)`, which keeps the main run loop turning. A
    /// web view's printout needs the main thread while it lays out pages, so the blocking
    /// `run()` can hang there.
    static func run(
        _ operation: NSPrintOperation,
        in window: NSWindow,
        showingPanel: Bool,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        operation.showsPrintPanel = showingPanel
        operation.showsProgressPanel = showingPanel
        let delegate = PanePrintSheetDelegate(completion: completion)
        operation.runModal(
            for: window,
            delegate: delegate,
            didRun: #selector(PanePrintSheetDelegate.printOperationDidRun(_:success:contextInfo:)),
            contextInfo: Unmanaged.passRetained(delegate).toOpaque()
        )
    }
}

/// Receives the end of a print sheet. It keeps itself alive through `contextInfo` until then.
private final class PanePrintSheetDelegate: NSObject {
    private let completion: @MainActor (Bool) -> Void

    init(completion: @escaping @MainActor (Bool) -> Void) {
        self.completion = completion
    }

    @objc func printOperationDidRun(
        _ operation: NSPrintOperation,
        success: Bool,
        contextInfo: UnsafeMutableRawPointer?
    ) {
        // Copy the completion before the release below: that release can free this object.
        let completion = completion
        if let contextInfo {
            Unmanaged<PanePrintSheetDelegate>.fromOpaque(contextInfo).release()
        }
        // AppKit may call this off the main thread, and the completion closes the Markdown
        // copy, which must not happen inside the operation's own callback.
        Task { @MainActor in completion(success) }
    }
}
