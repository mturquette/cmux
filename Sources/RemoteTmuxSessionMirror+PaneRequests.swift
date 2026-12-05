import CmuxRemoteSession
import Foundation

/// Requests that commands in this mirror's panes leave in `@cmux_request`, such as
/// `cmux markdown open` (BACKLOG 9a, MDOPEN-PLAN.md step 2).
@MainActor
extension RemoteTmuxSessionMirror {
    /// Carries out `request` from `paneId` and answers the waiting command.
    func handlePaneRequest(paneId: Int, request: RemoteTmuxPaneRequest) {
        guard let workspace else { return }
        let host: RemoteTmuxPaneRequestRouter.Host = self.host.transport == .local
            ? .thisMac
            : .remote(name: RemoteTmuxMirrorFileSource.hostName(forDestination: self.host.destination))
        let router = RemoteTmuxPaneRequestRouter(
            host: host,
            tabForPane: { [weak self] paneId in self?.requestTabPanelId(forPane: paneId) },
            surfaceForPane: { [weak self] paneId in self?.controlSurfaceIdByPane[paneId] },
            openLocal: { path, tabID, focus, fontSize in
                Self.openLocalFile(in: workspace, path: path, beside: tabID, focus: focus, fontSize: fontSize)
            },
            openRemote: { path, surfaceID, focus in
                AppDelegate.shared?.remoteTmuxController.mirrorFileOpener
                    .openRequested(workspace: workspace, surfaceID: surfaceID, path: path, focus: focus) ?? false
            }
        )
        let reply = router.handle(paneId: paneId, request: request)
        connection.record("pane-request %\(paneId) id=\(request.id) ok=\(reply.ok)")
        if reply.ok, case .thisMac = host {
            // The viewer tab was opened outside any socket call: republish the socket read
            // snapshot, or `surface.list` keeps listing the tabs from before (review F111).
            TerminalController.shared.externalTopologyDidChange()
        }
        for command in RemoteTmuxControlConnection.paneReplyCommands(paneId: paneId, reply: reply) {
            connection.send(command)
        }
    }

    /// The workspace-owned container panel of the tab that shows `paneId`.
    private func requestTabPanelId(forPane paneId: Int) -> UUID? {
        guard let windowId = connection.windowsByID.first(where: { $0.value.paneIDsInOrder.contains(paneId) })?.key
        else { return nil }
        return panelIdByWindow[windowId]
    }

    /// Opens a file on this Mac in the viewer, as a tab beside the mirror's window tabs
    /// (BACKLOG 9b). Returns an error message for the command, or nil when it opened.
    /// Only regular files are opened, so a FIFO or a device can never block the app.
    static func openLocalFile(
        in workspace: Workspace,
        path: String,
        beside tabID: UUID,
        focus: Bool,
        fontSize: Double?
    ) -> String? {
        let resolved = (path as NSString).resolvingSymlinksInPath
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: resolved) else {
            return "No such file: \(path)"
        }
        if attributes[.type] as? FileAttributeType == .typeDirectory {
            return "\(path) is a folder, not a file."
        }
        guard attributes[.type] as? FileAttributeType == .typeRegular else {
            return "\(path) is not a regular file."
        }
        guard FileManager.default.isReadableFile(atPath: resolved) else {
            return "cmux cannot read \(path)."
        }
        // Q-V5: a file already open reuses its tab, which reloads and comes forward only with
        // --focus true, so a command run in a loop cannot pile up tabs.
        if let existingId = workspace.markdownPanelId(showing: path),
           let existing = workspace.panels[existingId] as? MarkdownPanel {
            _ = existing.reloadFromDisk()
            if let fontSize { _ = existing.setFontSize(MarkdownFontSizeSettings.clamp(fontSize)) }
            if focus { workspace.focusPanel(existingId) }
            return nil
        }
        guard workspace.remoteTmuxMirrorMarkdownTab(
            from: tabID,
            filePath: path,
            focus: focus,
            fontSize: fontSize.map { MarkdownFontSizeSettings.clamp($0) }
        ) != nil else {
            return "cmux could not open a viewer for \(path)."
        }
        return nil
    }
}
