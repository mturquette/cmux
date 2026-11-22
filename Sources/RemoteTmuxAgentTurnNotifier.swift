import CmuxSettings
import Foundation

/// Posts the usual "finished" notification when the agent hook in a mirrored
/// tmux pane reports that a turn ended, and keeps it from doubling with the
/// OSC 9/777 notification the agent may also print into the pane.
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

    private let deliverTerminal: DeliverTerminal

    init(
        now: @escaping () -> Date = Date.init,
        deliver: Deliver? = nil,
        deliverTerminal: DeliverTerminal? = nil
    ) {
        self.deliverTerminal = deliverTerminal ?? { RemoteTmuxSessionMirror.paneNotificationIngress.submit($0) }
    }

    /// The hook status of `paneId` changed (nil: the hook cleared it).
    func observe(
        paneId: Int,
        status: RemoteTmuxAgentStatus?,
        target: () -> (workspaceID: UUID, surfaceID: UUID)?
    ) {}

    /// An OSC 9/777 notification printed in `paneId`.
    func terminalNotification(paneId: Int, _ request: GhosttyDesktopNotificationRequest) {
        deliverTerminal(request)
    }

    /// Forgets every pane, as when the connection drops.
    func reset() {}
}
