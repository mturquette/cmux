import CmuxRemoteSession
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// The "finished" notification for an agent in a mirrored tmux pane.
///
/// The pane hook reports working, blocked and idle through a tmux pane option.
/// A turn ends when the pane goes from working or blocked to idle, and cmux then
/// posts its usual notification, whatever the agent's own notification channel
/// is. The agent may also print an OSC 9/777 notification for the same turn,
/// before or after the hook's report arrives; one turn must notify once.
@MainActor
@Suite(.serialized) struct RemoteTmuxAgentTurnNotifierTests {
    @MainActor private final class Recorder {
        var now = ContinuousClock.now
        var notices: [RemoteTmuxAgentTurnNotifier.Notice] = []
        var terminal: [GhosttyDesktopNotificationRequest] = []

        func advance(_ seconds: Int) { now = now + .seconds(seconds) }

        func notifier() -> RemoteTmuxAgentTurnNotifier {
            RemoteTmuxAgentTurnNotifier(
                now: { [unowned self] in now },
                deliver: { [unowned self] in notices.append($0) },
                deliverTerminal: { [unowned self] in terminal.append($0) }
            )
        }
    }

    private let workspaceID = UUID()
    private let surfaceID = UUID()

    private func status(_ state: String, agent: String = "claude") throws -> RemoteTmuxAgentStatus {
        try #require(RemoteTmuxAgentStatus.parse(#"{"agent":"\#(agent)","state":"\#(state)"}"#))
    }

    private func observe(_ notifier: RemoteTmuxAgentTurnNotifier, _ state: String?, pane: Int = 7) throws {
        let value = try state.map { try status($0) }
        notifier.observe(paneId: pane, status: value) { (workspaceID, surfaceID) }
    }

    private func osc(_ notifier: RemoteTmuxAgentTurnNotifier, pane: Int = 7, body: String = "Claude is waiting for your input") {
        notifier.terminalNotification(paneId: pane, GhosttyDesktopNotificationRequest(
            tabId: workspaceID, surfaceId: surfaceID, hookDirectory: nil, title: "Claude Code", body: body
        ))
    }

    // MARK: - Turn ends

    @Test func aTurnThatEndsPostsOneNotificationForThePane() throws {
        let recorder = Recorder()
        let notifier = recorder.notifier()
        try observe(notifier, "idle")
        try observe(notifier, "working")
        try observe(notifier, "idle")
        try observe(notifier, "idle")
        #expect(recorder.notices == [.init(workspaceID: workspaceID, surfaceID: surfaceID, agent: .claude)])
    }

    @Test func aTurnThatEndsAfterAPermissionPromptAlsoPosts() throws {
        let recorder = Recorder()
        let notifier = recorder.notifier()
        try observe(notifier, "working")
        try observe(notifier, "blocked")
        try observe(notifier, "idle")
        #expect(recorder.notices.count == 1)
    }

    @Test func anAgentStartingOrAMirrorAttachingToAnIdleAgentPostsNothing() throws {
        let recorder = Recorder()
        let notifier = recorder.notifier()
        try observe(notifier, "idle")
        try observe(notifier, nil)
        try observe(notifier, "idle")
        #expect(recorder.notices.isEmpty)
    }

    @Test func aDroppedConnectionForgetsTheTurnInProgress() throws {
        let recorder = Recorder()
        let notifier = recorder.notifier()
        try observe(notifier, "working")
        notifier.reset()
        try observe(notifier, "idle")
        #expect(recorder.notices.isEmpty)
    }

    @Test func eachPaneEndsItsOwnTurn() throws {
        let recorder = Recorder()
        let notifier = recorder.notifier()
        try observe(notifier, "working", pane: 7)
        try observe(notifier, "working", pane: 8)
        try observe(notifier, "idle", pane: 8)
        #expect(recorder.notices.count == 1)
        try observe(notifier, "idle", pane: 7)
        #expect(recorder.notices.count == 2)
    }

    // MARK: - One notification per turn with OSC 9/777

    @Test func anOscNotificationAfterTheTurnEndedIsDropped() throws {
        let recorder = Recorder()
        let notifier = recorder.notifier()
        try observe(notifier, "working")
        try observe(notifier, "idle")
        osc(notifier)
        recorder.advance(60)
        osc(notifier)
        #expect(recorder.notices.count == 1)
        #expect(recorder.terminal.isEmpty)
    }

