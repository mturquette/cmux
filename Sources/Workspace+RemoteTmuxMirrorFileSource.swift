import Foundation

@MainActor
extension Workspace {
    /// The connection behind an ssh or et mirror pane, or nil for any other surface.
    func remoteTmuxMirrorFileSource(surfaceID: UUID) -> RemoteTmuxMirrorFileSource? { nil }

    /// The pane's directory as tmux reports it, or nil when it has not reported one.
    func remoteTmuxMirrorPaneDirectory(surfaceID: UUID) -> String? { nil }
}
