import CmuxRemoteSession
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// A multiplexed session channel is one session's filtered view of the host's
/// shared control stream. Most events carry a pane or window id and are fanned
/// out only to the session that owns them. Reconnect readiness carries neither:
/// it fires once per shared stream after reconnect attach drainage, and every
/// session's mirror listens for it to schedule its post-reconnect force-resize.
/// A channel that drops it leaves every mirror on the host at its pre-reconnect
/// size until some unrelated event repaints it.
@MainActor
@Suite struct RemoteTmuxSessionChannelTests {
    @Test func channelFansReconnectReadyToItsObservers() {
        let source = ReconnectFanOutFakeSource()
        let channel = RemoteTmuxSessionChannel(
            underlying: source, sessionName: "alpha", sessionId: 1, windowIds: [10]
        )

        var readyCount = 0
        _ = channel.addObserver(RemoteTmuxSessionObservers(
            onPaneOutput: nil, onPaneSeed: nil, onPaneCwd: nil, onPaneReflow: nil, onPaneTitleChanged: nil,
            onActivePaneChanged: nil, onSessionChanged: nil, onSessionSwitched: nil, onPaneAgent: nil, onTopologyChanged: nil,
            onReconnectReady: { readyCount += 1 }, onExit: nil,
            onConnectionStateChanged: nil, onAuthRequired: nil, onStatusLineChanged: nil
        ))

        source.fireReconnectReady()
        #expect(
            readyCount == 1,
            "the shared stream's reconnect-ready must reach the channel's observers"
        )

