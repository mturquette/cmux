import AppKit
import CmuxSettings
import CmuxTerminalCore
import CryptoKit
import Darwin
import Foundation

/// Opens a file named by a link in an ssh or et tmux mirror pane.
///
/// The link names a file on the mirror's host, so it is resolved there (the pane's
/// tmux directory and the remote home, never this Mac's disk), fetched over the
/// mirror's shared ssh connection, checked, stored as a private read-only copy, and
/// opened in cmux's viewer as a remote copy (BACKLOG 8). Every failure is reported
/// with its reason and opens nothing.
///
/// One fetch runs per pane: a new click on the same pane cancels the previous one,
/// so a slow fetch never piles up on the connection the pane's typing uses.
@MainActor
final class RemoteTmuxMirrorFileOpener {
    /// What presenting a fetched copy produced.
    enum Presentation {
        /// A Markdown viewer, which is marked as a remote copy.
        case markdown(MarkdownPanel)
        /// Another cmux viewer (a file preview, for example).
        case other
        /// Nothing could show the file.
        case failed
    }

    /// The subfolder of the preview folder that holds mirror copies; the cache rule applies
    /// only inside it, so `cmux ssh` previews in the same folder are left to their own cleanup.
    static let copiesFolderName = "tmux-mirror"

    private let fetcher: any RemoteTmuxMirrorFileFetching
    private let cacheDirectory: URL
    private let defaults: UserDefaults
    private let byteLimit: Int64
    private let cacheByteLimit: Int64
    private let cacheMaximumAge: TimeInterval
    private let now: () -> Date
    private let sourceLookup: @MainActor (Workspace, UUID) -> RemoteTmuxMirrorFileSource?
    private let directoryLookup: @MainActor (Workspace, UUID) -> String?
    /// Opens the local copy; the last argument says whether its tab takes focus (Q-V4).
    private let present: @MainActor (Workspace, UUID, String, Bool) -> Presentation
    private let report: @MainActor (Error, UUID) -> Void
    private let requiresSelectedWorkspace: Bool
    private let isWorkspaceSelected: @MainActor (Workspace) -> Bool

    private var tasks: [UUID: (id: UUID, task: Task<Void, Never>)] = [:]
    private var homes: [String: String] = [:]
    /// Copies shown in a viewer right now, which the cache sweep keeps.
    private var openCopies: [String: WeakMarkdownPanel] = [:]

    /// - Parameters:
    ///   - fetcher: Runs the remote side; ``RemoteTmuxMirrorSSHFileFetcher`` in the app.
    ///   - cacheDirectory: The folder `cmux ssh` clicks already use (Q-L2).
    ///   - byteLimit: Larger files are refused (Q-L4).
    ///   - cacheByteLimit, cacheMaximumAge: The cleanup rule for copies (Q-L2).
    ///   - sourceLookup, directoryLookup: The pane's connection and tmux directory.
    ///   - present: Opens the local copy in cmux; ``presentInCmux`` in the app.
    ///   - report: Shows a failure; ``postNotification`` in the app.
    ///   - requiresSelectedWorkspace: Whether a fetch that ends after the person
    ///     left the workspace opens nothing, as `cmux ssh` clicks behave.
    ///   - isWorkspaceSelected: Whether the person is in the workspace now.
    init(
        fetcher: any RemoteTmuxMirrorFileFetching,
        cacheDirectory: URL,
        defaults: UserDefaults,
        byteLimit: Int64 = RemoteTmuxMirrorFileOpenRefusal.byteLimit,
        cacheByteLimit: Int64 = 200 * 1024 * 1024,
        cacheMaximumAge: TimeInterval = 24 * 3600,
        now: @escaping () -> Date = Date.init,
        sourceLookup: @escaping @MainActor (Workspace, UUID) -> RemoteTmuxMirrorFileSource? = { workspace, surfaceID in
            workspace.remoteTmuxMirrorFileSource(surfaceID: surfaceID)
        },
        directoryLookup: @escaping @MainActor (Workspace, UUID) -> String? = { workspace, surfaceID in
            workspace.remoteTmuxMirrorPaneDirectory(surfaceID: surfaceID)
        },
        present: @escaping @MainActor (Workspace, UUID, String, Bool) -> Presentation = RemoteTmuxMirrorFileOpener.presentInCmux,
        report: @escaping @MainActor (Error, UUID) -> Void,
        requiresSelectedWorkspace: Bool = true,
        isWorkspaceSelected: @escaping @MainActor (Workspace) -> Bool = { workspace in
            guard let selected = workspace.owningTabManager?.selectedTabId else { return true }
            return selected == workspace.id
        }
    ) {
        self.fetcher = fetcher
        self.cacheDirectory = cacheDirectory
        self.defaults = defaults
        self.byteLimit = byteLimit
        self.cacheByteLimit = cacheByteLimit
        self.cacheMaximumAge = cacheMaximumAge
        self.now = now
        self.sourceLookup = sourceLookup
        self.directoryLookup = directoryLookup
        self.present = present
        self.report = report
        self.requiresSelectedWorkspace = requiresSelectedWorkspace
        self.isWorkspaceSelected = isWorkspaceSelected
    }

