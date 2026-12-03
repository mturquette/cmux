#if DEBUG
extension RemoteTmuxControlConnection {
    func installStdinWriterForTesting(_ writer: RemoteTmuxControlPipeWriter) {
        stdinWriter = writer
    }

    func handleMessageForTesting(_ message: RemoteTmuxControlMessage) {
        handle(message)
    }

    var pendingCommandKindsForTesting: [RemoteTmuxControlCommandKind] {
        pendingCommands
    }

    /// How many status values have been parsed (review F85).
    var statusLineParseCountForTesting: Int { statusLines.parseCount }

    /// Whether the last status value was parsed on the main thread (review F85).
    var statusLineParsedOnMainThreadForTesting: Bool { statusLines.lastParseRanOnMainThread }

    /// Returns once every status value reported so far is parsed and applied.
    func statusLineParsesSettledForTesting() async { await statusLines.settle() }

    func hasPendingSizingSettlementWork(windowId: Int) -> Bool {
        if pendingLayouts[windowId] != nil { return true }
        return pendingCommands.contains { command in
            switch command {
            case .paneRects(let pendingWindowId, _), .perWindowSize(let pendingWindowId):
                return pendingWindowId == windowId
            case .listWindows:
                return true
            default:
                return false
            }
        }
    }
}
#endif
