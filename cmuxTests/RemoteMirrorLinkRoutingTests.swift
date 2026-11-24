import AppKit
import Bonsplit
import CmuxRemoteSession
import Foundation
import Testing
import protocol CmuxWorkspaces.FileOpening

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Which panes send a clicked file link to the remote fetch, and with which
/// connection and directory (R1 to R4, R9).
@MainActor
@Suite(.serialized) struct RemoteMirrorLinkRoutingTests {
    private struct Mirrored {
        let manager: TabManager
        let workspace: Workspace
        let mirror: RemoteTmuxSessionMirror
        let connection: RemoteTmuxControlConnection
        let host: RemoteTmuxHost
        let paneSurfaceID: UUID

        @MainActor func tearDown() {
            mirror.detachObserver()
            workspace.teardownAllPanels()
        }
    }

    private func mirrored(_ host: RemoteTmuxHost) throws -> Mirrored {
        let manager = TabManager()
        let workspace = manager.addWorkspace(select: false, autoWelcomeIfNeeded: false)
        workspace.isRemoteTmuxMirror = true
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
            host: host, paneSurfaceID: paneSurfaceID
        )
    }

    @Test(arguments: [RemoteTmuxTransportKind.ssh, .et])
    func aRemoteMirrorPaneHasTheMirrorsConnectionAsItsSource(transport: RemoteTmuxTransportKind) throws {
        let host = RemoteTmuxHost(destination: "owner@petit", port: 2222, identityFile: "/k", transport: transport)
        let m = try mirrored(host)
        defer { m.tearDown() }

        let source = try #require(m.workspace.remoteTmuxMirrorFileSource(surfaceID: m.paneSurfaceID))
        #expect(source.destination == "owner@petit")
        #expect(source.hostName == "petit")
        #expect(source.port == 2222)
        #expect(source.identityFile == "/k")
        #expect(source.controlPath == host.controlSocketPath)
        #expect(source.connectionHash == host.connectionHash)
        // A mirror that has not reached control mode yet is still connecting.
        #expect(source.connectionState == .connecting)
        #expect(source.refusal == .mirrorNotConnected(host: "petit"))
    }

    @Test func aLocalMirrorPaneHasNoRemoteSource() throws {
        let m = try mirrored(RemoteTmuxHost(
            destination: "local", transport: .local, serverSocketPath: "/tmp/tmux-501/default"
        ))
        defer { m.tearDown() }

        #expect(m.workspace.remoteTmuxMirrorFileSource(surfaceID: m.paneSurfaceID) == nil)
    }

    // Review F45: a mirror workspace is never saved for session restore, so a remote copy
    // never comes back as an ordinary, editable file.
    @Test func aMirrorWorkspaceIsNotRestoredWithItsRemoteCopies() throws {
        let m = try mirrored(RemoteTmuxHost(destination: "owner@petit"))
        defer { m.tearDown() }

        #expect(!m.workspace.isRestorableInSessionSnapshot)
    }

    @Test func anOrdinaryTerminalHasNoRemoteSource() throws {
        let workspace = Workspace()
        defer { workspace.teardownAllPanels() }
        let panelID = try #require(workspace.focusedPanelId)

        #expect(workspace.remoteTmuxMirrorFileSource(surfaceID: panelID) == nil)
    }

    // R2: the directory is the pane's own, as tmux reports it, and never a folder on
    // this Mac when tmux has not reported one.
    @Test func thePaneDirectoryComesFromTmuxOnly() throws {
        let m = try mirrored(RemoteTmuxHost(destination: "owner@petit"))
        defer { m.tearDown() }
        m.workspace.currentDirectory = "/Users/local/somewhere"

        #expect(m.workspace.remoteTmuxMirrorPaneDirectory(surfaceID: m.paneSurfaceID) == nil)

        let location = try #require(m.workspace.remoteTmuxControlPane(surfaceID: m.paneSurfaceID))
        let windowMirror = try #require(location.windowMirror)
        windowMirror.updatePaneCwd(paneId: 7, path: "/home/owner/project")
        #expect(m.workspace.remoteTmuxMirrorPaneDirectory(surfaceID: m.paneSurfaceID) == "/home/owner/project")
    }

    // R1, R9: a click on a file link in a remote mirror pane is taken by the remote
    // route and never opens anything on this Mac.
    @Test(arguments: ["notes.md", "/Users/owner/notes.md", "file:///Users/owner/notes.md"])
    func aRemoteMirrorPanesFileLinkIsTakenByTheRemoteRoute(link: String) throws {
        let m = try mirrored(RemoteTmuxHost(destination: "owner@petit"))
        defer { m.tearDown() }
        let opener = RecordingFileOpener()
        var external: [URL] = []
        let workspace = m.workspace
        let coordinator = TerminalLinkOpenCoordinator(
            defaults: Self.defaults(),
            containerResolver: { _, _ in workspace },
            externalOpen: { url in external.append(url); return true },
            fileOpen: opener,
            deferOperation: { operation in operation() }
        )

        let handled = coordinator.open(TerminalLinkOpenRequest(
            rawValue: link,
            sourceWorkspaceId: workspace.id,
            sourcePanelId: m.paneSurfaceID,
            workingDirectory: nil
        ))

        #expect(handled)
        #expect(external.isEmpty)
        #expect(opener.opened.isEmpty)
    }

    private static func defaults() -> UserDefaults {
        let suite = "remote-mirror-link-routing-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @MainActor
    final class RecordingFileOpener: FileOpening {
        private(set) var opened: [URL] = []
        func open(_ url: URL) { opened.append(url) }
    }
}