    /// The opener the app uses: ssh over the mirror's connection, the `cmux ssh`
    /// preview folder, and failures shown as notifications.
    static func live() -> RemoteTmuxMirrorFileOpener {
        RemoteTmuxMirrorFileOpener(
            fetcher: RemoteTmuxMirrorSSHFileFetcher(),
            cacheDirectory: FileManager.default.temporaryDirectory
                .appendingPathComponent("cmux-remote-terminal-previews", isDirectory: true),
            defaults: .standard,
            report: { error, surfaceID in
                if TerminalUploadFailureNotification.post(
                    error: error, surfaceId: surfaceID, kind: .remoteFileOpen
                ) == .unavailable {
                    NSSound.beep()
                }
            }
        )
    }

    /// Starts opening the file `tokens` names in the pane `surfaceID`.
    ///
    /// - Returns: false when the pane is not an ssh or et mirror pane, so the caller
    ///   routes the click as usual; true when this opener took it, whatever happens.
    @discardableResult
    func open(workspace: Workspace, surfaceID: UUID, tokens: [String]) -> Bool {
        let resolver = RemoteTerminalPathResolver()
        let tokens = tokens.filter { resolver.isFileReference($0) }
        guard !tokens.isEmpty, let source = sourceLookup(workspace, surfaceID) else { return false }
        let settings = FileRouteSettingsStore(defaults: defaults)
        guard settings.supportedFileRouteEnabled
                || (settings.markdownRouteEnabled
                    && tokens.contains { FileRouteSettingsStore.isMarkdownPath($0.trimmingTrailingTerminalPunctuation()) })
        else { return true }
        tasks[surfaceID]?.task.cancel()
        if let refusal = source.refusal {
            report(refusal, surfaceID)
            return true
        }
        start(workspace: workspace, surfaceID: surfaceID, tokens: tokens, source: source, isRefresh: false)
        return true
    }

    /// Starts opening `path`, an absolute path on the mirror's host, for a command run in the
    /// pane `surfaceID` (`cmux markdown open`, BACKLOG 9a). The command asked for this file
    /// explicitly, so the click-routing settings do not apply; every other rule (Q-L1 to Q-L5)
    /// does.
    ///
    /// - Returns: false when the pane is not an ssh or et mirror pane.
    @discardableResult
    func openRequested(workspace: Workspace, surfaceID: UUID, path: String, focus: Bool = false) -> Bool {
        guard let source = sourceLookup(workspace, surfaceID) else { return false }
        tasks[surfaceID]?.task.cancel()
        if let refusal = source.refusal {
            report(refusal, surfaceID)
            return true
        }
        // The command was told the file is on its way, so it opens even if the person has
        // moved to another workspace meanwhile (review F109).
        start(workspace: workspace, surfaceID: surfaceID, tokens: [path], source: source, isRefresh: false, requested: true, focus: focus)
        return true
    }

    /// Waits for every fetch started so far to finish.
    func waitUntilIdle() async {
        while let entry = tasks.values.first {
            await entry.task.value
        }
    }

    // MARK: - Fetch

