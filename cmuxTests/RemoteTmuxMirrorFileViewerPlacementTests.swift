import Bonsplit
import CmuxRemoteSession
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Opening a file viewer (Markdown or file preview) from a tmux mirror pane, by Command-click or
/// `cmux markdown open`.
///
/// A mirror workspace refuses every local split and sends tmux a `split-window` instead, so the
/// viewer's split used to leave a new tmux pane with a bare shell behind and show no viewer. The
/// viewer now opens as a tab beside the mirror's window tabs, where browser tabs already open,
/// and a programmatic split never reaches tmux.
@MainActor
@Suite(.serialized) struct RemoteTmuxMirrorFileViewerPlacementTests {
    private struct Mirrored {
        let manager: TabManager
        let workspace: Workspace
        let mirror: RemoteTmuxSessionMirror
        let connection: RemoteTmuxControlConnection
        let paneSurfaceID: UUID

        @MainActor func tearDown() {
            mirror.detachObserver()
            workspace.teardownAllPanels()
        }
    }

    private func mirrored() throws -> Mirrored {
        let manager = TabManager()
        let workspace = manager.addWorkspace(select: false, autoWelcomeIfNeeded: false)
        workspace.isRemoteTmuxMirror = true
        let host = RemoteTmuxHost(destination: "user@viewer.test")
        let connection = RemoteTmuxControlConnection(host: host, sessionName: "work")
        let layout = RemoteTmuxLayoutNode(width: 80, height: 24, x: 0, y: 0, content: .pane(7))
        connection.windowsByID[1] = RemoteTmuxWindow(id: 1, width: 80, height: 24, layout: layout)
        connection.windowOrder = [1]
        connection.publishedWindowIdByPane = [7: 1]
        let mirror = RemoteTmuxSessionMirror(
            host: host, sessionName: "work", connection: connection, tabManager: manager, workspace: workspace
        )
        let paneSurfaceID = try #require(mirror.controlSurfaceIdByPane[7])
        return Mirrored(
            manager: manager, workspace: workspace, mirror: mirror, connection: connection,
            paneSurfaceID: paneSurfaceID
        )
    }

    private func markdownFile() throws -> String {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-viewer-\(UUID().uuidString).md")
        try "# Notes\n".write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }

    @Test func aMarkdownLinkFromAMirrorPaneOpensAsATabBesideTheWindowTabs() throws {
        let mirrored = try mirrored()
        defer { mirrored.tearDown() }
        let workspace = mirrored.workspace
        let windowTabPane = try #require(workspace.bonsplitController.allPaneIds.first)
        let panesBefore = workspace.bonsplitController.allPaneIds.count
        let path = try markdownFile()
        defer { try? FileManager.default.removeItem(atPath: path) }

        let viewer = workspace.openOrFocusMarkdownSplit(from: mirrored.paneSurfaceID, filePath: path)

        let opened = try #require(viewer)
        #expect(workspace.paneId(forPanelId: opened.id) == windowTabPane)
        #expect(workspace.bonsplitController.allPaneIds.count == panesBefore)
    }

    @Test func aFilePreviewFromAMirrorPaneOpensAsATabBesideTheWindowTabs() throws {
        let mirrored = try mirrored()
        defer { mirrored.tearDown() }
        let workspace = mirrored.workspace
        let windowTabPane = try #require(workspace.bonsplitController.allPaneIds.first)
        let panesBefore = workspace.bonsplitController.allPaneIds.count
        let path = try markdownFile()
        defer { try? FileManager.default.removeItem(atPath: path) }

        let preview = workspace.openOrFocusFilePreviewSplit(from: mirrored.paneSurfaceID, filePath: path)

        let opened = try #require(preview)
        #expect(workspace.paneId(forPanelId: opened.id) == windowTabPane)
        #expect(workspace.bonsplitController.allPaneIds.count == panesBefore)
    }

    // A split that carries a non-terminal tab (here a Markdown viewer) is refused in a mirror
    // workspace without asking tmux for a split-window, so a failed open leaves no pane behind.
    @Test func aProgrammaticSplitInAMirrorWorkspaceNeverReachesTmux() throws {
        let mirrored = try mirrored()
        defer { mirrored.tearDown() }
        let workspace = mirrored.workspace
        let pane = try #require(workspace.bonsplitController.allPaneIds.first)
        var routed: [UUID] = []
        workspace.remoteTmuxTabSplitRoute = { panelId, _ in routed.append(panelId); return true }

        workspace.isProgrammaticSplit = true
        let allowed = workspace.splitTabBar(workspace.bonsplitController, shouldSplitPane: pane, orientation: .horizontal)
        workspace.isProgrammaticSplit = false

        #expect(!allowed)
        #expect(routed.isEmpty)
    }

    // The split button in a mirror workspace still becomes a tmux split-window.
    @Test func aUserSplitInAMirrorWorkspaceStillBecomesATmuxSplit() throws {
        let mirrored = try mirrored()
        defer { mirrored.tearDown() }
        let workspace = mirrored.workspace
        let pane = try #require(workspace.bonsplitController.allPaneIds.first)
        var routed: [UUID] = []
        workspace.remoteTmuxTabSplitRoute = { panelId, _ in routed.append(panelId); return true }

        let allowed = workspace.splitTabBar(workspace.bonsplitController, shouldSplitPane: pane, orientation: .horizontal)

        #expect(!allowed)
        #expect(routed.count == 1)
    }
}
