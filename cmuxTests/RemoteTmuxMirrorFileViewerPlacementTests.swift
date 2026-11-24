import Bonsplit
import CmuxRemoteSession
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Opening a file viewer (Markdown or file preview) from a tmux mirror pane: by Command-click,
/// `cmux markdown open`, or a file dropped on the edge of the pane.
///
/// A mirror workspace refuses every local split and sends tmux a `split-window` instead, so the
/// viewer's split used to leave a new tmux pane with a bare shell behind and show no viewer. The
/// viewer now opens as a tab beside the mirror's window tabs, a programmatic split never reaches
/// tmux, and dragging the window tabs into a new order still reaches tmux with a viewer tab open.
@MainActor
@Suite(.serialized) struct RemoteTmuxMirrorFileViewerPlacementTests {
    @MainActor private struct Mirrored {
        let manager: TabManager
        let workspace: Workspace
        let mirror: RemoteTmuxSessionMirror
        let connection: RemoteTmuxControlConnection
        let writer: RemoteTmuxControlPipeWriter
        let pipe: Pipe
        let controllerKey: String

        func paneSurfaceID(_ pane: Int) throws -> UUID {
            try #require(mirror.controlSurfaceIdByPane[pane])
        }

        func windowPanelID(_ window: Int) throws -> UUID {
            try #require(mirror.panelIdByWindow[window])
        }

        /// Commands the connection has sent and is waiting on.
        var pendingCommandCount: Int { connection.pendingCommandKindsForTesting.count }

        func tearDown() {
            AppDelegate.shared?.remoteTmuxController.sessionMirrors[controllerKey] = nil
            mirror.detachObserver()
            workspace.teardownAllPanels()
            connection.stop()
            writer.close()
            try? pipe.fileHandleForReading.close()
        }
    }

    /// A mirror of session "work" over a connected control stream, with one tmux window per
    /// entry in `windows` (window id to its single pane id). The app's controller knows the
    /// mirror, so a split the workspace routes to tmux is really sent.
    private func mirrored(windows: [(window: Int, pane: Int)] = [(1, 7)]) throws -> Mirrored {
        let appDelegate = try #require(AppDelegate.shared)
        let manager = TabManager()
        let workspace = manager.addWorkspace(select: false, autoWelcomeIfNeeded: false)
        workspace.isRemoteTmuxMirror = true
        let host = RemoteTmuxHost(destination: "user@viewer-\(UUID().uuidString).test")
        let connection = RemoteTmuxControlConnection(host: host, sessionName: "work")
        let pipe = Pipe()
        let writer = RemoteTmuxControlPipeWriter(
            handle: pipe.fileHandleForWriting, label: "mirror-file-viewer-test",
            maxPendingBytes: 1 << 16, onFailure: {}
        )
        connection.installStdinWriterForTesting(writer)
        connection.handleMessageForTesting(.enter)
        for commandNumber in 0...2 { // the handshake, the window list, the window-order subscription
            connection.handleMessageForTesting(.commandResult(commandNumber: commandNumber, lines: [], isError: false))
        }
        for (window, pane) in windows {
            let layout = RemoteTmuxLayoutNode(width: 80, height: 24, x: 0, y: 0, content: .pane(pane))
            connection.windowsByID[window] = RemoteTmuxWindow(id: window, width: 80, height: 24, layout: layout)
            connection.publishedWindowIdByPane[pane] = window
        }
        connection.windowOrder = windows.map(\.window)
        let mirror = RemoteTmuxSessionMirror(
            host: host, sessionName: "work", connection: connection, tabManager: manager, workspace: workspace
        )
        let key = RemoteTmuxController.connectionKey(host: host, sessionName: "work")
        appDelegate.remoteTmuxController.sessionMirrors[key] = mirror
        return Mirrored(
            manager: manager, workspace: workspace, mirror: mirror, connection: connection,
            writer: writer, pipe: pipe, controllerKey: key
        )
    }

    private func markdownFile() throws -> String {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-viewer-\(UUID().uuidString).md")
        try "# Notes\n".write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }

    private func textFile() throws -> String {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-viewer-\(UUID().uuidString).txt")
        try "notes\n".write(to: url, atomically: true, encoding: .utf8)
        return url.path
    }

    // MARK: - Command-click

    @Test func aMarkdownLinkFromAMirrorPaneOpensAsATabBesideTheWindowTabs() throws {
        let mirrored = try mirrored()
        defer { mirrored.tearDown() }
        let workspace = mirrored.workspace
        let windowTabPane = try #require(workspace.bonsplitController.allPaneIds.first)
        let panesBefore = workspace.bonsplitController.allPaneIds.count
        let path = try markdownFile()
        defer { try? FileManager.default.removeItem(atPath: path) }

        let viewer = workspace.openOrFocusMarkdownSplit(from: try mirrored.paneSurfaceID(7), filePath: path)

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

        let preview = workspace.openOrFocusFilePreviewSplit(from: try mirrored.paneSurfaceID(7), filePath: path)

        let opened = try #require(preview)
        #expect(workspace.paneId(forPanelId: opened.id) == windowTabPane)
        #expect(workspace.bonsplitController.allPaneIds.count == panesBefore)
    }

