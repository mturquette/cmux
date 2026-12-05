import CmuxRemoteSession
import Foundation

extension RemoteTmuxControlConnection {
    /// The fields appended to pane-rect replies and title subscriptions.
    nonisolated static let paneTitleMetadataFormat = "#{pane_title}\(RemoteTmuxPaneTitleMetadata.fieldSeparator)"
        + "#{host}\(RemoteTmuxPaneTitleMetadata.fieldSeparator)#{host_short}"

    /// The complete pane-rect format, with the variable-width header followed
    /// by fixed-width pane-title metadata.
    nonisolated static let paneRectsFormat = "#{pane_id} #{pane_left} #{pane_top} #{pane_width} #{pane_height}"
        + " #{pane_active} #{pane-border-status} :#{T:pane-border-format}"
        + "\(RemoteTmuxPaneTitleMetadata.fieldSeparator)\(paneTitleMetadataFormat)"

    /// Updates one pane's raw title metadata and reports whether it changed.
    @discardableResult
    func updatePaneTitleMetadata(paneId: Int, wireValue: String) -> Bool {
        let next = RemoteTmuxPaneTitleMetadata(wireValue: wireValue)
        guard paneTitleMetadataByPane[paneId] != next else { return false }
        paneTitleMetadataByPane[paneId] = next
        paneTitleMetadataRevision &+= 1
        paneTitleMetadataLiveRevisionByPane[paneId] = paneTitleMetadataRevision
        return true
    }

    /// The exact `refresh-client -B` line for a pane's raw title metadata.
    nonisolated static func paneTitleSubscriptionCommand(paneId: Int) -> String {
        "refresh-client -B \"\(paneTitleSubscriptionPrefix)\(paneId):%\(paneId):\(paneTitleMetadataFormat)\""
    }

    /// Subscribes to raw pane-title changes, including OSC title updates.
    func subscribePaneTitle(paneId: Int) {
        send(Self.paneTitleSubscriptionCommand(paneId: paneId))
    }

    /// Removes the raw pane-title subscription for a pane.
    func unsubscribePaneTitle(paneId: Int) {
        send("refresh-client -B \(Self.paneTitleSubscriptionPrefix)\(paneId)")
    }

    /// Host-wide session digest subscription used only by the shared view stream.
    /// The value changes on create/kill/rename even when no window event fires,
    /// giving the multiplexer an event-driven reconcile source instead of polling.
    /// Each session's window ids are in it too, in index order: `swap-window` sends
    /// no notification at all, and this value changing is the only report of it.
    static let sessionDigestSubscriptionName = "cmux_sessions"

    ///
    /// The target is empty, which subscribes on the attached session. A pane target only reports
    /// while that pane exists, and pane ids are never reused: measured on tmux 3.7b, a `%0`
    /// subscription on a server whose first pane is gone reports nothing for a session created
    /// or renamed, while the empty target reports both.
    ///
    /// The comma in the session loop gives the attached session (the view itself) an empty
    /// entry. The window loop has no comma, so it lists every window, the current one included.
    static var sessionDigestSubscriptionCommand: String {
        "refresh-client -B '\(sessionDigestSubscriptionName)::"
            + "#{S:#{session_id}=#{session_name}:#{W:#{window_id}.}|,}'"
    }

    /// The attached session's window ids in index order, used by a stream attached to one
    /// session. tmux reports `swap-window` to no client, so without this a swap made on the
    /// host never reached the tabs.
    static let windowOrderSubscriptionName = "cmux_order"

    static var windowOrderSubscriptionCommand: String {
        "refresh-client -B '\(windowOrderSubscriptionName)::#{W:#{window_id}.}'"
    }

    /// The window ids in a ``windowOrderSubscriptionName`` value (`@3.@1.@2.`), in order.
    nonisolated static func windowIds(inOrderDigest value: String) -> [Int] {
        value.split(separator: ".").compactMap { RemoteTmuxControlStreamParser.id($0, sigil: "@") }
    }

