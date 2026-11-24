import CmuxCommandPalette
import Foundation

extension ContentView {
    static let commandPaletteTmuxMirrorDetachCommandId = "palette.tmuxMirror.detach"

    /// Palette context key: the selected workspace mirrors a tmux session.
    static let commandPaletteWorkspaceIsTmuxMirrorKey = CommandPaletteContextKeys(
        rawValue: "workspace.isTmuxMirror"
    )

    static func commandPaletteTmuxMirrorCommandContributions() -> [CommandPaletteCommandContribution] {
        [
            CommandPaletteCommandContribution(
                commandId: commandPaletteTmuxMirrorDetachCommandId,
                title: { _ in
                    String(localized: "command.tmuxMirror.detach.title", defaultValue: "Detach tmux Session")
                },
                subtitle: { _ in
                    String(localized: "command.tmuxMirror.detach.subtitle", defaultValue: "Workspace")
                },
                keywords: ["tmux", "mirror", "detach", "session", "close", "keep running"],
                when: { $0.bool(commandPaletteWorkspaceIsTmuxMirrorKey) }
            ),
        ]
    }

    /// The palette's Detach runs the same controller path as the workspace context menu and
    /// `cmux tmux-mirror detach`.
    func registerTmuxMirrorCommandHandlers(_ registry: inout CommandPaletteHandlerRegistry) {
        registry.register(commandId: Self.commandPaletteTmuxMirrorDetachCommandId) {
            guard let workspaceId = tabManager.selectedWorkspace?.id else { return }
            AppDelegate.shared?.remoteTmuxController.detachMirror(workspaceId: workspaceId)
        }
    }
}
