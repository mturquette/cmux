import Bonsplit
import Foundation

/// Which tab was selected before each tab of a tmux mirror workspace, per pane.
///
/// A local tab in a mirror (a Markdown viewer, a file preview, a browser tab) is opened
/// from a window tab. When it closes, selection goes back to the tab that was selected
/// before it, not to its neighbour (BACKLOG 15).
@MainActor
final class RemoteTmuxTabSelectionOrigins {
    private var selectedByPane: [PaneID: TabID] = [:]
    private var originByTab: [TabID: TabID] = [:]

    /// Records that `tab` became the selected tab of `pane`, and forgets tabs that are no
    /// longer in the workspace (`openTabs`), so the history never outgrows the pane.
    func select(_ tab: TabID, inPane pane: PaneID, openTabs: Set<TabID>) {
        originByTab = originByTab.filter { openTabs.contains($0.key) && openTabs.contains($0.value) }
        if let previous = selectedByPane[pane], previous != tab, openTabs.contains(previous) {
            originByTab[tab] = previous
        }
        selectedByPane[pane] = tab
    }

    /// The tab that was selected before `tab` was last selected, if any.
    func origin(of tab: TabID) -> TabID? {
        originByTab[tab]
    }
}