    /// Subscribes to the stream's order digest: the host-wide session digest on the shared
    /// view stream, the attached session's window order on any other.
    func subscribeSessionDigest() {
        guard !sessionDigestSubscribed else { return }
        sessionDigestSubscribed = true
        send(isSharedViewStream ? Self.sessionDigestSubscriptionCommand : Self.windowOrderSubscriptionCommand)
    }

    /// The attach block drained: read the window list and subscribe to the order digest. The
    /// shared view stream subscribes first; a per-session stream subscribes
    /// after its window list, so the list stays the first reply that stream waits for.
    func requestWindowsAndSubscribeAfterAttach() {
        if isSharedViewStream { subscribeSessionDigest() }
        requestWindows()
        if !isSharedViewStream { subscribeSessionDigest() }
        subscribeClientRoster()
        subscribeLastClient()
    }

    /// A ``windowOrderSubscriptionName`` push. The session's windows changed order with no
    /// window notification (a `swap-window`), or tmux is reporting the first value. Only an
    /// order that differs from the published one needs the window list read again.
    func handleWindowOrderDigest(_ value: String) {
        guard !isSharedViewStream, Self.windowIds(inOrderDigest: value) != windowOrder else { return }
        record("window-order-changed")
        requestWindows()
    }

    /// `%window-close`: the window is still in this client's session, so its tab stays. The
    /// unlink may have moved it (a `move-window` links it at a new index first), and the
    /// window list is what says where it is now.
    func handleWindowUnlinkedElsewhere(windowId: Int) {
        record("window-unlinked-elsewhere @\(windowId)")
        requestWindows()
    }

    func unsubscribeSessionDigest() {
        guard sessionDigestSubscribed else { return }
        sessionDigestSubscribed = false
        let name = isSharedViewStream ? Self.sessionDigestSubscriptionName : Self.windowOrderSubscriptionName
        send("refresh-client -B \(name)")
    }

    /// Subscribes to live changes of `paneId`'s expanded `pane-border-format`
    /// (see ``headerSubscriptionPrefix``). The pane-rects fetch seeds the
    /// initial label; this keeps it current between layout events. Quoting is
    /// load-bearing — see ``panePathSubscriptionCommand(paneId:)``.
    func subscribePaneHeader(paneId: Int) {
        send("refresh-client -B \"\(Self.headerSubscriptionPrefix)\(paneId):%\(paneId):#{T:pane-border-format}\"")
    }

    func unsubscribePaneHeader(paneId: Int) {
        send(
            "refresh-client -B \(Self.headerSubscriptionPrefix)\(paneId)"
                + " -B \(Self.paneTitleSubscriptionPrefix)\(paneId)"
        )
    }

    /// The exact `refresh-client -B` line for a pane's hook-published agent status.
    static func paneAgentSubscriptionCommand(paneId: Int) -> String {
        "refresh-client -B \"\(agentSubscriptionPrefix)\(paneId):%\(paneId):#{@cmux_agent}\""
    }

    /// Subscribes to the pane user option written by remote Claude/Codex hooks.
    func subscribePaneAgent(paneId: Int) {
        send(Self.paneAgentSubscriptionCommand(paneId: paneId))
    }

    /// Removes a pane's agent-status and request subscriptions after the pane leaves the mirror.
    func unsubscribePaneAgent(paneId: Int) {
        send("refresh-client -B \(Self.agentSubscriptionPrefix)\(paneId) -B \(Self.paneRequestSubscriptionPrefix)\(paneId)")
    }

    /// Format for close-time activity queries: the pane id (for cache refresh and
    /// multi-pane correlation) plus the same `alternate_on`/`pane_current_command`
    /// pair the reflow subscription streams. Quoted by the command builders — see
    /// ``panePathSubscriptionCommand(paneId:)`` for why the quoting is load-bearing.
    static let activityQueryFormat = "#{pane_id}\(PaneForegroundState.fieldSeparator)"
        + "#{alternate_on}\(PaneForegroundState.fieldSeparator)#{pane_current_command}"



