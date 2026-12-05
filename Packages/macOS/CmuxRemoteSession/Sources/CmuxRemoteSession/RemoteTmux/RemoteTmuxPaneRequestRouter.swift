public import Foundation

/// Decides what one ``RemoteTmuxPaneRequest`` does in a mirror workspace and what the
/// command is told (BACKLOG 9a, MDOPEN-PLAN.md step 2).
///
/// A local mirror's path is a file on this Mac: it opens in the viewer, beside the window
/// tabs. An ssh or et mirror's path is a file on the mirror's host: it is fetched as a
/// read-only copy by the click-to-open code, and never looked up on this Mac, even when
/// the same path exists here (Q-L1). The app supplies the lookups and openers.
@MainActor
public struct RemoteTmuxPaneRequestRouter {
    /// Where the mirror's tmux server runs.
    public enum Host: Equatable, Sendable {
        /// On this Mac (the local transport).
        case thisMac
        /// On another machine, named as the "Copy of <name>:…" banner names it.
        case remote(name: String)
    }

    /// The tmux server's host.
    public var host: Host
    /// The id of the tab that shows `paneId` (its window's tab), if the pane is mirrored.
    public var tabForPane: (_ paneId: Int) -> UUID?
    /// The id of the surface that shows `paneId` itself, if the pane is mirrored.
    public var surfaceForPane: (_ paneId: Int) -> UUID?
    /// Opens a file on this Mac beside `tabID`; returns an error message, or nil on success.
    public var openLocal: (_ path: String, _ tabID: UUID, _ focus: Bool, _ fontSize: Double?) -> String?
    /// Starts fetching and opening a file on the mirror's host for `surfaceID`, focusing its tab
    /// when `focus` is true (Q-V4); false when
    /// that pane cannot fetch files.
    public var openRemote: (_ path: String, _ surfaceID: UUID, _ focus: Bool) -> Bool

    /// A router with the given host, lookups and openers.
    public init(
        host: Host,
        tabForPane: @escaping (_ paneId: Int) -> UUID?,
        surfaceForPane: @escaping (_ paneId: Int) -> UUID?,
        openLocal: @escaping (_ path: String, _ tabID: UUID, _ focus: Bool, _ fontSize: Double?) -> String?,
        openRemote: @escaping (_ path: String, _ surfaceID: UUID, _ focus: Bool) -> Bool
    ) {
        self.host = host
        self.tabForPane = tabForPane
        self.surfaceForPane = surfaceForPane
        self.openLocal = openLocal
        self.openRemote = openRemote
    }

    /// Carries out `request` from `paneId` and returns the reply for the command.
    public func handle(paneId: Int, request: RemoteTmuxPaneRequest) -> RemoteTmuxPaneReply {
        func reply(_ ok: Bool, _ message: String) -> RemoteTmuxPaneReply {
            RemoteTmuxPaneReply(id: request.id, ok: ok, message: message)
        }
        switch request.verb {
        case .markdownOpen:
            switch host {
            case .thisMac:
                guard let tab = tabForPane(paneId) else {
                    return reply(false, "cmux does not show this pane (%\(paneId)).")
                }
                if let error = openLocal(request.path, tab, request.focus, request.fontSize) {
                    return reply(false, error)
                }
                return reply(true, "Opened \(request.path)")
            case let .remote(name):
                guard let surface = surfaceForPane(paneId) else {
                    return reply(false, "cmux does not show this pane (%\(paneId)).")
                }
                guard openRemote(request.path, surface, request.focus) else {
                    return reply(false, "cmux cannot fetch files from this pane.")
                }
                return reply(true, "Fetching \(name):\(request.path); cmux shows it when it arrives.")
            }
        }
    }
}