    @Test func anOscNotificationJustBeforeTheTurnEndReplacesTheHookNotification() throws {
        let recorder = Recorder()
        let notifier = recorder.notifier()
        try observe(notifier, "working")
        osc(notifier)
        recorder.advance(1)
        try observe(notifier, "idle")
        #expect(recorder.terminal.count == 1)
        #expect(recorder.notices.isEmpty)
    }

    @Test func anOscNotificationLongBeforeTheTurnEndDoesNotReplaceIt() throws {
        let recorder = Recorder()
        let notifier = recorder.notifier()
        try observe(notifier, "working")
        osc(notifier, body: "Claude needs your permission to use Bash")
        recorder.advance(30)
        try observe(notifier, "idle")
        #expect(recorder.terminal.count == 1)
        #expect(recorder.notices.count == 1)
    }

    @Test func thePromptForTheNextTurnStillNotifies() throws {
        let recorder = Recorder()
        let notifier = recorder.notifier()
        try observe(notifier, "working")
        try observe(notifier, "idle")
        try observe(notifier, "working")
        try observe(notifier, "blocked")
        osc(notifier, body: "Claude needs your permission to use Bash")
        #expect(recorder.terminal.count == 1)
    }

    @Test func aPaneWithoutTheHookPassesEveryOscNotification() throws {
        let recorder = Recorder()
        let notifier = recorder.notifier()
        try observe(notifier, "working", pane: 8)
        try observe(notifier, "idle", pane: 8)
        osc(notifier, pane: 7)
        osc(notifier, pane: 7)
        #expect(recorder.terminal.count == 2)
    }

    // MARK: - Edges from the review (F24, F25)

    // An agent killed mid-session, or Codex (which has no SessionEnd hook), leaves the pane's
    // status at idle. Its notifications are dropped only while Claude's reminder could still come.
    @Test func aStaleIdleStatusPassesOscNotificationsAgainAfterTheReminderWindow() throws {
        let recorder = Recorder()
        let notifier = recorder.notifier()
        try observe(notifier, "working")
        try observe(notifier, "idle")
        recorder.advance(60)
        osc(notifier)
        #expect(recorder.terminal.isEmpty)
        recorder.advance(61)
        osc(notifier, body: "build done")
        #expect(recorder.terminal.map(\.body) == ["build done"])
    }

    // A permission prompt right after a new prompt can print its OSC before the hook reports the
    // new turn (tmux evaluates subscriptions once a second). It is delivered once the hook does.
    @Test func aPermissionPromptAheadOfTheHooksNewStatusIsDeliveredWhenTheStatusArrives() throws {
        let recorder = Recorder()
        let notifier = recorder.notifier()
        try observe(notifier, "working")
        try observe(notifier, "idle")
        recorder.advance(30)
        osc(notifier, body: "Claude needs your permission to use Bash")
        #expect(recorder.terminal.isEmpty)
        recorder.advance(1)
        try observe(notifier, "blocked")
        #expect(recorder.terminal.map(\.body) == ["Claude needs your permission to use Bash"])
    }

    // tmux's once-a-second check can catch working between the prompt's OSC and the blocked report.
    @Test func aPermissionPromptSurvivesAWorkingReportBeforeBlocked() throws {
        let recorder = Recorder()
        let notifier = recorder.notifier()
        try observe(notifier, "working")
        try observe(notifier, "idle")
        recorder.advance(30)
        osc(notifier, body: "Claude needs your permission to use Bash")
        recorder.advance(1)
        try observe(notifier, "working")
        recorder.advance(1)
        try observe(notifier, "blocked")
        #expect(recorder.terminal.map(\.body) == ["Claude needs your permission to use Bash"])
    }

    @Test func aDroppedReminderIsNotDeliveredWhenTheNextTurnStartsOrBlocksLater() throws {
        let recorder = Recorder()
        let notifier = recorder.notifier()
        try observe(notifier, "working")
        try observe(notifier, "idle")
        recorder.advance(60)
        osc(notifier)
        recorder.advance(40)
        try observe(notifier, "working")
        recorder.advance(1)
        try observe(notifier, "blocked")
        #expect(recorder.terminal.isEmpty)
    }