    /// One-shot query of a pane's working directory (`pane_current_path`),
    /// delivered to the cwd observers. Guarantees an initial folder for the
    /// mirrored tab even on tmux builds without control-mode subscriptions.
    func requestPanePath(paneId: Int) {
        sendInternal(
            "display-message -p -t %\(paneId) -F \"#{pane_current_path}\"",
            kind: .panePath(paneId)
        )
    }


    /// The exact `refresh-client -B` line that subscribes `paneId`'s working
    /// directory. The `name:target:format` argument MUST stay double-quoted:
    /// tmux's command parser rejects an unquoted `#{…}` mid-argument with
    /// `parse error: syntax error` (verified on tmux 3.6a), and because the
    /// result FIFO drops `%error` blocks the subscription would silently never
    /// exist — the mirrored tab's folder would just never update.
    static func panePathSubscriptionCommand(paneId: Int) -> String {
        "refresh-client -B \"\(cwdSubscriptionPrefix)\(paneId):%\(paneId):#{pane_current_path}\""
    }


    /// Subscribes to live `pane_current_path` changes for `paneId` via tmux
    /// control-mode `refresh-client -B`, so a remote `cd` updates the mirrored
    /// tab's folder without polling. tmux emits the value once on subscribe and
    /// again on every change as `%subscription-changed cmux_cwd_<paneId> … : <path>`.
    /// Best-effort: on tmux builds that don't support subscriptions the command is
    /// a no-op and ``requestPanePath(paneId:)`` still supplies the initial folder.
    func subscribePanePath(paneId: Int) {
        send(Self.panePathSubscriptionCommand(paneId: paneId))
    }


    /// Removes the live `pane_current_path` subscription for `paneId` (issued once
    /// the pane is gone). tmux also drops a dead pane's subscriptions on its own;
    /// this keeps the client's subscription set tidy across split/close churn.
    func unsubscribePanePath(paneId: Int) {
        send("refresh-client -B \(Self.cwdSubscriptionPrefix)\(paneId)")
    }


    /// One-shot query of a pane's reflow classification (`#{alternate_on}` +
    /// `#{pane_current_command}`), delivered to the reflow observers. This is the
    /// REQUIRED initial classifier — `subscribePaneReflow` only guarantees *live*
    /// updates, and on tmux builds where the `-B` subscription doesn't deliver this
    /// combined value the surface would otherwise stay at its safe no-reflow default
    /// forever (shells never reflow). Mirrors ``requestPanePath(paneId:)`` exactly
    /// (a `display-message` always works where a subscription might not).
    func requestPaneReflow(paneId: Int) {
        sendInternal(
            "display-message -p -t %\(paneId) -F \""
                + "#{alternate_on}\(PaneForegroundState.fieldSeparator)#{pane_current_command}\"",
            kind: .paneReflow(paneId)
        )
    }


    /// Classifies a raw `#{alternate_on}|#{pane_current_command}` value (from the
    /// one-shot query or a live subscription), records it as the pane's foreground
    /// state (for the close-confirmation check), and emits the no-reflow decision.
    /// No-reflow when on the alternate screen OR the foreground command isn't a known
    /// plain shell; defaults to no-reflow on an empty/unparseable value (safe).
    func classifyAndEmitReflow(paneId: Int, rawValue: String, source: String) {
        let state = PaneForegroundState(rawValue: rawValue)
        paneForegroundStates[paneId] = state
        let noReflow = state.suppressesReflow
        #if DEBUG
        cmuxDebugLog(
            "remote.reflow.classify pane=\(paneId) src=\(source) raw=\"\(rawValue.trimmingCharacters(in: .whitespacesAndNewlines))\" "
                + "alt=\(state.alternateOn ? 1 : 0) cmd=\"\(state.command)\" noReflow=\(noReflow ? 1 : 0)"
        )
        #endif
        observers.emitPaneReflow(paneId, noReflow)
    }


