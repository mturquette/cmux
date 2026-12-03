import Bonsplit
import Foundation

extension Workspace {
    @discardableResult
    func reorderSurface(panelId: UUID, toIndex index: Int, focus: Bool = true) -> Bool {
        guard let tabId = surfaceIdFromPanelId(panelId) else { return false }
        let mirrorPaneId = isRemoteTmuxMirror ? paneId(forPanelId: panelId) : nil
        let reordered: Bool
        if let mirrorPaneId {
            reordered = performRemoteTmuxMirrorOrderMutation(in: mirrorPaneId) {
                bonsplitController.reorderTab(tabId, toIndex: index)
            }
        } else {
            guard !isRemoteTmuxMirror else { return false }
            reordered = bonsplitController.reorderTab(tabId, toIndex: index)
        }
        guard reordered else { return false }
        if focus, let paneId = paneId(forPanelId: panelId) {
            applyTabSelection(tabId: tabId, inPane: paneId)
        } else {
            scheduleFocusReconcile()
        }
        scheduleTerminalGeometryReconcile()
        return true
    }

    /// Applies one optimistic mirror order mutation and rolls it back if tmux rejects it.
    func performRemoteTmuxMirrorOrderMutation(
        in paneId: PaneID,
        beforeRollback: () -> Void = {},
        onVerification: ((Bool) -> Void)? = nil,
        _ mutation: () -> Bool
    ) -> Bool {
        let tabs = bonsplitController.tabs(inPane: paneId)
        let previousPanelOrder = tabs.compactMap { panelIdFromSurfaceId($0.id) }
        guard previousPanelOrder.count == tabs.count, remoteTmuxWindowOrderSync != nil else { return false }
        return performRemoteTmuxMirrorMutation {
            guard mutation() else { return false }
            let desiredPanelOrder = bonsplitController.tabs(inPane: paneId).compactMap {
                panelIdFromSurfaceId($0.id)
            }
            guard desiredPanelOrder.count == tabs.count,
                  remoteTmuxWindowOrderSync?(desiredPanelOrder, onVerification) == true else {
                beforeRollback()
                _ = reorderRemoteTmuxMirrorTabs(toPanelOrder: previousPanelOrder)
                return false
            }
            return true
        }
    }

    /// Reorders this workspace's remote-tmux mirror tabs so their left-to-right
    /// order matches `panelOrder` (the tmux window order), preserving the user's
    /// current tab selection and pane focus.
    ///
    /// This follows reorders that originate on the remote (a second tmux client, or
    /// a manual `move-window` / a `new-window` inserted mid-list). The cmux→tmux
    /// drag direction is handled by `handleMirrorWindowsReordered`. bonsplit's
    /// `reorderTab` selects+focuses the moved tab (and `selectTab`/`focusPane` fire
    /// the same activation), so the whole operation runs under
    /// the shared mirror-mutation transaction to suppress that churn — a reactive
    /// tmux event must not steal focus or resume agents (socket focus policy). The
    /// user's selection/focus are restored from one snapshot after the reorder.
    /// No-ops when the tabs already match or aren't all in one pane.
    ///
    /// Tabs in `fixed` belong to no tmux window (the terminal cmux opens when a
    /// workspace's last tab closes, for one). They keep their positions, so one of
    /// them can't stop the rest from following tmux.
    ///
    /// Known beta limitation: if a *remote* window reorder arrives while the user is
    /// mid tab-drag, this can move tabs under the drag. The trigger is narrow (a
    /// concurrent remote reorder during a ~1s local drag) and self-heals — the
    /// drop's `didReorderTabsInPane` reconciles `connection.windowOrder` to the
    /// final order. A drag-aware guard would need bonsplit to expose drag state.
    @discardableResult
    func reorderRemoteTmuxMirrorTabs(toPanelOrder panelOrder: [UUID], keepingInPlace fixed: Set<UUID> = []) -> Bool {
        // A global tmux window order cannot span multiple cmux panes.
        let presentPaneIds = Set(panelOrder.compactMap { paneId(forPanelId: $0) })
        guard presentPaneIds.count == 1, let paneId = presentPaneIds.first else { return false }
        let currentPanelIds = bonsplitController.tabs(inPane: paneId).compactMap { panelIdFromSurfaceId($0.id) }
        guard let desired = RemoteTmuxSessionMirror.mirrorTabReorder(
            current: currentPanelIds,
            requested: panelOrder,
            keepingInPlace: fixed
        ) else { return false }
#if DEBUG
        cmuxDebugLog("remote-tmux: reorder mirror tabs ws=\(id.uuidString.prefix(5)) count=\(desired.count)")
#endif

        performRemoteTmuxMirrorMutation {
            for (index, panelId) in desired.enumerated() {
                guard let tabId = surfaceIdFromPanelId(panelId) else { continue }
                _ = bonsplitController.reorderTab(tabId, toIndex: index)
            }
        }

        scheduleTerminalGeometryReconcile()
        return true
    }
}