    // MARK: - Through the session mirror

    @Test(arguments: [false, true])
    func theMirrorPostsOnceWhenTheHookAndClaudeBothReportTheTurn(multiplexed: Bool) throws {
        let manager = TabManager()
        let workspace = manager.addWorkspace(select: false, autoWelcomeIfNeeded: false)
        workspace.isRemoteTmuxMirror = true
        let connection = RemoteTmuxControlConnection(
            host: RemoteTmuxHost(destination: "turn-notifier-test"), sessionName: "work"
        )
        let layout = RemoteTmuxLayoutNode(width: 80, height: 24, x: 0, y: 0, content: .pane(7))
        connection.windowsByID[1] = RemoteTmuxWindow(id: 1, width: 80, height: 24, layout: layout)
        connection.windowOrder = [1]
        connection.publishedWindowIdByPane = [7: 1]
        let source: any RemoteTmuxSessionSource = multiplexed
            ? RemoteTmuxSessionChannel(underlying: connection, sessionName: "work", sessionId: 1, windowIds: [1])
            : connection
        let mirror = RemoteTmuxSessionMirror(
            host: connection.host, sessionName: "work", connection: source,
            tabManager: manager, workspace: workspace
        )
        defer {
            mirror.detachObserver()
            workspace.teardownAllPanels()
        }
        let recorder = Recorder()
        mirror.agentTurnNotifier = recorder.notifier()

        connection.handle(.subscriptionChanged(name: "cmux_agent_7", value: #"{"agent":"claude","state":"working"}"#))
        connection.handle(.subscriptionChanged(name: "cmux_agent_7", value: #"{"agent":"claude","state":"idle"}"#))
        connection.handle(.output(
            paneId: 7, data: Data("\u{1b}]777;notify;Claude Code;Claude is waiting for your input\u{07}".utf8)
        ))

        #expect(recorder.notices.count == 1)
        #expect(recorder.notices.first?.workspaceID == workspace.id)
        // The pane's own surface, the one an OSC notification from the pane is attributed to.
        #expect(recorder.notices.first?.surfaceID == mirror.windowMirrorByWindowId[1]?.panel(forPane: 7)?.id)
        #expect(recorder.terminal.isEmpty)
    }

    // A pane tmux no longer reports is forgotten on rebuild (F26), so its id starts clean.
    @Test func aPaneDroppedByRebuildPassesOscNotificationsAgain() throws {
        let manager = TabManager()
        let workspace = manager.addWorkspace(select: false, autoWelcomeIfNeeded: false)
        workspace.isRemoteTmuxMirror = true
        let connection = RemoteTmuxControlConnection(
            host: RemoteTmuxHost(destination: "turn-notifier-rebuild-test"), sessionName: "work"
        )
        connection.windowsByID[1] = RemoteTmuxWindow(
            id: 1, width: 80, height: 24, layout: RemoteTmuxLayoutNode(width: 80, height: 24, x: 0, y: 0, content: .pane(7))
        )
        connection.windowOrder = [1]
        connection.publishedWindowIdByPane = [7: 1]
        let mirror = RemoteTmuxSessionMirror(
            host: connection.host, sessionName: "work", connection: connection,
            tabManager: manager, workspace: workspace
        )
        defer {
            mirror.detachObserver()
            workspace.teardownAllPanels()
        }
        let recorder = Recorder()
        mirror.agentTurnNotifier = recorder.notifier()
        connection.handle(.subscriptionChanged(name: "cmux_agent_7", value: #"{"agent":"claude","state":"working"}"#))
        connection.handle(.subscriptionChanged(name: "cmux_agent_7", value: #"{"agent":"claude","state":"idle"}"#))
        #expect(recorder.notices.count == 1)

        connection.windowsByID[1] = RemoteTmuxWindow(
            id: 1, width: 80, height: 24, layout: RemoteTmuxLayoutNode(width: 80, height: 24, x: 0, y: 0, content: .pane(8))
        )
        connection.publishedWindowIdByPane = [8: 1]
        mirror.rebuild()
        mirror.deliverPaneNotification(paneId: 7, title: "", body: "build done")

        #expect(recorder.terminal.map(\.body) == ["build done"])
    }
}