    /// The exact `refresh-client -B` line that subscribes `paneId`'s foreground
    /// classification. Same quoting requirement as
    /// ``panePathSubscriptionCommand(paneId:)`` — unquoted, tmux rejects the
    /// `#{…}` with a (silently dropped) parse error and the live classification
    /// never arrives, so a pane that starts a command after its seed keeps its
    /// stale idle-shell state and the close confirmation never fires.
    static func paneReflowSubscriptionCommand(paneId: Int) -> String {
        "refresh-client -B \"\(reflowSubscriptionPrefix)\(paneId):%\(paneId):"
            + "#{alternate_on}\(PaneForegroundState.fieldSeparator)#{pane_current_command}\""
    }


    /// Subscribes to live reflow-classification changes for `paneId` via tmux
    /// control-mode `refresh-client -B`. The subscribed value is
    /// `#{alternate_on}|#{pane_current_command}`; tmux emits it once on subscribe
    /// and again whenever it changes, so a pane that switches between a plain shell
    /// and an inline TUI (e.g. bash → node when claude launches) is reclassified
    /// without polling. The mirror surface uses this to decide whether to reflow its
    /// primary screen on resize (shells reflow; alt-screen / inline-TUI panes do
    /// not), and the close confirmation uses it to track the active foreground
    /// command. Best-effort: on tmux builds without subscriptions this is a no-op and
    /// the surface keeps its safe no-reflow default. See ``subscriptionChanged``
    /// handling for the parse, and ``PaneForegroundState/plainShellCommands`` for the policy.
    func subscribePaneReflow(paneId: Int) {
        send(Self.paneReflowSubscriptionCommand(paneId: paneId))
    }

    /// All five live subscriptions (reflow, cwd, header, title, agent) for a pane in ONE
    /// `refresh-client`. tmux accepts multiple `-B` directives per command,
    /// so this is exactly equivalent to four separate sends but costs
    /// one FIFO slot instead of four. Under rapid pane churn the per-pane
    /// subscription sends dominate the command stream, and collapsing 4→1
    /// keeps the FIFO from backing up faster than tmux drains it.
    func subscribePaneAll(paneId: Int) {
        send(
            "refresh-client"
                + " -B \"\(Self.reflowSubscriptionPrefix)\(paneId):%\(paneId):"
                + "#{alternate_on}\(PaneForegroundState.fieldSeparator)#{pane_current_command}\""
                + " -B \"\(Self.cwdSubscriptionPrefix)\(paneId):%\(paneId):#{pane_current_path}\""
                + " -B \"\(Self.headerSubscriptionPrefix)\(paneId):%\(paneId):#{T:pane-border-format}\""
                + " -B \"\(Self.paneTitleSubscriptionPrefix)\(paneId):%\(paneId):\(Self.paneTitleMetadataFormat)\""
                + " -B \"\(Self.agentSubscriptionPrefix)\(paneId):%\(paneId):#{@cmux_agent}\""
                + " -B \"\(Self.paneRequestSubscriptionPrefix)\(paneId):%\(paneId):#{@cmux_request}\""
        )
    }


    /// Removes the live reflow-classification subscription for `paneId` (issued once
    /// the pane is gone), mirroring ``unsubscribePanePath(paneId:)``.
    func unsubscribePaneReflow(paneId: Int) {
        send("refresh-client -B \(Self.reflowSubscriptionPrefix)\(paneId)")
    }


    /// The exact `refresh-client -B` line that subscribes `windowId`'s
    /// `pane-border-status`. Same load-bearing quoting as
    /// ``panePathSubscriptionCommand(paneId:)``.
    static func windowBorderStatusSubscriptionCommand(windowId: Int) -> String {
        "refresh-client -B \"\(borderStatusSubscriptionPrefix)\(windowId):@\(windowId):#{pane-border-status}\""
    }


    /// Subscribes to live `pane-border-status` changes for `windowId` — the only
    /// layout input tmux mutates silently. See
    /// ``RemoteTmuxControlConnection/borderStatusSubscriptionPrefix`` for why a
    /// subscription is the only event-driven way to see it.
    func subscribeWindowBorderStatus(windowId: Int) {
        send(Self.windowBorderStatusSubscriptionCommand(windowId: windowId))
    }


