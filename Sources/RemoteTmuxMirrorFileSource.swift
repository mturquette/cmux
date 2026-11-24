import Foundation

/// The ssh connection behind a pane of an ssh or et tmux mirror, used to fetch a
/// file that the pane names.
///
/// The fetch reuses the mirror's shared ssh connection through its ControlPath, so
/// it needs no new login. While the mirror is connecting, reconnecting or ended,
/// ``refusal`` says why nothing can be fetched.
struct RemoteTmuxMirrorFileSource: Equatable, Sendable {
    /// The remote as the person knows it (`petit` for `owner@petit`), for messages
    /// and the viewer's banner.
    let hostName: String
    /// The ssh destination the mirror connects to.
    let destination: String
    let port: Int?
    let identityFile: String?
    /// The mirror's ControlMaster socket.
    let controlPath: String
    /// Names the endpoint; copies from different endpoints never share a folder.
    let connectionHash: String
    let connectionState: RemoteTmuxConnectionState

    /// Why nothing can be fetched now, or nil when the mirror is connected.
    var refusal: RemoteTmuxMirrorFileOpenRefusal? {
        connectionState == .connected ? nil : .mirrorNotConnected(host: hostName)
    }

    /// The host part of an ssh destination: `petit` for `owner@petit`.
    static func hostName(forDestination destination: String) -> String {
        String(destination.split(separator: "@").last ?? Substring(destination))
    }
}
