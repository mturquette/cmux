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

    /// Whether the Print command can run for the key window now.
    func canPrintFocusedPane(in window: NSWindow? = nil) -> Bool {
        focusedPanePrintTarget(in: window ?? NSApp.keyWindow) != nil
    }

    /// Opens the print sheet for the focused pane of `window` (the key window by default).
    ///
    /// - Returns: false when nothing can print there, so a shortcut goes on to the pane (R3).
    @discardableResult
    func printFocusedPane(in window: NSWindow? = nil) -> Bool {
        guard let resolved = focusedPanePrintTarget(in: window ?? NSApp.keyWindow) else { return false }
        // One print sheet per window: a second request while one is open does nothing (A3).
        guard resolved.window.attachedSheet == nil else { return true }
        let printInfo = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        switch resolved.target {
        case .pdfPreview:
            guard let preview = resolved.panel as? FilePreviewPanel,
                  let document = preview.nativeViewSessions.pdf.printableDocument,
                  let operation = PanePrinter.pdfOperation(for: document, printInfo: printInfo)
            else { return false }
            operation.showsPrintPanel = true
            operation.showsProgressPanel = true
            operation.runModal(for: resolved.window, delegate: nil, didRun: nil, contextInfo: nil)
        }
        return true
    }
}
