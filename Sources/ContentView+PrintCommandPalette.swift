import AppKit
import CmuxCommandPalette
import Foundation

/// The Command Palette's "Print…" entry (BACKLOG 20, roadmap item 7).
extension ContentView {
    static let commandPalettePrintCommandID = "palette.printFocusedPane"

    /// Palette context key: the focused pane can print now (R3).
    static let commandPalettePanelCanPrintKey = CommandPaletteContextKeys(rawValue: "panel.canPrint")

    /// The entry, listed only while the focused pane can print.
    static func commandPalettePrintContribution() -> CommandPaletteCommandContribution {
        CommandPaletteCommandContribution(
            commandId: commandPalettePrintCommandID,
            title: { _ in String(localized: "command.printFocusedPane.title", defaultValue: "Print…") },
            subtitle: { _ in String(localized: "command.printFocusedPane.subtitle", defaultValue: "Pane") },
            keywords: ["print", "printer", "paper", "pdf"],
            when: { $0.bool(commandPalettePanelCanPrintKey) }
        )
    }

    /// Runs the shared Print command for this window once the palette has closed.
    func registerPrintCommandPaletteHandler(_ registry: inout CommandPaletteHandlerRegistry) {
        registry.register(commandId: Self.commandPalettePrintCommandID) {
            // Run on the next main-actor turn, so the palette dismisses before the print sheet
            // attaches to the window.
            Task { @MainActor in
                guard let appDelegate = AppDelegate.shared,
                      appDelegate.printFocusedPane(in: appDelegate.mainWindow(for: windowId))
                else {
                    NSSound.beep()
                    return
                }
            }
        }
    }
}
