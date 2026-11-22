import CmuxSettings
import Foundation

/// Posts the usual "finished" notification when the agent hook in a mirrored
/// tmux pane reports that a turn ended, and keeps it from doubling with the
/// OSC 9/777 notification the agent may also print into the pane.
///
/// A mirrored agent runs on the tmux host, so cmux's local Claude hooks never
/// see it. The pane hook (`cmux-tmux-agent.py`) reports only working, blocked
/// and idle through a tmux pane option, and a turn ends when the pane goes from
/// working or blocked to idle. The notification goes through
/// `AgentNotificationDelivery` like a local Claude Stop hook's, so the
/// turn-complete setting, focused-pane suppression and sounds apply.
///
/// For a local terminal, cmux's Claude wrapper turns Claude's own terminal
/// notification off, so a turn notifies once. A mirrored agent keeps its own
/// channel, so one turn can bring both the hook's report and an OSC
/// notification, in either order: the hook's tmux subscription can trail
/// `%output` by up to a second. So, per pane, while the hook reports a status:
/// - an OSC notification that arrives within ``finishedWindow`` after the turn
///   ended, while the pane is still idle, is held back (this covers Claude's
///   "waiting for your input" reminder, sent after about 60 seconds). If the
///   hook then reports blocked within ``oscOverlap``, the notification was the
///   next turn's permission prompt, printed before the hook's report, and is
///   delivered; otherwise it is dropped. After the window, a
///   status left at idle (a killed agent, or Codex, which has no SessionEnd
///   hook) no longer holds anything back;
/// - a turn end that comes at most ``oscOverlap`` after an OSC notification
///   posts nothing, because that notification already announced it.
/// A pane without a hook status passes every OSC notification through.
@MainActor
final class RemoteTmuxAgentTurnNotifier {
    /// One turn-complete notification for a mirrored pane's surface.
    struct Notice: Equatable {
        var workspaceID: UUID
        var surfaceID: UUID
        var agent: RemoteTmuxAgentStatus.Agent
    }

    typealias Deliver = (Notice) -> Void
    typealias DeliverTerminal = (GhosttyDesktopNotificationRequest) -> Void

    /// How long an OSC notification stands in for a turn end that follows it.
    static let oscOverlap: Duration = .seconds(3)
    /// How long after a turn ends an OSC notification from the pane is held back.
    static let finishedWindow: Duration = .seconds(120)

    private var stateByPane: [Int: RemoteTmuxAgentStatus.State] = [:]
    /// When each pane's current idle spell began with a turn end.
    private var turnEndedAt: [Int: ContinuousClock.Instant] = [:]
    /// The last OSC notification held back per pane, and when it arrived.
    private var heldBack: [Int: (request: GhosttyDesktopNotificationRequest, at: ContinuousClock.Instant)] = [:]
    private var lastTerminalNotificationAt: [Int: ContinuousClock.Instant] = [:]
    /// Monotonic, and it keeps counting while the Mac sleeps.
    private let now: () -> ContinuousClock.Instant
    private let deliver: Deliver
    private let deliverTerminal: DeliverTerminal

    init(
        now: @escaping () -> ContinuousClock.Instant = { ContinuousClock.now },
        deliver: Deliver? = nil,
        deliverTerminal: DeliverTerminal? = nil
    ) {
        self.now = now
        // Resolved here, on the main actor: a default argument is not.
        self.deliver = deliver ?? Self.deliverThroughAgentGate
        self.deliverTerminal = deliverTerminal ?? { RemoteTmuxSessionMirror.paneNotificationIngress.submit($0) }
    }

    /// The hook status of `paneId` changed (nil: the hook cleared it).
    /// `target` names the pane's workspace and surface, read only on a turn end.
    func observe(
        paneId: Int,
        status: RemoteTmuxAgentStatus?,
        target: () -> (workspaceID: UUID, surfaceID: UUID)?
    ) {
        let previous = stateByPane[paneId]
        guard let status else {
            forget(paneId)
            return
        }
        stateByPane[paneId] = status.state
        guard status.state == .idle else {
            turnEndedAt[paneId] = nil
            // Only a permission prompt prints a notification at the start of a turn. tmux may
            // report working and blocked as one blocked update, or catch working in between,
            // so the held notification waits through working for blocked.
            guard status.state == .blocked, let held = heldBack.removeValue(forKey: paneId) else { return }
            if now() - held.at <= Self.oscOverlap {
                lastTerminalNotificationAt[paneId] = held.at
                deliverTerminal(held.request)
            }
            return
        }
        guard previous == .working || previous == .blocked else { return }
        turnEndedAt[paneId] = now()
        heldBack[paneId] = nil
        if let last = lastTerminalNotificationAt[paneId],
           now() - last <= Self.oscOverlap {
            return
        }
        guard let target = target() else { return }
        deliver(Notice(workspaceID: target.workspaceID, surfaceID: target.surfaceID, agent: status.agent))
    }

    /// An OSC 9/777 notification printed in `paneId`.
    func terminalNotification(paneId: Int, _ request: GhosttyDesktopNotificationRequest) {
        if stateByPane[paneId] != nil {
            if stateByPane[paneId] == .idle, let ended = turnEndedAt[paneId], now() - ended <= Self.finishedWindow {
                heldBack[paneId] = (request, now())
                return
            }
            lastTerminalNotificationAt[paneId] = now()
        }
        deliverTerminal(request)
    }

    /// Forgets every pane, as when the connection drops.
    func reset() {
        stateByPane.removeAll()
        turnEndedAt.removeAll()
        heldBack.removeAll()
        lastTerminalNotificationAt.removeAll()
    }

    /// Forgets panes tmux no longer reports.
    func retain(panes: Set<Int>) {
        for pane in Set(stateByPane.keys).union(lastTerminalNotificationAt.keys) where !panes.contains(pane) {
            forget(pane)
        }
    }

    private func forget(_ paneId: Int) {
        stateByPane[paneId] = nil
        turnEndedAt[paneId] = nil
        heldBack[paneId] = nil
        lastTerminalNotificationAt[paneId] = nil
    }

    /// The classic agent gate (`notifications.agentTurnComplete`, ...), with the
    /// same title, subtitle and body as prompt-line turn detection: the pane hook
    /// keeps no message text, so there is no summary to show.
    static let deliverThroughAgentGate: Deliver = { notice in
        let provider = AgentSessionProviderID(rawValue: notice.agent.rawValue) ?? .claude
        _ = AgentNotificationDelivery().enqueue(
            workspaceID: notice.workspaceID,
            surfaceID: notice.surfaceID,
            title: provider.displayName,
            subtitle: String(localized: "agent.generic.notification.subtitle.completed", defaultValue: "Completed"),
            body: String(localized: "agent.generic.notification.body.taskCompleted", defaultValue: "Task completed"),
            category: .turnComplete,
            pending: false,
            soundContext: NotificationSoundOverrideContext(agentID: provider.rawValue, alertType: .turnDone),
            agentKind: provider.rawValue,
            isSubagent: false
        )
    }
}