    /// Removes `windowId`'s `pane-border-status` subscription (issued once the
    /// window is gone), mirroring ``unsubscribePanePath(paneId:)``.
    func unsubscribeWindowBorderStatus(windowId: Int) {
        send("refresh-client -B \(Self.borderStatusSubscriptionPrefix)\(windowId)")
        borderStatusByWindow.removeValue(forKey: windowId)
    }

    /// The `refresh-client -B` line that subscribes `windowId`'s `#{T:status-left}`,
    /// `#{T:status-right}` and `#{status-style}` (BACKLOG 3 and 10; review F91), one line for
    /// all three so it takes one reply slot.
    /// Same quoting as ``windowBorderStatusSubscriptionCommand(windowId:)``.
    static func windowStatusLineSubscriptionCommand(windowId: Int) -> String {
        return "refresh-client"
            + " -B \"\(statusLeftSubscriptionPrefix)\(windowId):@\(windowId):#{T:status-left}\""
            + " -B \"\(statusRightSubscriptionPrefix)\(windowId):@\(windowId):#{T:status-right}\""
            + " -B \"\(statusStyleSubscriptionPrefix)\(windowId):@\(windowId):#{status-style}\""
    }

    /// Subscribes to `windowId`'s status line. Issued with the window's `pane-border-status`
    /// watch, so it shares that watch's lifecycle: once per window, again after a reconnect.
    func subscribeWindowStatusLine(windowId: Int) {
        send(Self.windowStatusLineSubscriptionCommand(windowId: windowId))
    }

    /// Removes `windowId`'s status-line subscriptions and forgets its status line.
    func unsubscribeWindowStatusLine(windowId: Int) {
        send("refresh-client -B \(Self.statusLeftSubscriptionPrefix)\(windowId)"
            + " -B \(Self.statusRightSubscriptionPrefix)\(windowId)"
            + " -B \(Self.statusStyleSubscriptionPrefix)\(windowId)")
        if statusLines.removeWindow(windowId) {
            observers.emitStatusLineChanged(windowId)
        }
    }

    /// The status line tmux last reported for `windowId` (``RemoteTmuxSessionSource``).
    func statusLine(forWindow windowId: Int) -> RemoteTmuxStatusLine? {
        statusLines.line(forWindow: windowId)
    }


    /// The `list-panes` line behind ``queryWindowActivity(windowId:completion:)``.
    static func windowActivityQueryCommand(windowId: Int) -> String {
        "list-panes -t @\(windowId) -F \"\(activityQueryFormat)\""
    }


    /// The `display-message` line behind ``queryPaneActivity(paneId:completion:)``.
    static func paneActivityQueryCommand(paneId: Int) -> String {
        "display-message -p -t %\(paneId) -F \"\(activityQueryFormat)\""
    }


    /// Live, close-time query of every pane's foreground state in `windowId`.
    /// tmux evaluates `pane_current_command` AT QUERY TIME, so a command started
    /// the instant before ⌘W is already visible — unlike the `%subscription-changed`
    /// cache, which tmux only re-checks about once a second. Results also refresh
    /// ``paneForegroundStates`` so the synchronous consumers (batch close,
    /// workspace close, quit warning) get the freshness for free. `completion` is
    /// called exactly once, on the main actor; `nil` means the query could not be
    /// issued or the stream reset first (caller falls back to the cache).
    func queryWindowActivity(windowId: Int, completion: @escaping ([Int: PaneForegroundState]?) -> Void) {
        sendActivityQuery(Self.windowActivityQueryCommand(windowId: windowId), completion: completion)
    }


    /// Single-pane variant of ``queryWindowActivity(windowId:completion:)``, for
    /// the multi-pane mirror's pane-header ✕ close.
    func queryPaneActivity(paneId: Int, completion: @escaping ([Int: PaneForegroundState]?) -> Void) {
        sendActivityQuery(Self.paneActivityQueryCommand(paneId: paneId), completion: completion)
    }