extension Workspace {
    /// Where a file viewer (Markdown or file preview) opened from a tmux mirror pane goes: a tab
    /// in the pane that holds the mirror's window tabs, kept in place when tmux reorders its windows.
    /// A split would be refused here, because every split in a mirror workspace means tmux `split-window`.
    /// Returns nil outside a mirror workspace, so other workspaces keep their placement.
    func remoteTmuxMirrorViewerPane(forSourcePanelId panelId: UUID) -> PaneID? {
        guard isRemoteTmuxMirror else { return nil }
        let containerPanelId = surfaceOwnershipTarget(for: panelId)?.containerPanelID ?? panelId
        return paneId(forPanelId: containerPanelId) ?? bonsplitController.focusedPaneId
    }

    /// A Markdown viewer asked for as a split (`cmux markdown open`) in a mirror workspace opens as
    /// a tab beside the window tabs instead, at the requested font size.
    func remoteTmuxMirrorMarkdownTab(from panelId: UUID, filePath: String, focus: Bool, fontSize: Double?) -> MarkdownPanel? {
        guard let pane = remoteTmuxMirrorViewerPane(forSourcePanelId: panelId),
              let panel = newMarkdownSurface(inPane: pane, filePath: filePath, focus: focus) else { return nil }
        if let fontSize { _ = panel.setFontSize(fontSize) }
        return panel
    }
}

extension Workspace {
    /// The tab to select after the selected tab `tabId`, at `index` among `tabs`, closes.
    ///
    /// A local tab in a mirror workspace hands selection back to the tab that was selected
    /// before it, while that tab is still in the pane (BACKLOG 15). Everywhere else, and when
    /// that tab is gone, the right-hand neighbour is selected, or the left one at the end.
    func postCloseSelectionTarget(closing tabId: TabID, at index: Int, in tabs: [Bonsplit.Tab]) -> TabID? {
        if isRemoteTmuxMirror, let sessionMirror = remoteTmuxSessionMirror,
           panelIdFromSurfaceId(tabId).flatMap({ sessionMirror.windowId(forPanel: $0) }) == nil,
           let origin = sessionMirror.tabSelectionOrigins.origin(of: tabId),
           origin != tabId, tabs.contains(where: { $0.id == origin }) {
            return origin
        }
        if index + 1 < tabs.count { return tabs[index + 1].id }
        if index > 0 { return tabs[index - 1].id }
        return nil
    }

    /// Records a tab selection in a mirror workspace, for ``postCloseSelectionTarget(closing:at:in:)``.
    func recordRemoteTmuxTabSelection(_ tabId: TabID, inPane pane: PaneID) {
        remoteTmuxSessionMirror?.tabSelectionOrigins.select(
            tabId, inPane: pane, openTabs: Set(bonsplitController.allPaneIds.flatMap { bonsplitController.tabs(inPane: $0).map(\.id) })
        )
        refreshTmuxStatusLine()
    }

    /// The tmux window whose status line the sidebar row shows: the window of the tab selected
    /// in the focused pane, else of any pane's selected window tab, else of the focused panel.
    /// cmux never moves tmux's own current window, so the selection here is the only truth.
    var tmuxStatusLineWindowId: Int? {
        guard let mirror = remoteTmuxSessionMirror else { return nil }
        let panes = [bonsplitController.focusedPaneId].compactMap { $0 } + bonsplitController.allPaneIds
        for pane in panes {
            if let tabId = bonsplitController.selectedTab(inPane: pane)?.id,
               let panelId = panelIdFromSurfaceId(tabId),
               let windowId = mirror.windowId(forPanel: panelId) {
                return windowId
            }
        }
        return focusedPanelId.flatMap { mirror.windowId(forPanel: $0) }
    }

    /// Recomputes ``tmuxStatusLine`` from the mirror's last report for the selected window.
    /// Called when tmux reports a change, when a window tab is selected, and on reconcile.
    func refreshTmuxStatusLine() {
        let line = tmuxStatusLineWindowId.flatMap { remoteTmuxSessionMirror?.connection.statusLine(forWindow: $0) }
        let shown = (line?.isEmpty ?? true) ? nil : line
        if tmuxStatusLine != shown { tmuxStatusLine = shown }
    }
}