        channel.detach()
        source.fireReconnectReady()
        #expect(readyCount == 1, "a detached channel forwards nothing")
    }

    /// The mirror identity (issue #833) belongs in the channel's REAL session. The
    /// shared stream's own push targets the hidden view session, so a channel that
    /// forwarded to it would publish every session's identity into the wrong place.
    @Test func channelPublishesMirrorIdentityToItsOwnSessionAndAgainAfterReconnect() {
        let source = ReconnectFanOutFakeSource()
        let channel = RemoteTmuxSessionChannel(
            underlying: source, sessionName: "alpha", sessionId: 7, windowIds: [10]
        )
        let expected = RemoteTmuxControlConnection.mirrorEnvironmentSetupCommands(
            target: "$7",
            pairs: [
                RemoteTmuxControlConnection.mirrorMarkerEnvironmentKey: "1",
                "CMUX_WORKSPACE_ID": "workspace-1",
            ]
        ) + [
            // Review F140: the marker's release hook goes on the shared stream's own (view)
            // session, $1 here, where cmux's control client is, not on the mirrored session.
            RemoteTmuxControlConnection.mirrorMarkerReleaseHookCommand(viewSession: "$1", markedSessionId: 7),
        ]
        // The identity pairs, unsetting the terminal that started the tmux server, and the hook.
        #expect(expected.count == 4)
        #expect(expected.contains("set-environment -t $7 -r CMUX_SURFACE_ID"))
        #expect(!expected.contains { $0.hasPrefix("set-hook -t $7") })

        channel.setMirrorEnvironment(["CMUX_WORKSPACE_ID": "workspace-1"])
        let identityCommands = source.sentCommands.filter { $0.hasPrefix("set-environment ") || $0.hasPrefix("set-hook ") }
        #expect(identityCommands == expected, "setting the identity on a connected stream publishes it")

        source.sentCommands.removeAll()
        source.fireReconnectReady()
        #expect(source.sentCommands.filter { $0.hasPrefix("set-environment ") || $0.hasPrefix("set-hook ") } == expected,
                "a reconnect republishes the identity")

        channel.detach()
        source.sentCommands.removeAll()
        source.fireReconnectReady()
        #expect(source.sentCommands.isEmpty, "a detached channel publishes nothing")
    }

    /// Review F143: a channel that publishes before it knows its session id installs no release
    /// hook (the hook is keyed by the id). Once the id is learnt, it publishes again with the hook.
    @Test func channelInstallsTheReleaseHookOnceItsSessionIdIsKnown() {
        let source = ReconnectFanOutFakeSource()
        let channel = RemoteTmuxSessionChannel(
            underlying: source, sessionName: "alpha", sessionId: nil, windowIds: [10]
        )
        channel.setMirrorEnvironment(["CMUX_WORKSPACE_ID": "workspace-1"])
        #expect(!source.sentCommands.contains { $0.hasPrefix("set-hook") })
        source.sentCommands.removeAll()
        channel.setScopedSessionId(7)
        #expect(source.sentCommands.contains(
            RemoteTmuxControlConnection.mirrorMarkerReleaseHookCommand(viewSession: "$1", markedSessionId: 7)
        ))
        #expect(source.sentCommands.contains { $0.hasPrefix("set-environment -t $7 CMUX_REMOTE_TMUX_MIRROR") })
        channel.detach()
    }

    @Test func channelScopesPaneAgentStatusToItsSession() {
        let source = ReconnectFanOutFakeSource()
        source.windowsByID[10] = RemoteTmuxWindow(
            id: 10, width: 80, height: 24,
            layout: RemoteTmuxLayoutNode(
                width: 80, height: 24, x: 0, y: 0, content: .pane(7)
            )
        )
        let channel = RemoteTmuxSessionChannel(
            underlying: source, sessionName: "alpha", sessionId: 1, windowIds: [10]
        )
        var received: [(Int, String)] = []
        _ = channel.addObserver(RemoteTmuxSessionObservers(
            onPaneOutput: nil, onPaneSeed: nil, onPaneCwd: nil, onPaneReflow: nil,
            onPaneTitleChanged: nil, onActivePaneChanged: nil, onSessionChanged: nil, onSessionSwitched: nil,
            onPaneAgent: { received.append(($0, $1)) }, onTopologyChanged: nil,
            onReconnectReady: nil, onExit: nil, onConnectionStateChanged: nil,
            onAuthRequired: nil, onStatusLineChanged: nil
        ))

        source.firePaneAgent(7, #"{"agent":"codex","state":"working"}"#)
        source.firePaneAgent(8, #"{"agent":"claude","state":"working"}"#)
        #expect(received.count == 1)
        #expect(received.first?.0 == 7)
        #expect(RemoteTmuxAgentStatus.parse(received.first?.1 ?? "")?.agent.rawValue == "codex")
    }
}

/// Inert `RemoteTmuxSessionSource` that only records observers, so a test can
/// fire shared-stream events and watch what the channel forwards.
@MainActor
private final class ReconnectFanOutFakeSource: RemoteTmuxSessionSource {
    var connectionState: RemoteTmuxConnectionState = .connected
    var exited = false
    var sessionId: Int? = 1
    var windowsByID: [Int: RemoteTmuxWindow] = [:]
    var windowOrder: [Int] = []
    var activePaneByWindow: [Int: Int] = [:]
    var paneForegroundStates: [Int: RemoteTmuxPaneForegroundState] = [:]
    var paneAgentStatuses: [Int: RemoteTmuxAgentStatus] = [:]
    var paneIDsRetainedUntilWindowList: Set<Int> = []
    var pendingLayouts: [Int: RemoteTmuxPendingLayout] = [:]
    var publishedWindowIdByPane: [Int: Int] = [:]
    var paneHeaderLabels: [Int: String] = [:]
    var paneTitleMetadataByPane: [Int: RemoteTmuxPaneTitleMetadata] = [:]
    func statusLine(forWindow windowId: Int) -> RemoteTmuxStatusLine? { nil }
    var windowTitleRowPlacements: [Int: RemoteTmuxPaneTitleRowPlacement] = [:]
    var lastWindowSizes: [Int: (Int, Int)] = [:]
    func hasPendingLayout(windowId: Int) -> Bool { false }

    private var observers: [UUID: RemoteTmuxSessionObservers] = [:]
    func addObserver(_ observers: RemoteTmuxSessionObservers) -> UUID {
        let token = UUID()
        self.observers[token] = observers
        return token
    }
    func removeObserver(_ token: UUID) { observers[token] = nil }
    func fireReconnectReady() {
        for o in Array(observers.values) { o.onReconnectReady?() }
    }
    func firePaneAgent(_ paneId: Int, _ rawValue: String) {
        for o in Array(observers.values) { o.onPaneAgent?(paneId, rawValue) }
    }

    func releaseMirror() {}
    func endSession(kill: Bool) {}
    var sentCommands: [String] = []
    @discardableResult func send(_ command: String) -> Bool {
        sentCommands.append(command)
        return true
    }
    @discardableResult func sendTracked(_ command: String, completion: @escaping (Bool) -> Void) -> Bool {
        completion(true)
        return true
    }
    @discardableResult func repaintPaneVisibleScreen(paneId: Int) -> UUID? { nil }
    func retainWindowSizeClaims(for liveWindowIDs: Set<Int>) {}
    func removeWindowSizeClaim(windowId: Int) {}
    @discardableResult func sendNewWindow(_ command: String, completion: @escaping (Int?) -> Void) -> Bool {
        completion(nil)
        return true
    }
    @discardableResult func sendNewPane(_ command: String, completion: @escaping (Int?) -> Void) -> Bool {
        completion(nil)
        return true
    }
    @discardableResult func sendWindowReorder(_ commands: [String], verification: ((Bool) -> Void)?) -> Bool {
        verification?(true)
        return true
    }
    @discardableResult func sendKeys(paneId: Int, data: Data) -> Bool { true }
    @discardableResult func sendKey(paneId: Int, key: RemoteTmuxKeyName) -> Bool { true }
    func noteUserInputForSizing(windowId: Int?) {}
    func beginReconnecting(preservingBackoff: Bool) {}
    func resumeAfterInteractiveAuth() {}
    @discardableResult func seedPane(paneId: Int, clearScrollback: Bool) -> UUID? { nil }
    func unsubscribePanePath(paneId: Int) {}
    func unsubscribePaneReflow(paneId: Int) {}
    func unsubscribePaneHeader(paneId: Int) {}
    func unsubscribePaneAgent(paneId: Int) {}
    func setPaneColors(_ colors: RemoteTmuxPaneColors, paneId: Int) {}
    func removePaneColors(paneId: Int) {}
    func setWindowSize(windowId: Int, columns: Int, rows: Int) {}
    func setSessionName(_ name: String) {}
    func applyWindowReorder(_ reordered: [Int]) {}
    func queryWindowActivity(windowId: Int, completion: @escaping ([Int: RemoteTmuxPaneForegroundState]?) -> Void) {
        completion(nil)
    }
    func queryPaneActivity(paneId: Int, completion: @escaping ([Int: RemoteTmuxPaneForegroundState]?) -> Void) {
        completion(nil)
    }
    @discardableResult func pastePane(paneId: Int, text: String) -> Bool { true }
    func record(_ event: String) {}
    func setMirrorEnvironment(_ pairs: [String: String]) {}
}
