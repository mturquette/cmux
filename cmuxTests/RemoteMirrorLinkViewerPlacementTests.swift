import Bonsplit
import CmuxRemoteSession
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Where the viewer for a fetched remote file lands in a mirror workspace (R1): as a
/// tab beside the mirror's window tabs, with no new split and no tmux pane.
///
/// This depends on the mirror viewer placement fix (BACKLOG 9b, `tl/j-mirror-viewer`),
/// which is in `tl/dogfood` but not on this branch's base. It runs from
/// `check-remote-link-dogfood.sh` against a scratch merge of this branch into dogfood.
@MainActor
@Suite(.serialized) struct RemoteMirrorLinkViewerPlacementTests {
    final class Fetcher: RemoteTmuxMirrorFileFetching, @unchecked Sendable {
        // Safety: immutable after init.
        let body: Data
        init(body: Data) { self.body = body }
        func homeDirectory(of source: RemoteTmuxMirrorFileSource) async throws -> String { "/home/owner" }
        func fetch(_ request: RemoteTmuxMirrorFileFetchRequest) async throws -> RemoteTmuxMirrorFetchedFile {
            try body.write(to: request.destination)
            return RemoteTmuxMirrorFetchedFile(remotePath: request.candidates[0], byteCount: Int64(body.count))
        }
    }

    @Test func aFetchedMarkdownFileOpensAsATabBesideTheWindowTabs() async throws {
        let manager = TabManager()
        let workspace = manager.addWorkspace(select: false, autoWelcomeIfNeeded: false)
        workspace.isRemoteTmuxMirror = true
        let host = RemoteTmuxHost(destination: "owner@petit")
        let connection = RemoteTmuxControlConnection(host: host, sessionName: "work")
        let layout = RemoteTmuxLayoutNode(width: 80, height: 24, x: 0, y: 0, content: .pane(7))
        connection.windowsByID[1] = RemoteTmuxWindow(id: 1, width: 80, height: 24, layout: layout)
        connection.windowOrder = [1]
        connection.publishedWindowIdByPane = [7: 1]
        let mirror = RemoteTmuxSessionMirror(
            host: host, sessionName: "work", connection: connection, tabManager: manager, workspace: workspace
        )
        defer {
            mirror.detachObserver()
            workspace.teardownAllPanels()
        }
        let paneSurfaceID = try #require(mirror.controlSurfaceIdByPane[7])
        let windowTabPane = try #require(workspace.bonsplitController.allPaneIds.first)
        let panesBefore = workspace.bonsplitController.allPaneIds.count
        let cache = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-remote-link-placement-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: cache) }
        let source = RemoteTmuxMirrorFileSource(
            hostName: "petit", destination: "owner@petit", port: nil, identityFile: nil,
            controlPath: host.controlSocketPath, connectionHash: host.connectionHash, connectionState: .connected
        )
        var reported: [Error] = []
        let opener = RemoteTmuxMirrorFileOpener(
            fetcher: Fetcher(body: Data("# Notes\n".utf8)),
            cacheDirectory: cache,
            defaults: .standard,
            sourceLookup: { _, _ in source },
            directoryLookup: { _, _ in "/home/owner" },
            present: RemoteTmuxMirrorFileOpener.presentInCmux,
            report: { error, _ in reported.append(error) },
            requiresSelectedWorkspace: false
        )

        #expect(opener.open(workspace: workspace, surfaceID: paneSurfaceID, tokens: ["notes.md"]))
        await opener.waitUntilIdle()

        #expect(reported.isEmpty)
        let viewer = try #require(workspace.panels.values.compactMap { $0 as? MarkdownPanel }.first)
        #expect(viewer.remoteCopy?.remotePath == "/home/owner/notes.md")
        #expect(workspace.paneId(forPanelId: viewer.id) == windowTabPane)
        #expect(workspace.bonsplitController.allPaneIds.count == panesBefore)
    }
}