    private func start(
        workspace: Workspace,
        surfaceID: UUID,
        tokens: [String],
        source: RemoteTmuxMirrorFileSource,
        isRefresh: Bool,
        requested: Bool = false,
        focus: Bool = true
    ) {
        tasks[surfaceID]?.task.cancel()
        let requestID = UUID()
        let directory = directoryLookup(workspace, surfaceID)
        let task = Task { [weak self, weak workspace] in
            defer {
                if self?.tasks[surfaceID]?.id == requestID {
                    self?.tasks.removeValue(forKey: surfaceID)
                }
            }
            guard let self, let workspace else { return }
            do {
                let copy = try await self.fetchCopy(tokens: tokens, directory: directory, source: source)
                try Task.checkCancellation()
                guard self.isStillCurrent(
                    workspace: workspace, surfaceID: surfaceID, source: source, isRefresh: isRefresh, requested: requested
                ) else {
                    try? FileManager.default.removeItem(atPath: copy.localPath)
                    if self.sourceLookup(workspace, surfaceID)?.connectionState != .connected {
                        throw RemoteTmuxMirrorFileOpenRefusal.mirrorNotConnected(host: source.hostName)
                    }
                    return
                }
                self.show(copy, workspace: workspace, surfaceID: surfaceID, source: source, focus: focus)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                self.report(error, surfaceID)
            }
        }
        tasks[surfaceID] = (requestID, task)
    }

    private struct Copy {
        let localPath: String
        let remotePath: String
    }

    private func fetchCopy(
        tokens: [String],
        directory: String?,
        source: RemoteTmuxMirrorFileSource
    ) async throws -> Copy {
        let link = tokens.first ?? ""
        let needsHome = tokens.contains {
            let token = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return token.hasPrefix("~") || token.hasPrefix("\"~") || token.hasPrefix("'~")
        }
        var home: String?
        if needsHome {
            if let known = homes[source.connectionHash] {
                home = known
            } else {
                let fetched = try await fetcher.homeDirectory(of: source)
                homes[source.connectionHash] = fetched
                home = fetched
            }
        }
        let candidates = RemoteTerminalPathResolver().candidates(
            tokens: tokens,
            workingDirectory: directory,
            homeDirectory: home,
            remoteHost: source.hostName
        )
        guard !candidates.isEmpty else {
            throw RemoteTmuxMirrorFileOpenRefusal.noRemotePath(host: source.hostName, link: link)
        }

        let fileManager = FileManager()
        let copiesFolder = cacheDirectory.appendingPathComponent(Self.copiesFolderName, isDirectory: true)
        let sweeper = RemoteFilePreviewCacheSweeper(
            directory: copiesFolder,
            maximumAge: cacheMaximumAge,
            byteLimit: cacheByteLimit,
            now: now(),
            fileManager: fileManager
        )
        let namespace = copiesFolder.appendingPathComponent(Self.digest("mirror\u{1f}" + source.connectionHash))
        guard [cacheDirectory, copiesFolder, namespace].allSatisfy(sweeper.folderIsSafe) else {
            throw RemoteTmuxMirrorFileOpenRefusal.cacheUnavailable(path: cacheDirectory.path)
        }
        try Self.makePrivateFolder(namespace, fileManager: fileManager)
        guard [cacheDirectory, copiesFolder, namespace].allSatisfy(sweeper.folderIsSafe) else {
            throw RemoteTmuxMirrorFileOpenRefusal.cacheUnavailable(path: cacheDirectory.path)
        }
        let staging = namespace.appendingPathComponent(UUID().uuidString + ".download")
        defer { try? fileManager.removeItem(at: staging) }

        let fetched = try await fetcher.fetch(RemoteTmuxMirrorFileFetchRequest(
            source: source, candidates: candidates, byteLimit: byteLimit, destination: staging
        ))
        try Task.checkCancellation()

        // The fetcher's word is checked against the bytes that arrived.
        let attributes = try? fileManager.attributesOfItem(atPath: staging.path)
        let received = (attributes?[.size] as? NSNumber)?.int64Value ?? fetched.byteCount
        guard received <= byteLimit else {
            throw RemoteTmuxMirrorFileOpenRefusal.tooLarge(host: source.hostName, path: fetched.remotePath, byteCount: received)
        }
        guard Self.looksLikeText(staging) else {
            throw RemoteTmuxMirrorFileOpenRefusal.notText(host: source.hostName, path: fetched.remotePath)
        }

        let folder = namespace.appendingPathComponent(Self.digest(fetched.remotePath))
        try Self.makePrivateFolder(folder, fileManager: fileManager)
        let name = (fetched.remotePath as NSString).lastPathComponent
        let destination = folder.appendingPathComponent(name.isEmpty ? "file" : name)
        _ = chmod(staging.path, 0o444)
        // One rename publishes the whole copy; a viewer never sees a partial file.
        guard rename(staging.path, destination.path) == 0 else {
            throw RemoteTmuxMirrorFileOpenRefusal.cacheUnavailable(path: folder.path)
        }
        var kept = Set(openCopies.compactMap { $0.value.panel == nil ? nil : $0.key })
        kept.insert(destination.path)
        sweeper.sweep(keeping: kept)
        return Copy(localPath: destination.path, remotePath: fetched.remotePath)
    }