    // MARK: - `cmux markdown open` and file drops (review F17)

    // `markdown.open` calls `newMarkdownSplit` with a direction and font size of its own.
    @Test func markdownOpenInAMirrorWorkspaceOpensATabWithTheRequestedFontSize() throws {
        let mirrored = try mirrored()
        defer { mirrored.tearDown() }
        let workspace = mirrored.workspace
        let windowTabPane = try #require(workspace.bonsplitController.allPaneIds.first)
        let panesBefore = workspace.bonsplitController.allPaneIds.count
        let commandsBefore = mirrored.pendingCommandCount
        let path = try markdownFile()
        defer { try? FileManager.default.removeItem(atPath: path) }

        let viewer = workspace.newMarkdownSplit(
            from: try mirrored.paneSurfaceID(7), orientation: .vertical, insertFirst: true,
            filePath: path, focus: false, fontSize: 21
        )

        let opened = try #require(viewer)
        #expect(workspace.paneId(forPanelId: opened.id) == windowTabPane)
        #expect(opened.fontSize == 21)
        #expect(workspace.bonsplitController.allPaneIds.count == panesBefore)
        #expect(mirrored.pendingCommandCount == commandsBefore)
    }

    @Test(arguments: [true, false])
    func aFileDroppedOnTheEdgeOfAMirrorPaneOpensAsATab(markdown: Bool) throws {
        let mirrored = try mirrored()
        defer { mirrored.tearDown() }
        let workspace = mirrored.workspace
        let windowTabPane = try #require(workspace.bonsplitController.allPaneIds.first)
        let panesBefore = workspace.bonsplitController.allPaneIds.count
        let commandsBefore = mirrored.pendingCommandCount
        let path = try markdown ? markdownFile() : textFile()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let panelsBefore = Set(workspace.panels.keys)

        let opened = workspace.handleFilePreviewDrop(
            entry: FilePreviewDragEntry(filePath: path, displayTitle: (path as NSString).lastPathComponent),
            destination: .split(targetPane: windowTabPane, orientation: .horizontal, insertFirst: false)
        )

        #expect(opened)
        let newPanels = Set(workspace.panels.keys).subtracting(panelsBefore)
        #expect(newPanels.count == 1)
        #expect(newPanels.allSatisfy { workspace.paneId(forPanelId: $0) == windowTabPane })
        #expect(workspace.bonsplitController.allPaneIds.count == panesBefore)
        #expect(mirrored.pendingCommandCount == commandsBefore)
    }

    // MARK: - Splits

    // A programmatic split from a real caller (a terminal split that carries a session's input,
    // as a session drop or an agent fork makes) is refused without a tmux split-window, so it
    // leaves no pane with a bare shell behind.
    @Test func aProgrammaticSplitInAMirrorWorkspaceNeverReachesTmux() throws {
        let mirrored = try mirrored()
        defer { mirrored.tearDown() }
        let workspace = mirrored.workspace
        let pane = try #require(workspace.bonsplitController.allPaneIds.first)
        let commandsBefore = mirrored.pendingCommandCount

        let panel = workspace.splitPaneWithNewTerminal(
            targetPane: pane, orientation: .horizontal, insertFirst: false,
            workingDirectory: nil, initialInput: "echo resumed\n"
        )

        #expect(panel == nil)
        #expect(workspace.bonsplitController.allPaneIds.count == 1)
        #expect(mirrored.pendingCommandCount == commandsBefore)
    }

    // The split button in a mirror workspace still becomes a tmux split-window.
    @Test func aUserSplitInAMirrorWorkspaceStillBecomesATmuxSplit() throws {
        let mirrored = try mirrored()
        defer { mirrored.tearDown() }
        let workspace = mirrored.workspace
        let pane = try #require(workspace.bonsplitController.allPaneIds.first)
        let commandsBefore = mirrored.pendingCommandCount

        let allowed = workspace.splitTabBar(workspace.bonsplitController, shouldSplitPane: pane, orientation: .horizontal)

        #expect(!allowed)
        #expect(mirrored.pendingCommandCount > commandsBefore)
    }

    // MARK: - HTML links (BACKLOG 14)

    private func htmlFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-viewer-\(UUID().uuidString).html")
        try "<h1>Preview</h1>\n".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private static func browserDefaults() -> UserDefaults {
        let suite = "mirror-html-link-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defaults.set(false, forKey: BrowserAvailabilitySettings.disabledKey)
        return defaults
    }

