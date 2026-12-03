#if DEBUG
import CmuxRemoteSession
import Foundation

extension TerminalController {
    /// `debug.tmux.status_line` (DEBUG only): every mirror workspace's tmux status line as the
    /// sidebar row and the custom-sidebar data carry it, so the live checks for BACKLOG 3 and 10
    /// assert what cmux will draw. Answers `workspaces`: `[{title, session, windowId, left,
    /// right, leftRuns, rightRuns, windowSurfaces, customSidebarSession, customSidebarStatusLeft,
    /// customSidebarStatusRight}]`, where each run is `{text, fg?, bg?, bold}` and
    /// `windowSurfaces` maps each tmux window id to the surface id of its tab.
    nonisolated func v2DebugTmuxStatusLine(id: Any?) -> String {
        v2VmCall(id: id, timeoutSeconds: 15) {
            let json = await Self.tmuxStatusLineJSON()
            guard let data = json.data(using: .utf8),
                  let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
            else { return ["workspaces": []] }
            return object
        }
    }

    @MainActor
    private static func tmuxStatusLineJSON() -> String {
        guard let app = AppDelegate.shared else { return "{\"workspaces\":[]}" }
        var managers = app.mainWindowContexts.values.map(\.tabManager)
        if let current = app.tabManager, !managers.contains(where: { $0 === current }) {
            managers.append(current)
        }
        var rows: [[String: Any]] = []
        for manager in managers {
            for (index, workspace) in manager.tabs.enumerated() {
                guard let mirror = workspace.remoteTmuxSessionMirror else { continue }
                let line = workspace.tmuxStatusLine
                var windowSurfaces: [String: String] = [:]
                // The surface id `surface.focus` accepts for a window tab, as the custom sidebar exposes it.
                for panelId in workspace.panels.keys {
                    if let windowId = mirror.windowId(forPanel: panelId),
                       let surfaceId = workspace.activeRemoteTmuxControlSurfaceProjection(
                           containerPanelID: panelId
                       )?.surfaceID {
                        windowSurfaces[String(windowId)] = surfaceId.uuidString
                    }
                }
                let custom = workspace.customSidebarWorkspaceSnapshot(
                    index: index, selectedId: nil, unreadCount: 0
                ).tmux
                rows.append([
                    "title": workspace.title,
                    "session": mirror.sessionName,
                    "windowId": workspace.tmuxStatusLineWindowId ?? -1,
                    "windowSurfaces": windowSurfaces,
                    "left": line?.left.plainText ?? "",
                    "right": line?.right.plainText ?? "",
                    "leftRuns": runs(line?.left),
                    "rightRuns": runs(line?.right),
                    "customSidebarSession": custom?.session ?? "",
                    "customSidebarStatusLeft": custom?.statusLeft ?? "",
                    "customSidebarStatusRight": custom?.statusRight ?? "",
                ])
            }
        }
        let data = (try? JSONSerialization.data(withJSONObject: ["workspaces": rows])) ?? Data()
        return String(data: data, encoding: .utf8) ?? "{\"workspaces\":[]}"
    }

    @MainActor
    private static func runs(_ text: TmuxStyledText?) -> [[String: Any]] {
        (text?.runs ?? []).map { run in
            var value: [String: Any] = ["text": run.text, "bold": run.bold]
            if let fg = run.foreground { value["fg"] = hex(fg) }
            if let bg = run.background { value["bg"] = hex(bg) }
            return value
        }
    }

    @MainActor
    private static func hex(_ color: TmuxStyledText.Color) -> String {
        let (r, g, b): (Int, Int, Int)
        switch color {
        case let .rgb(red, green, blue): (r, g, b) = (Int(red), Int(green), Int(blue))
        case let .palette(index): (r, g, b) = SidebarTmuxStatusLineRenderer.paletteRGB(index)
        }
        return String(format: "#%02x%02x%02x", r, g, b)
    }
}
#endif
