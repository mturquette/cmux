import CmuxRemoteSession
import Foundation
import Testing

/// What a `@cmux_request` does in a mirror workspace (BACKLOG 9a, MDOPEN-PLAN.md step 2;
/// R1 to R3, R10; A6, A10).
@MainActor
@Suite struct RemoteTmuxPaneRequestRouterTests {
    private let tab = UUID()
    private let surface = UUID()

    private final class Calls {
        var local: [(path: String, tab: UUID, focus: Bool, fontSize: Double?)] = []
        var remote: [(path: String, surface: UUID, focus: Bool)] = []
    }

    private func router(
        host: RemoteTmuxPaneRequestRouter.Host,
        calls: Calls,
        knownPane: Int = 7,
        localError: String? = nil,
        remoteTakes: Bool = true
    ) -> RemoteTmuxPaneRequestRouter {
        let tab = tab, surface = surface
        return RemoteTmuxPaneRequestRouter(
            host: host,
            tabForPane: { $0 == knownPane ? tab : nil },
            surfaceForPane: { $0 == knownPane ? surface : nil },
            openLocal: { path, tab, focus, fontSize in
                calls.local.append((path, tab, focus, fontSize))
                return localError
            },
            openRemote: { path, surface, focus in
                calls.remote.append((path, surface, focus))
                return remoteTakes
            }
        )
    }

    private let request = RemoteTmuxPaneRequest(id: "r1", verb: .markdownOpen, path: "/notes/plan.md", focus: true, fontSize: 15)

    /// R1: a local mirror opens the file on this Mac beside the pane's window tab.
    @Test func aLocalMirrorOpensTheFileBesideTheWindowTab() {
        let calls = Calls()
        let reply = router(host: .thisMac, calls: calls).handle(paneId: 7, request: request)
        #expect(reply.id == "r1")
        #expect(reply.ok)
        #expect(reply.message.contains("/notes/plan.md"))
        #expect(calls.local.count == 1)
        #expect(calls.local.first?.path == "/notes/plan.md")
        #expect(calls.local.first?.tab == tab)
        #expect(calls.local.first?.focus == true)
        #expect(calls.local.first?.fontSize == 15)
        #expect(calls.remote.isEmpty)
    }

    @Test func aLocalOpenFailureIsReported() {
        let calls = Calls()
        let reply = router(host: .thisMac, calls: calls, localError: "No such file: /notes/plan.md")
            .handle(paneId: 7, request: request)
        #expect(!reply.ok)
        #expect(reply.message == "No such file: /notes/plan.md")
    }

    /// R2 and A10: an ssh mirror fetches the remote file for the pane's own surface and never
    /// opens a file on this Mac, even one at the same path.
    @Test func aRemoteMirrorFetchesAndNeverOpensALocalFile() {
        let calls = Calls()
        let reply = router(host: .remote(name: "petit"), calls: calls).handle(paneId: 7, request: request)
        #expect(reply.ok)
        #expect(reply.message.contains("petit:/notes/plan.md"))
        #expect(calls.remote.count == 1)
        #expect(calls.remote.first?.path == "/notes/plan.md")
        #expect(calls.remote.first?.surface == surface)
        // Q-V4: the request's focus reaches the fetch, so the copy's tab opens without focus
        // unless the command asked for it.
        #expect(calls.remote.first?.focus == true)
        let unfocused = RemoteTmuxPaneRequest(id: "r2", verb: .markdownOpen, path: "/notes/plan.md", focus: false, fontSize: nil)
        _ = router(host: .remote(name: "petit"), calls: calls).handle(paneId: 7, request: unfocused)
        #expect(calls.remote.last?.focus == false)
        #expect(calls.local.isEmpty)
    }

    @Test func aRemotePaneThatCannotFetchIsReported() {
        let calls = Calls()
        let reply = router(host: .remote(name: "petit"), calls: calls, remoteTakes: false)
            .handle(paneId: 7, request: request)
        #expect(!reply.ok)
        #expect(!reply.message.isEmpty)
        #expect(calls.local.isEmpty)
    }

    /// R3 and A6: a pane cmux does not show (closed, or never mirrored) opens nothing.
    @Test func anUnknownPaneOpensNothing() {
        for host in [RemoteTmuxPaneRequestRouter.Host.thisMac, .remote(name: "petit")] {
            let calls = Calls()
            let reply = router(host: host, calls: calls).handle(paneId: 99, request: request)
            #expect(!reply.ok)
            #expect(!reply.message.isEmpty)
            #expect(calls.local.isEmpty && calls.remote.isEmpty)
        }
    }
}