    func sendActivityQuery(
        _ command: String, completion: @escaping ([Int: PaneForegroundState]?) -> Void
    ) {
        guard connectionState == .connected else {
            completion(nil)
            return
        }
        let token = UUID()
        activityQueryCompletions[token] = completion
        guard sendInternal(command, kind: .activityQuery(token)) else {
            // The stream could not accept the query, so no result can correlate.
            // Fail now and let the close decision proceed on the cached state.
            activityQueryCompletions.removeValue(forKey: token)?(nil)
            return
        }
    }


    /// Parses one activity-query line (``activityQueryFormat``):
    /// `%<paneId>|<alternate_on>|<pane_current_command>`. `nil` for an
    /// unparseable line — the caller treats that pane as unclassified.
    /// `maxSplits: 1` is deliberate (NOT 2): this strips only the `%paneId`
    /// prefix, and ``PaneForegroundState/init(rawValue:)`` applies its own
    /// `maxSplits: 1` for the second field — so a `|` inside a command name
    /// stays in the command instead of truncating it.
    static func parseActivityQueryLine(_ line: String) -> (paneId: Int, state: PaneForegroundState)? {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(
            separator: PaneForegroundState.fieldSeparator, maxSplits: 1, omittingEmptySubsequences: false
        )
        guard parts.count == 2,
              let paneId = RemoteTmuxControlStreamParser.id(parts[0], sigil: "%") else { return nil }
        return (paneId, PaneForegroundState(rawValue: String(parts[1])))
    }


    /// Fails every in-flight activity query — called whenever the control stream
    /// becomes unusable (reconnect begins, deliberate stop, genuine `%exit`), so
    /// a pending close decision falls back to the cached classification.
    func failPendingActivityQueries() {
        if !activityQueryCompletions.isEmpty {
            let completions = Array(activityQueryCompletions.values)
            activityQueryCompletions.removeAll()
            for completion in completions { completion(nil) }
        }
        // Raw-line queries share the stream's fate: fail them here too so a
        // coordinator awaiting a reorder/quit verification never hangs on reset.
        if !rawQueryCompletions.isEmpty || !rawQueryTimeoutTasks.isEmpty {
            for task in rawQueryTimeoutTasks.values { task.cancel() }
            rawQueryTimeoutTasks.removeAll()
            let completions = Array(rawQueryCompletions.values)
            rawQueryCompletions.removeAll()
            for completion in completions { completion(.unanswered) }
        }
    }

    /// Sends `command` and awaits its `%end` reply lines, giving up after `timeout`
    /// seconds instead of awaiting forever. Only callers that pass
    /// `reconnectOnTimeout` drop and re-establish the control stream on timeout;
    /// others just resolve this one query so a slow quit/new-workspace command does
    /// not flap an otherwise healthy stream.
    ///
    /// A `%error` reply is reported as `.error`, separately from `.unanswered`. The
    /// two say opposite things about the stream: the server that answers `%error`
    /// is talking to us, so retrying and then reconnecting on its account throws
    /// away a healthy stream over one rejected command.
    func queryOutcomeWithTimeout(
        _ command: String,
        timeout: Double,
        reconnectOnTimeout: Bool = false
    ) async -> RemoteTmuxRawQueryOutcome {
        await withCheckedContinuation { (continuation: CheckedContinuation<RemoteTmuxRawQueryOutcome, Never>) in
            guard connectionState == .connected else {
                continuation.resume(returning: .unanswered)
                return
            }
            let token = UUID()
            rawQueryCompletions[token] = { outcome in
                continuation.resume(returning: outcome)
            }
            guard sendInternal(command, kind: .rawQuery(token)) else {
                rawQueryCompletions.removeValue(forKey: token)?(.unanswered)
                return
            }
            rawQueryTimeoutTasks[token] = Task { @MainActor [weak self] in
                await RemoteTmuxRetryDelay.wait(milliseconds: Int(max(0, timeout) * 1_000))
                guard !Task.isCancelled, let self,
                      let completion = self.rawQueryCompletions.removeValue(forKey: token) else { return }
                self.rawQueryTimeoutTasks.removeValue(forKey: token)
                if reconnectOnTimeout { self.beginReconnecting() }
                completion(.unanswered)
            }
        }
    }

