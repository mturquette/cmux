import Foundation

@MainActor
extension Workspace {
    /// The connection behind an ssh or et mirror pane, or nil for any other surface.
    ///
    /// A local mirror's panes read this Mac's files directly, so they have none,
    /// like an ordinary terminal (R9).
    func remoteTmuxMirrorFileSource(surfaceID: UUID) -> RemoteTmuxMirrorFileSource? {
        guard case .pane(let location) = remoteTmuxControlSurfaceTarget(surfaceID: surfaceID),
              let host = remoteTmuxHost(of: location),
              host.transportProfile.pastedFilesNeedUpload else { return nil }
        let state = remoteTmuxSessionMirror?.connection.connectionState
            ?? location.windowMirror?.connection?.connectionState
            ?? .ended
        return RemoteTmuxMirrorFileSource(
            hostName: RemoteTmuxMirrorFileSource.hostName(forDestination: host.destination),
            destination: host.destination,
            port: host.port,
            identityFile: host.identityFile,
            controlPath: host.controlSocketPath,
            connectionHash: host.connectionHash,
            connectionState: state
        )
    }

    /// The pane's directory as tmux reports it (`pane_current_path`), or nil when it
    /// has not reported one. Never a folder on this Mac (R2).
    func remoteTmuxMirrorPaneDirectory(surfaceID: UUID) -> String? {
        guard let location = remoteTmuxControlPane(surfaceID: surfaceID),
              let directory = location.windowMirror?.cwdByPaneId[location.pane.tmuxPaneID]?
                .trimmingCharacters(in: .whitespacesAndNewlines),
              directory.hasPrefix("/") else { return nil }
        return directory
    }
}
