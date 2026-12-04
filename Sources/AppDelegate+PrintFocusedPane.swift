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
        guard let resolved = focusedPanePrintTarget(in: window ?? NSApp.keyWindow) else { return false }
        // One print sheet per window: a second request while one is open does nothing (A3).
        guard url != nil || resolved.window.attachedSheet == nil else { return true }
        let printInfo = (NSPrintInfo.shared.copy() as? NSPrintInfo) ?? NSPrintInfo()
        if let url {
            printInfo.jobDisposition = .save
            printInfo.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = url
        }
        switch resolved.target {
        case .pdfPreview:
            guard let preview = resolved.panel as? FilePreviewPanel,
                  let document = preview.nativeViewSessions.pdf.printableDocument,
                  let operation = PanePrinter.pdfOperation(for: document, printInfo: printInfo)
            else { return false }
            PanePrinter.run(operation, in: resolved.window, showingPanel: url == nil, completion: completion)
        }
        return true
    }
}

extension PanePrinter {
    /// Runs `operation` as a sheet on `window`, or without any panel when `showingPanel` is
    /// false, and reports whether it printed.
    static func run(
        _ operation: NSPrintOperation,
        in window: NSWindow,
        showingPanel: Bool,
        completion: @escaping @MainActor (Bool) -> Void
    ) {
        operation.showsPrintPanel = showingPanel
        operation.showsProgressPanel = showingPanel
        guard showingPanel else {
            completion(operation.run())
            return
        }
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
        if let contextInfo {
            Unmanaged<PanePrintSheetDelegate>.fromOpaque(contextInfo).release()
        }
        MainActor.assumeIsolated { completion(success) }
    }
}