    /// ``queryOutcomeWithTimeout(_:timeout:reconnectOnTimeout:)`` for callers that
    /// treat a rejected command and an unanswered one the same way.
    func queryWithTimeout(
        _ command: String,
        timeout: Double,
        reconnectOnTimeout: Bool = false
    ) async -> [String]? {
        await queryOutcomeWithTimeout(
            command, timeout: timeout, reconnectOnTimeout: reconnectOnTimeout
        ).lines
    }
}

extension RemoteTmuxControlConnection {
    /// The commands that answer a pane request: the reply in the pane option `@cmux_reply`,
    /// then a signal on the channel the command waits on (`tmux wait-for`) (BACKLOG 9a).
    static func paneReplyCommands(paneId: Int, reply: RemoteTmuxPaneReply) -> [String] {
        // The reply is one JSON line (JSONSerialization escapes line breaks), single-quoted
        // for tmux's parser; the id is limited to characters safe in a channel name.
        [
            "set-option -p -t %\(paneId) @cmux_reply \(RemoteTmuxHost.shellSingleQuoted(reply.optionValue))",
            "wait-for -S \(RemoteTmuxPaneReply.waitChannel(id: reply.id))",
        ]
    }

    /// Marks every pane the connection knows now as possibly holding a request an earlier
    /// command left behind: at the attach's first window list and at a reconnect (review F134).
    /// A pane whose first report already came is left alone.
    func markPaneRequestsPossiblyStale() {
        for window in windowsByID.values {
            paneRequestPossiblyStale.formUnion(window.paneIDsInOrder.filter { !paneRequestPrimed.contains($0) })
        }
    }

    /// One report of a pane's `@cmux_request`. For a pane known at the attach or a reconnect,
    /// the first report after subscribing may be a value an earlier command left behind, so it
    /// only primes the pane; a pane created later takes its first report like any other (review
    /// F134). A value that is a valid request with a new id goes to the request observers; an
    /// empty value (the command cleared it), an invalid one, or a repeated id is ignored.
    func handlePaneRequestReport(paneId: Int, value: String) {
        if paneRequestPrimed.insert(paneId).inserted, paneRequestPossiblyStale.remove(paneId) != nil {
            if let request = RemoteTmuxPaneRequest(optionValue: value) {
                lastPaneRequestID[paneId] = request.id
            }
            return
        }
        // A value set for a window, a session or globally is reported in every pane; only the
        // pane the request names takes it (review F108).
        guard let request = RemoteTmuxPaneRequest(optionValue: value), request.pane == "%\(paneId)",
              lastPaneRequestID[paneId] != request.id
        else { return }
        lastPaneRequestID[paneId] = request.id
        if let other = lastClientKnownValue, !other.isEmpty, other != Self.lastClientToken {
            // Another app was typed in last, so it should open the file (Q-V3). This app takes
            // the request only if that app has not answered once the grace period is over.
            record("pane-request %\(paneId) \(request.verb.rawValue) id=\(request.id) waits for \(other)")
            deferPaneRequest(paneId: paneId, request: request)
            return
        }
        // A newer request from the pane replaces one still held for another app.
        deferredPaneRequestTasks.removeValue(forKey: paneId)?.cancel()
        record("pane-request %\(paneId) \(request.verb.rawValue) id=\(request.id)")
        observers.emitPaneRequest(paneId, request)
    }
}

// MARK: - The app used last (Q-V3)