    // Command-click on a `file://` HTML link renders the page in a cmux browser tab beside the
    // window tabs, as it opens in a browser pane in a plain workspace, instead of falling back to
    // a text preview of the HTML source.
    @Test func anHTMLFileLinkFromAMirrorPaneOpensABrowserTabBesideTheWindowTabs() throws {
        let mirrored = try mirrored()
        defer { mirrored.tearDown() }
        let workspace = mirrored.workspace
        let windowTabPane = try #require(workspace.bonsplitController.allPaneIds.first)
        let panesBefore = workspace.bonsplitController.allPaneIds.count
        let commandsBefore = mirrored.pendingCommandCount
        let url = try htmlFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let panelsBefore = Set(workspace.panels.keys)

        let opened = TerminalHTMLFileBrowserAction(defaults: Self.browserDefaults()).open(
            fileURL: url, sourcePanelId: try mirrored.paneSurfaceID(7), container: workspace
        )

        #expect(opened)
        let newPanels = Set(workspace.panels.keys).subtracting(panelsBefore)
        #expect(newPanels.count == 1)
        let browser = try #require(newPanels.first.flatMap { workspace.panels[$0] as? BrowserPanel })
        #expect(workspace.paneId(forPanelId: browser.id) == windowTabPane)
        #expect(workspace.bonsplitController.allPaneIds.count == panesBefore)
        #expect(mirrored.pendingCommandCount == commandsBefore)
    }

    // MARK: - Closing a viewer tab (BACKLOG 15)

    // A plain workspace selects the closed tab's right-hand neighbour (or its left one at the end).
    // In a mirror, a local tab opened from a window tab hands the selection back to that window tab.
    @Test func closingAViewerTabReturnsToTheWindowTabItWasOpenedFrom() throws {
        let mirrored = try mirrored(windows: [(1, 7), (2, 8)])
        defer { mirrored.tearDown() }
        let workspace = mirrored.workspace
        let pane = try #require(workspace.bonsplitController.allPaneIds.first)
        let firstTab = try #require(workspace.surfaceIdFromPanelId(try mirrored.windowPanelID(1)))
        workspace.bonsplitController.selectTab(firstTab)
        let path = try markdownFile()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let viewer = try #require(workspace.openOrFocusMarkdownSplit(from: try mirrored.paneSurfaceID(7), filePath: path))
        let viewerTab = try #require(workspace.surfaceIdFromPanelId(viewer.id))
        try #require(workspace.bonsplitController.selectedTab(inPane: pane)?.id == viewerTab)

        #expect(workspace.closePanel(viewer.id, force: true))

        #expect(workspace.bonsplitController.selectedTab(inPane: pane)?.id == firstTab)
    }

    @Test func closingAViewerTabWhoseOriginIsGoneFallsBackToItsNeighbour() throws {
        let mirrored = try mirrored(windows: [(1, 7), (2, 8)])
        defer { mirrored.tearDown() }
        let workspace = mirrored.workspace
        let pane = try #require(workspace.bonsplitController.allPaneIds.first)
        let path = try markdownFile()
        let other = try markdownFile()
        defer {
            try? FileManager.default.removeItem(atPath: path)
            try? FileManager.default.removeItem(atPath: other)
        }
        let first = try #require(workspace.openOrFocusMarkdownSplit(from: try mirrored.paneSurfaceID(7), filePath: path))
        let second = try #require(workspace.openOrFocusMarkdownSplit(from: try mirrored.paneSurfaceID(7), filePath: other))
        // The second viewer was selected after the first; closing the first leaves it no origin.
        #expect(workspace.closePanel(first.id, force: true))
        let tabsBefore = workspace.bonsplitController.tabs(inPane: pane).map(\.id)
        let secondTab = try #require(workspace.surfaceIdFromPanelId(second.id))
        let index = try #require(tabsBefore.firstIndex(of: secondTab))
        let neighbour = index + 1 < tabsBefore.count ? tabsBefore[index + 1] : tabsBefore[index - 1]

        #expect(workspace.closePanel(second.id, force: true))

        #expect(workspace.bonsplitController.selectedTab(inPane: pane)?.id == neighbour)
    }

    // MARK: - Reordering window tabs with a viewer tab open (review F18)

    @Test func reorderingWindowTabsAroundAViewerTabReachesTmux() throws {
        let mirrored = try mirrored(windows: [(1, 7), (2, 8)])
        defer { mirrored.tearDown() }
        let workspace = mirrored.workspace
        let path = try markdownFile()
        defer { try? FileManager.default.removeItem(atPath: path) }
        let viewer = try #require(workspace.openOrFocusMarkdownSplit(from: try mirrored.paneSurfaceID(7), filePath: path))
        let first = try mirrored.windowPanelID(1)
        let second = try mirrored.windowPanelID(2)
        let controller = try #require(AppDelegate.shared).remoteTmuxController

        let accepted = controller.handleMirrorWindowsReordered(
            workspaceId: workspace.id, orderedPanelIds: [second, viewer.id, first]
        )

        #expect(accepted)
        #expect(mirrored.connection.windowOrder == [2, 1])
    }
}