    /// Whether the fetch still belongs to what the person is looking at: the same
    /// pane on the same connected mirror, and for a click, the same workspace still
    /// selected.
    private func isStillCurrent(
        workspace: Workspace,
        surfaceID: UUID,
        source: RemoteTmuxMirrorFileSource,
        isRefresh: Bool,
        requested: Bool = false
    ) -> Bool {
        guard !workspace.isRetiredFromOwningTabManager,
              let current = sourceLookup(workspace, surfaceID),
              current.connectionHash == source.connectionHash,
              current.connectionState == .connected else { return false }
        if requiresSelectedWorkspace, !isRefresh, !requested, !isWorkspaceSelected(workspace) {
            return false
        }
        return true
    }

    private func show(_ copy: Copy, workspace: Workspace, surfaceID: UUID, source: RemoteTmuxMirrorFileSource, focus: Bool) {
        switch present(workspace, surfaceID, copy.localPath, focus) {
        case .markdown(let panel):
            openCopies[copy.localPath] = WeakMarkdownPanel(panel: panel)
            let remotePath = copy.remotePath
            panel.markAsRemoteCopy(RemoteFileCopyOrigin(
                hostName: source.hostName,
                remotePath: remotePath,
                fetchedAt: now(),
                refresh: { [weak self, weak workspace] in
                    guard let self, let workspace else { return }
                    self.refresh(remotePath: remotePath, workspace: workspace, surfaceID: surfaceID)
                }
            ))
        case .other:
            break
        case .failed:
            report(RemoteTmuxMirrorFileOpenRefusal.notRegularFile(host: source.hostName, path: copy.remotePath), surfaceID)
        }
    }

    private func refresh(remotePath: String, workspace: Workspace, surfaceID: UUID) {
        guard let source = sourceLookup(workspace, surfaceID) else {
            report(RemoteTmuxMirrorFileOpenRefusal.mirrorNotConnected(host: ""), surfaceID)
            return
        }
        if let refusal = source.refusal {
            report(refusal, surfaceID)
            return
        }
        start(workspace: workspace, surfaceID: surfaceID, tokens: [remotePath], source: source, isRefresh: true, focus: false)
    }

    // MARK: - Presenting

    /// Opens the local copy the way a local Command-click would: Markdown in the
    /// Markdown viewer, other routed files in their cmux viewer.
    static func presentInCmux(workspace: Workspace, surfaceID: UUID, path: String, focus: Bool) -> Presentation {
        if FileRouteSettingsStore.isMarkdownPath(path),
           let panel = workspace.openOrFocusMarkdownSplit(from: surfaceID, filePath: path, focus: focus) {
            // Socket reads (`surface.list`) come from a published snapshot; a tab opened outside
            // a socket call must republish it, or agents cannot find the viewer (review F111).
            TerminalController.shared.externalTopologyDidChange()
            return .markdown(panel)
        }
        let opened = CommandClickFileOpenRouter.openInCmux(
            workspace: workspace, sourcePanelId: surfaceID, filePath: path
        )
        if opened { TerminalController.shared.externalTopologyDidChange() }
        return opened ? .other : .failed
    }

    // MARK: - Helpers

    private struct WeakMarkdownPanel {
        weak var panel: MarkdownPanel?
    }

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func makePrivateFolder(_ url: URL, fileManager: FileManager) throws {
        try fileManager.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        _ = chmod(url.path, 0o700)
    }

    /// Text has no NUL byte in its first 8 KB.
    private static func looksLikeText(_ url: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return false }
        defer { try? handle.close() }
        let head = (try? handle.read(upToCount: 8192)) ?? Data()
        return !head.contains(0)
    }
}
