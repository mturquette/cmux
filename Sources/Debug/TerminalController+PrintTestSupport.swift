#if DEBUG
import AppKit
import Foundation

/// Debug socket methods for the printing live checks (BACKLOG 20, roadmap item 7).
extension TerminalController {
    /// `debug.print.state`: `{canPrint, target, openPrintCopies}` for the focused pane of the main
    /// window. The first two are the answer the File menu's "Print…" item uses (R3); the last
    /// counts Markdown print copies not yet released (A9). `menuItemEnabled` is the File menu's
    /// real item, as drawn (review F120).
    nonisolated func v2DebugPrintState(id: Any?) -> String {
        v2VmCall(id: id, timeoutSeconds: 10) {
            var state = await MainActor.run { () -> [String: Any] in
                guard let app = AppDelegate.shared else {
                    return ["canPrint": false, "target": NSNull(), "openPrintCopies": MarkdownPrintCopy.openCount]
                }
                let window = Self.debugPrintWindow(app)
                let resolved = app.focusedPanePrintTarget(in: window)
                return [
                    "canPrint": resolved != nil,
                    "target": resolved.map { String(describing: $0.target) } ?? NSNull(),
                    "openPrintCopies": MarkdownPrintCopy.openCount,
                    "menuItemEnabled": Self.printMenuItemEnabled() as Any? ?? NSNull(),
                    "printItemCount": Self.printMenuItems().count,
                    "appIsActive": NSApp.isActive,
                    "paletteItemEnabled": Self.menuItemEnabled(titled: String(localized: "menu.file.commandPalette", defaultValue: "Command Palette…")) as Any? ?? NSNull(),
                ]
            }
            // Diagnosis only: the same item after the menu was asked to redraw, to tell a missed
            // update apart from a wrong item or a wrong answer.
            await MainActor.run { PanePrintAvailability.shared.refresh() }
            try? await Task.sleep(for: .milliseconds(300))
            let enabledAfterRefresh = await MainActor.run { Self.printMenuItemEnabled() }
            state["menuItemEnabledAfterRefresh"] = enabledAfterRefresh as Any? ?? NSNull()
            return state
        }
    }

    /// `debug.print.to_pdf {path}`: prints the focused pane to a PDF file at `path`, without a
    /// dialog, and answers `{printed}` once the file is written.
    nonisolated func v2DebugPrintToPDF(id: Any?, params: [String: Any]) -> String {
        guard let path = params["path"] as? String, path.hasPrefix("/") else {
            return v2Error(id: id, code: "invalid_params", message: "path must be an absolute file path")
        }
        return v2VmCall(id: id, timeoutSeconds: 60) {
            let printed: Bool = await withCheckedContinuation { continuation in
                Task { @MainActor in
                    guard let app = AppDelegate.shared else { return continuation.resume(returning: false) }
                    let started = app.printFocusedPane(
                        in: Self.debugPrintWindow(app),
                        savingTo: URL(fileURLWithPath: path)
                    ) { continuation.resume(returning: $0) }
                    if !started { continuation.resume(returning: false) }
                }
            }
            return ["printed": printed]
        }
    }

    /// `debug.pdf.toolbar {sidebar?}`: the focused PDF preview's toolbar as laid out now
    /// (BACKLOG 34): `{found, contentWidth, fit, sidebarButtonMaxX, toolbarMinX, toolbarMaxX}`.
    /// `sidebar` shows or hides the thumbnail sidebar first.
    nonisolated func v2DebugPDFToolbar(id: Any?, params: [String: Any]) -> String {
        let sidebar = params["sidebar"] as? Bool
        return v2VmCall(id: id, timeoutSeconds: 10) {
            await MainActor.run { () -> [String: Any] in
                guard let app = AppDelegate.shared,
                      let resolved = app.focusedPanePrintTarget(in: Self.debugPrintWindow(app)),
                      let preview = resolved.panel as? FilePreviewPanel,
                      let view = preview.nativeViewSessions.pdf.debugContainerView
                else { return ["found": false] }
                if let sidebar { view.debugSetSidebarVisible(sidebar) }
                view.layoutSubtreeIfNeeded()
                var state = view.debugToolbarState()
                state["found"] = true
                return state
            }
        }
    }

    /// Whether the File menu's "Print…" item is enabled as the menu would draw it now. The
    /// menu rebuilds and validates its items when it opens, so this does that first.
    @MainActor
    private static func printMenuItemEnabled() -> Bool? {
        guard let item = printMenuItem() else { return nil }
        if let menu = item.menu {
            // What opening the menu does: its delegate (SwiftUI) rebuilds the items, then AppKit
            // validates them.
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
        }
        return item.isEnabled
    }

    /// The File menu's "Print…" item, found by its title.
    @MainActor
    private static func printMenuItem() -> NSMenuItem? {
        printMenuItems().first
    }

    /// Whether the first main-menu item with `title` is enabled after the menu validates it.
    @MainActor
    private static func menuItemEnabled(titled title: String) -> Bool? {
        func search(_ menu: NSMenu?) -> NSMenuItem? {
            for item in menu?.items ?? [] {
                if item.title == title { return item }
                if let found = search(item.submenu) { return found }
            }
            return nil
        }
        guard let item = search(NSApp.mainMenu) else { return nil }
        if let menu = item.menu {
            // What opening the menu does: its delegate (SwiftUI) rebuilds the items, then AppKit
            // validates them.
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
        }
        return item.isEnabled
    }

    /// Every main-menu item titled "Print…"; there should be exactly one.
    @MainActor
    private static func printMenuItems() -> [NSMenuItem] {
        let title = String(localized: "menu.file.print", defaultValue: "Print…")
        func search(_ menu: NSMenu?) -> [NSMenuItem] {
            (menu?.items ?? []).flatMap { item in
                (item.title == title ? [item] : []) + search(item.submenu)
            }
        }
        return search(NSApp.mainMenu)
    }

    /// The window the File menu acts on (``AppDelegate/printCommandWindow()``).
    @MainActor
    private static func debugPrintWindow(_ app: AppDelegate) -> NSWindow? {
        app.printCommandWindow()
    }
}
#endif
