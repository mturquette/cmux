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

    private func request(_ id: String, _ path: String = "/notes/plan.md") -> String {
        #"{"id":"\#(id)","verb":"markdown.open","path":"\#(path)"}"#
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

    /// tmux reports the option's current value once on subscribe. That value was left by
    /// an earlier command, so it is not a new request; only later changes are.
    @Test func theFirstReportIsNotARequestAndLaterOnesAre() {
        let (connection, _, _) = connectedWire()
        defer { connection.stop() }
        var seen: [(Int, RemoteTmuxPaneRequest)] = []
        let token = connection.addObserver(onPaneRequest: { seen.append(($0, $1)) })
        defer { connection.removeObserver(token) }

        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_req_7", value: request("old")))
        #expect(seen.isEmpty)
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_req_7", value: request("new")))
        #expect(seen.count == 1)
        #expect(seen.first?.0 == 7)
        #expect(seen.first?.1.id == "new")
        #expect(seen.first?.1.path == "/notes/plan.md")
    }

    /// An empty value (the command cleared it), an invalid value, and a repeated id are not
    /// new requests; a good request after them still is (A4).
    @Test func clearedInvalidAndRepeatedValuesAreIgnored() {
        let (connection, _, _) = connectedWire()
        defer { connection.stop() }
        var ids: [String] = []
        let token = connection.addObserver(onPaneRequest: { ids.append($1.id) })
        defer { connection.removeObserver(token) }
        for value in ["", request("a"), "", "{not json", request("a"), String(repeating: "x", count: 65_536), request("b")] {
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
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_req_4", value: request("a")))
        connection.beginReconnecting()
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_req_4", value: request("a")))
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
}
