import Foundation

/// Where a file dropped or pasted on a tmux mirror pane goes.
///
/// A pane of an ssh or et mirror runs its program on the remote, so the file
/// is uploaded over the mirror's own ssh connection and the remote path is
/// typed. While that connection is down or reconnecting, the drop is refused
/// with a reason and nothing is typed (Q-I2). A local mirror's panes read this
/// Mac's files directly, so they get no target and the local path is typed (R8).
struct RemoteTmuxMirrorDropTarget {
    let connectionState: RemoteTmuxConnectionState
    let pastedFilesNeedUpload: Bool
    /// The remote as the person knows it, for the refusal's wording.
    let hostName: String

    init(connectionState: RemoteTmuxConnectionState, pastedFilesNeedUpload: Bool, hostName: String) {
        self.connectionState = connectionState
        self.pastedFilesNeedUpload = pastedFilesNeedUpload
        self.hostName = hostName
    }

    /// The transfer target for the pane, or nil when the pane reads this Mac's
    /// files directly. `session` builds the upload target only when it is used.
    func target(session: () -> DetectedSSHSession) -> TerminalImageTransferTarget? {
        guard pastedFilesNeedUpload else { return nil }
        if let refusal = deliveryRefusal { return .remoteUnavailable(refusal) }
        return .remote(.detectedSSH(session()))
    }

    /// Why remote paths that finished uploading must not be typed now: the
    /// connection went down during the upload. Nil when they can be typed.
    var deliveryRefusal: TerminalRemoteDropRefusal? {
        guard pastedFilesNeedUpload, connectionState != .connected else { return nil }
        return .mirrorNotConnected(host: hostName)
    }
}
