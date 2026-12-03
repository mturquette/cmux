public import Combine
import Foundation
public import Observation

/// The tmux status line one mirror workspace shows on its sidebar row: `status-left` and
/// `status-right` for the window of the selected tab (BACKLOG 3 and 10).
///
/// A workspace owns one instance by reference instead of a `@Published` property, so a status
/// change (a clock, every `status-interval`) never makes the workspace object announce a
/// change, and the pane view that observes the workspace is not re-evaluated (review F88).
@MainActor
@Observable
public final class RemoteTmuxStatusLineModel {
    /// The line shown, or `nil` for a workspace that mirrors nothing or before tmux reports.
    public var line: RemoteTmuxStatusLine? {
        didSet {
            guard line != oldValue else { return }
            lineSubject.send(line)
        }
    }

    /// An empty model.
    public init() {}

    // The sidebar row's refresh is a Combine pipeline (`WorkspaceSidebarObservation`); this
    // subject is its seam, the same shape `WorkspaceSidebarMetadataModel` uses for its fields.
    @ObservationIgnored
    private lazy var lineSubject = CurrentValueSubject<RemoteTmuxStatusLine?, Never>(line)

    /// The current line and every later change, for the sidebar observation.
    public var linePublisher: AnyPublisher<RemoteTmuxStatusLine?, Never> {
        lineSubject.eraseToAnyPublisher()
    }
}
