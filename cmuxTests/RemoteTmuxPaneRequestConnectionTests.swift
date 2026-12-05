import CmuxRemoteSession
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// The connection side of `@cmux_request` (BACKLOG 9a, MDOPEN-PLAN.md step 1; R3, R8; A4).
@MainActor
@Suite struct RemoteTmuxPaneRequestConnectionTests {
    private func connectedWire() -> (RemoteTmuxControlConnection, RemoteTmuxControlPipeWriter, Pipe) {
        let connection = RemoteTmuxControlConnection(host: RemoteTmuxHost(destination: "user@host"), sessionName: "work")
        let pipe = Pipe()
        let writer = RemoteTmuxControlPipeWriter(
            handle: pipe.fileHandleForWriting, label: "pane-request-test", maxPendingBytes: 1 << 16, onFailure: {}
        )
        connection.installStdinWriterForTesting(writer)
        connection.handleMessageForTesting(.enter)
        connection.handleMessageForTesting(.commandResult(commandNumber: 0, lines: [], isError: false))
        return (connection, writer, pipe)
    }

    private func sentCommands(_ writer: RemoteTmuxControlPipeWriter, _ pipe: Pipe) throws -> [String] {
        writer.close()
        let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
        try? pipe.fileHandleForReading.close()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    private func request(_ id: String, pane: Int, _ path: String = "/notes/plan.md") -> String {
        #"{"id":"\#(id)","pane":"%\#(pane)","verb":"markdown.open","path":"\#(path)"}"#
    }

    /// Every mirrored pane's subscriptions include its `@cmux_request`, in the same single
    /// command as the others; leaving the pane removes it again.
    @Test func panesSubscribeToTheirRequestOption() throws {
        let (connection, writer, pipe) = connectedWire()
        defer { connection.stop() }
        connection.subscribePaneAll(paneId: 7)
        connection.unsubscribePaneAgent(paneId: 7)
        let sent = try sentCommands(writer, pipe)
        #expect(sent.contains { $0.hasPrefix("refresh-client") && $0.contains(#" -B "cmux_req_7:%7:#{@cmux_request}""#) })
        #expect(sent.contains { $0.hasPrefix("refresh-client") && $0.contains(" -B cmux_req_7") && !$0.contains(":%7:") })
    }

    /// Publishes the attach's first window list with one window holding `panes`.
    private func attach(_ connection: RemoteTmuxControlConnection, panes: [Int]) {
        let leaves = panes.enumerated().map { index, pane in
            RemoteTmuxLayoutNode(width: 80, height: 24, x: 0, y: index * 25, content: .pane(pane))
        }
        let layout = leaves.count == 1
            ? leaves[0]
            : RemoteTmuxLayoutNode(width: 80, height: 24 * leaves.count, x: 0, y: 0, content: .vertical(leaves))
        connection.initialBatchStaged[1] = RemoteTmuxWindow(id: 1, width: 80, height: layout.height, layout: layout)
        connection.initialBatchAwaiting = []
        connection.flushInitialBatchIfDrained()
    }

    /// tmux reports the option's current value once on subscribe. For a pane that existed when
    /// the app attached, that value may have been left by an earlier command, so it is not a
    /// new request; only later changes are.
    @Test func theFirstReportIsNotARequestAndLaterOnesAre() {
        let (connection, _, _) = connectedWire()
        defer { connection.stop() }
        attach(connection, panes: [7])
        var seen: [(Int, RemoteTmuxPaneRequest)] = []
        let token = connection.addObserver(onPaneRequest: { seen.append(($0, $1)) })
        defer { connection.removeObserver(token) }

        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_req_7", value: request("old", pane: 7)))
        #expect(seen.isEmpty)
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_req_7", value: request("new", pane: 7)))
        #expect(seen.count == 1)
        #expect(seen.first?.0 == 7)
        #expect(seen.first?.1.id == "new")
        #expect(seen.first?.1.path == "/notes/plan.md")
    }

    /// Review F134: a pane created after the attach cannot hold a value an earlier command left,
    /// so its first report is a request. A command run at once in a new pane is answered on its
    /// first try, and the command needs no retry that could open the file twice.
    @Test func aPaneCreatedAfterTheAttachTakesItsFirstReport() {
        let (connection, _, _) = connectedWire()
        defer { connection.stop() }
        attach(connection, panes: [7])
        var ids: [String] = []
        let token = connection.addObserver(onPaneRequest: { ids.append($1.id) })
        defer { connection.removeObserver(token) }

        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_req_9", value: request("first", pane: 9)))
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_req_9", value: request("first", pane: 9)))
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_req_7", value: request("left", pane: 7)))
        #expect(ids == ["first"])
    }

    /// Review F134: a pane the app knew when the stream dropped is treated as possibly stale
    /// again after the reconnect: a value left during the outage is not taken, a later one is.
    @Test func aPaneKnownAtTheReconnectIgnoresItsFirstReportAgain() {
        let (connection, writer, pipe) = connectedWire()
        defer {
            connection.stop()
            writer.close()
            try? pipe.fileHandleForReading.close()
        }
        attach(connection, panes: [4])
        var ids: [String] = []
        let token = connection.addObserver(onPaneRequest: { ids.append($1.id) })
        defer { connection.removeObserver(token) }
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_req_4", value: ""))
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_req_4", value: request("a", pane: 4)))
        connection.beginReconnecting()
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_req_4", value: request("b", pane: 4)))
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_req_4", value: request("c", pane: 4)))
        #expect(ids == ["a", "c"])
    }

    /// An empty value (the command cleared it), an invalid value, and a repeated id are not
    /// new requests; a good request after them still is (A4).
    @Test func clearedInvalidAndRepeatedValuesAreIgnored() {
        let (connection, _, _) = connectedWire()
        defer { connection.stop() }
        var ids: [String] = []
        let token = connection.addObserver(onPaneRequest: { ids.append($1.id) })
        defer { connection.removeObserver(token) }
        for value in ["", request("a", pane: 3), "", "{not json", request("a", pane: 3), String(repeating: "x", count: 65_536), request("b", pane: 3)] {
            connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_req_3", value: value))
        }
        #expect(ids == ["a", "b"])
    }

    /// After a reconnect, the first report is the option's current value again.
    @Test func aReconnectPrimesEachPaneAgain() {
        let (connection, writer, pipe) = connectedWire()
        defer {
            connection.stop()
            writer.close()
            try? pipe.fileHandleForReading.close()
        }
        var ids: [String] = []
        let token = connection.addObserver(onPaneRequest: { ids.append($1.id) })
        defer { connection.removeObserver(token) }
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_req_4", value: ""))
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_req_4", value: request("a", pane: 4)))
        connection.beginReconnecting()
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_req_4", value: request("a", pane: 4)))
        #expect(ids == ["a"])
    }

    /// The reply goes into the pane's `@cmux_reply`, then the waiting command is woken.
    /// The JSON is single-quoted for tmux, including a quote in the message.
    @Test func theReplyIsWrittenThenSignalled() {
        let reply = RemoteTmuxPaneReply(id: "r1", ok: true, message: "Opened /it's.md")
        let commands = RemoteTmuxControlConnection.paneReplyCommands(paneId: 7, reply: reply)
        #expect(commands.count == 2)
        #expect(commands.first?.hasPrefix("set-option -p -t %7 @cmux_reply ") == true)
        #expect(commands.first?.contains("r1") == true)
        #expect(commands.first?.contains("\n") == false)
        #expect(commands.last == "wait-for -S cmux-req-r1")
    }

    /// Review F108: tmux reports a window-, session- or global-level `@cmux_request` in every
    /// pane. A pane takes only a request that names it, so one global value opens one file.
    @Test func aPaneTakesOnlyARequestThatNamesIt() {
        let (connection, _, _) = connectedWire()
        defer { connection.stop() }
        var seen: [(Int, String)] = []
        let token = connection.addObserver(onPaneRequest: { seen.append(($0, $1.id)) })
        defer { connection.removeObserver(token) }
        for pane in [7, 8] {
            connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_req_\(pane)", value: ""))
        }
        // The same value, as a global option, reported by both panes.
        let global = request("g1", pane: 7)
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_req_7", value: global))
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_req_8", value: global))
        // A request on pane 8 that names pane 9.
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_req_8", value: request("other", pane: 9)))
        #expect(seen.count == 1)
        #expect(seen.first?.0 == 7)
        #expect(seen.first?.1 == "g1")
    }

    /// Review F107: a request or agent value over the stream's line limit is dropped like an
    /// over-long status line, instead of failing the stream and reconnecting into it again.
    @Test func overlongRequestAndAgentValuesAreDroppable() {
        let prefixes = RemoteTmuxControlConnection.droppableOverlongLinePrefixes
        #expect(prefixes.contains("%subscription-changed cmux_req_"))
        #expect(prefixes.contains("%subscription-changed cmux_agent_"))
        for prefix in RemoteTmuxControlConnection.droppableStatusLinePrefixes {
            #expect(prefixes.contains(prefix))
        }
        var parser = RemoteTmuxControlStreamParser(
            maxBufferedLineBytes: 64, maxCommandBlockBytes: 1024, droppableOverlongLinePrefixes: prefixes
        )
        let huge = "%subscription-changed cmux_req_7 $0 @0 0 %7 : " + String(repeating: "x", count: 200)
        let messages = parser.feed(Data((huge + "\r\n%subscription-changed cmux_req_7 $0 @0 0 %7 : ok\r\n").utf8))
        #expect(!messages.contains { if case .streamError = $0 { return true }; return false })
        #expect(messages.contains(.subscriptionChanged(name: "cmux_req_7", value: "ok")))
    }
}

/// Review F135: the mirror marker goes away when the session's last control client leaves.
@MainActor
@Suite struct RemoteTmuxMirrorMarkerReleaseTests {
    /// The attach installs a session hook. When a client detaches (or its connection is lost),
    /// the hook removes `CMUX_REMOTE_TMUX_MIRROR` if no control client remains on the session.
    /// tmux before 3.4 has no client loop (`#{L:}` is empty there), so it removes the marker
    /// only when no client at all remains.
    @Test func theAttachInstallsAHookThatRemovesTheMarkerWithTheLastControlClient() {
        let commands = RemoteTmuxControlConnection.mirrorEnvironmentSetupCommands(
            target: "$7", pairs: [RemoteTmuxControlConnection.mirrorMarkerEnvironmentKey: "1"]
        )
        let condition = "#{||:#{==:#{session_attached},0},#{&&:#{!=:#{L:c},},"
            + "#{==:#{L:#{?#{&&:#{==:#{client_session},#{session_name}},#{client_control_mode}},x,}},}}}"
        #expect(commands.last == "set-hook -t $7 'client-detached[83]' \"if-shell -F '\(condition)' "
            + "'set-environment -u CMUX_REMOTE_TMUX_MIRROR'\"")
        // The marker itself is set before the hook, so a detach racing the attach cannot leave it.
        #expect(commands.firstIndex { $0.contains("CMUX_REMOTE_TMUX_MIRROR '1'") } ?? .max
            < commands.firstIndex { $0.hasPrefix("set-hook") } ?? .min)
    }
}