extension RemoteTmuxControlConnection {
    /// This app's mark in `@cmux_last_client`. One per app process, so every connection of this
    /// app to a server carries the same mark, and a request in any session this app mirrors
    /// counts as this app's.
    nonisolated static let lastClientToken = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    /// The server-wide user option that names the app the owner typed in last.
    nonisolated static let lastClientOption = "@cmux_last_client"
    /// The session-level subscription to ``lastClientOption``. tmux reports the subscriptions
    /// that changed in one tick in name order, and this name sorts before
    /// ``paneRequestSubscriptionPrefix``, so a mark set before a command ran is always seen
    /// before that command's request.
    nonisolated static let lastClientSubscriptionName = "cmux_lastc"
    /// The command that subscribes to ``lastClientOption``.
    nonisolated static let lastClientSubscriptionCommand =
        "refresh-client -B '\(lastClientSubscriptionName)::#{\(lastClientOption)}'"
    /// How long a request waits when another app was used last, before this app takes it. That
    /// app answers within about a second; the command waits 10.
    nonisolated static let lastClientGraceMilliseconds = 3_000

    /// Marks this app as the one typed in last, before keystrokes go to tmux. Sent only when
    /// tmux's last report named another app (or none), so typing costs one extra command per
    /// switch between apps, not one per key.
    func claimLastClientIfNeeded() {
        guard lastClientKnownValue != Self.lastClientToken else { return }
        guard sendInternal("set-option -g \(Self.lastClientOption) \(Self.lastClientToken)", kind: .other) else { return }
        lastClientKnownValue = Self.lastClientToken
    }

    /// Subscribes to ``lastClientOption``; the first report is its current value.
    func subscribeLastClient() {
        lastClientKnownValue = nil
        send(Self.lastClientSubscriptionCommand)
    }

    /// One report of ``lastClientOption``.
    func handleLastClientReport(_ value: String) {
        lastClientKnownValue = value
        record("last-client \(value == Self.lastClientToken ? "this app" : value.isEmpty ? "none" : "another app")")
    }

    /// The one read that says whether a waiting request is still unanswered: the pane carries no
    /// reply and still holds the request with this id. tmux evaluates both in one command, so no
    /// answer can land between them. Request ids are limited to `A-Z a-z 0-9 - _`.
    static func paneRequestTakeoverQuery(paneId: Int, id: String) -> String {
        "display-message -p -t %\(paneId) '#{&&:#{==:#{@cmux_reply},},#{m:*\(id)*,#{@cmux_request}}}'"
    }

    /// Whether ``paneRequestTakeoverQuery(paneId:id:)`` found the request still waiting.
    static func paneRequestTakeoverAllowed(_ lines: [String]?) -> Bool {
        lines?.first?.trimmingCharacters(in: .whitespaces) == "1"
    }

    /// Holds `request` for the grace period, then takes it if it is still unanswered. A later
    /// request from the same pane replaces the held one.
    func deferPaneRequest(paneId: Int, request: RemoteTmuxPaneRequest) {
        deferredPaneRequestTasks[paneId]?.cancel()
        deferredPaneRequestTasks[paneId] = Task { @MainActor [weak self] in
            await RemoteTmuxRetryDelay.wait(milliseconds: Self.lastClientGraceMilliseconds)
            guard !Task.isCancelled, let self else { return }
            let lines = await self.queryWithTimeout(
                Self.paneRequestTakeoverQuery(paneId: paneId, id: request.id), timeout: 2
            )
            guard !Task.isCancelled else { return }
            self.deferredPaneRequestTasks[paneId] = nil
            guard Self.paneRequestTakeoverAllowed(lines), self.lastPaneRequestID[paneId] == request.id else {
                self.record("pane-request %\(paneId) id=\(request.id) answered elsewhere")
                return
            }
            self.record("pane-request %\(paneId) \(request.verb.rawValue) id=\(request.id) taken after the grace")
            self.observers.emitPaneRequest(paneId, request)
        }
    }

    /// Drops every held request (the connection stopped, or the panes left).
    func cancelDeferredPaneRequests(keeping paneIDs: Set<Int> = []) {
        for (paneId, task) in deferredPaneRequestTasks where !paneIDs.contains(paneId) {
            task.cancel()
            deferredPaneRequestTasks[paneId] = nil
        }
    }
}
