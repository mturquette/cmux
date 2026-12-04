#if DEBUG
import CmuxRemoteSession
import CmuxSidebar
import CmuxSwiftRender
import Foundation

extension TerminalController {
    /// `debug.tmux.status_line` (DEBUG only): every mirror workspace's tmux status line as the
    /// sidebar row and the custom-sidebar data carry it, so the live checks for BACKLOG 3 and 10
    /// assert what cmux will draw. Answers `workspaces`: `[{title, session, windowId, left,
    /// right, leftRuns, rightRuns, windowSurfaces, customSidebarSession, customSidebarStatusLeft,
    /// customSidebarStatusRight, markdownPanelPaths, markdownTabsBesideWindowTabs}]`, where each run is `{text, fg?, bg?, bold}` and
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
                // What a custom sidebar file actually receives: the builder's output.
                let value = CustomSidebarDataContextBuilder().workspaceValue(
                    workspace.customSidebarWorkspaceSnapshot(index: index, selectedId: nil, unreadCount: 0)
                )
                let fields = object(value)
                let tmux = fields["tmux"].map(object) ?? [:]
                let tabSurfaces: [String] = {
                    guard case let .array(tabs)? = fields["tabs"] else { return [] }
                    return tabs.map { string(object($0)["surfaceId"]) }
                }()
                rows.append([
                    "title": workspace.title,
                    "workspaceId": workspace.id.uuidString,
                    "selected": manager.selectedTabId == workspace.id,
                    "session": mirror.sessionName,
                    "windowId": workspace.tmuxStatusLineWindowId ?? -1,
                    "windowSurfaces": windowSurfaces,
                    "markdownPanelPaths": workspace.panels.values.compactMap { ($0 as? MarkdownPanel)?.filePath }.sorted(),
                    "markdownTabsBesideWindowTabs": Self.markdownTabsBesideWindowTabs(workspace: workspace, mirror: mirror),
                    "left": line?.left.plainText ?? "",
                    "right": line?.right.plainText ?? "",
                    "leftRuns": runs(line?.left),
                    "rightRuns": runs(line?.right),
                    "customSidebarSession": string(tmux["session"]),
                    "customSidebarStatusLeft": string(tmux["statusLeft"]),
                    "customSidebarStatusRight": string(tmux["statusRight"]),
                    "customSidebarTabSurfaces": tabSurfaces,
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
            if let fg = run.foreground { value["fg"] = fg.hexString }
            if let bg = run.background { value["bg"] = bg.hexString }
            return value
        }
    }

    private static func object(_ value: SwiftValue) -> [String: SwiftValue] {
        if case let .object(fields) = value { return fields }
        return [:]
    }

    private static func string(_ value: SwiftValue?) -> String {
        if case let .string(text)? = value { return text }
        return ""
    }
}
#endif

#if DEBUG
extension TerminalController {
    /// The titles of the Markdown viewer tabs in the panes that hold the mirror's window tabs:
    /// where a `cmux markdown open` from a mirror pane must put the viewer (BACKLOG 9a, 9b).
    @MainActor
    static func markdownTabsBesideWindowTabs(workspace: Workspace, mirror: RemoteTmuxSessionMirror) -> [String] {
        let windowPanes = Set(mirror.panelIdByWindow.values.compactMap { workspace.paneId(forPanelId: $0) })
        return windowPanes.flatMap { pane in
            workspace.bonsplitController.tabs(inPane: pane)
                .filter { tab in workspace.panelIdFromSurfaceId(tab.id).map { workspace.panels[$0] is MarkdownPanel } ?? false }
                .map(\.title)
        }.sorted()
    }
}
#endif
