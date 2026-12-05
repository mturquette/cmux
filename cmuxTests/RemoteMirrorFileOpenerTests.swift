import Darwin
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Command-click on a file link in an ssh or et tmux mirror pane fetches the file
/// from the mirror's host and opens the copy in cmux's viewer (BACKLOG 8, R1 to R11 in
/// `owners-inbox/cmux-remote-markdown-link.md`). These tests drive the opener with a
/// fake fetcher, so nothing here runs ssh.
@MainActor
@Suite(.serialized) struct RemoteMirrorFileOpenerTests {
    /// What the opener was asked to fetch, and what it presented or reported.
    @MainActor
    final class Recorder {
        var fetches: [RemoteTmuxMirrorFileFetchRequest] = []
        var homeLookups = 0
        var presented: [String] = []
        /// Whether each presentation asked for focus (Q-V4).
        var focuses: [Bool] = []
        var reported: [Error] = []
        var panels: [MarkdownPanel] = []
    }

    /// A fetcher that answers from a table of remote paths, as the remote's
    /// shell script would.
    final class FakeFetcher: RemoteTmuxMirrorFileFetching, @unchecked Sendable {
        // Safety: the tables are set before the opener runs and only read
        // afterwards; `record` hops to the main actor.
        var files: [String: Data] = [:]
        var failures: [String: RemoteTmuxMirrorFileOpenRefusal] = [:]
        var home = "/home/owner"
        var holdUntilCancelled = false
        var onFetch: (@MainActor @Sendable () -> Void)?
        let started: AsyncStream<Void>
        private let startedContinuation: AsyncStream<Void>.Continuation
        let record: @MainActor @Sendable (RemoteTmuxMirrorFileFetchRequest?) -> Void

        init(record: @escaping @MainActor @Sendable (RemoteTmuxMirrorFileFetchRequest?) -> Void) {
            self.record = record
            (started, startedContinuation) = AsyncStream<Void>.makeStream()
        }

        func homeDirectory(of source: RemoteTmuxMirrorFileSource) async throws -> String {
            await record(nil)
            return home
        }

        func fetch(_ request: RemoteTmuxMirrorFileFetchRequest) async throws -> RemoteTmuxMirrorFetchedFile {
            await record(request)
            if let onFetch { await onFetch() }
            startedContinuation.yield()
            if holdUntilCancelled {
                let stream = AsyncStream<Void> { _ in }
                for await _ in stream {}
                throw CancellationError()
            }
            for path in request.candidates {
                if let refusal = failures[path] { throw refusal }
                if let data = files[path] {
                    try data.write(to: request.destination)
                    return RemoteTmuxMirrorFetchedFile(remotePath: path, byteCount: Int64(data.count))
                }
            }
            throw RemoteTmuxMirrorFileOpenRefusal.notFound(
                host: request.source.hostName, path: request.candidates.first ?? ""
            )
        }
    }

    private struct Harness {
        let opener: RemoteTmuxMirrorFileOpener
        let fetcher: FakeFetcher
        let recorder: Recorder
        let workspace: Workspace
        let surfaceID: UUID
        let cache: URL
        let state: StateBox
    }

    /// The source the fake lookup returns, changeable while a fetch runs.
    @MainActor
    final class StateBox {
        var source: RemoteTmuxMirrorFileSource?
        var directory: String?
        init(source: RemoteTmuxMirrorFileSource?, directory: String?) {
            self.source = source
            self.directory = directory
        }
    }

    nonisolated private static func source(_ state: RemoteTmuxConnectionState = .connected) -> RemoteTmuxMirrorFileSource {
        RemoteTmuxMirrorFileSource(
            hostName: "petit",
            destination: "owner@petit",
            port: nil,
            identityFile: nil,
            controlPath: "/tmp/cmux-test-master",
            connectionHash: "abc123",
            connectionState: state
        )
    }

    private func harness(
        source: RemoteTmuxMirrorFileSource? = RemoteMirrorFileOpenerTests.source(),
        directory: String? = "/home/owner/project",
        byteLimit: Int64 = 5 * 1024 * 1024,
        cacheByteLimit: Int64 = 200 * 1024 * 1024,
        requiresSelectedWorkspace: Bool = false,
        workspaceSelected: Bool = true,
        now: Date = Date()
    ) throws -> Harness {
        let recorder = Recorder()
        let fetcher = FakeFetcher { request in
            if let request { recorder.fetches.append(request) } else { recorder.homeLookups += 1 }
        }
        let cache = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-remote-link-tests-\(UUID().uuidString)", isDirectory: true)
        let state = StateBox(source: source, directory: directory)
        let workspace = Workspace()
        let surfaceID = UUID()
        let suite = "remote-mirror-opener-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        let opener = RemoteTmuxMirrorFileOpener(
            fetcher: fetcher,
            cacheDirectory: cache,
            defaults: defaults,
            byteLimit: byteLimit,
            cacheByteLimit: cacheByteLimit,
            now: { now },
            sourceLookup: { _, _ in state.source },
            directoryLookup: { _, _ in state.directory },
            present: { workspace, _, path, focus in
                recorder.focuses.append(focus)
                recorder.presented.append(path)
                let panel = MarkdownPanel(workspaceId: workspace.id, filePath: path)
                recorder.panels.append(panel)
                return .markdown(panel)
            },
            report: { error, _ in recorder.reported.append(error) },
            requiresSelectedWorkspace: requiresSelectedWorkspace,
            isWorkspaceSelected: { _ in workspaceSelected }
        )
        return Harness(
            opener: opener, fetcher: fetcher, recorder: recorder, workspace: workspace,
            surfaceID: surfaceID, cache: cache, state: state
        )
    }

    private func waitForIdle(_ opener: RemoteTmuxMirrorFileOpener) async {
        await opener.waitUntilIdle()
    }

    private func refusal(_ error: Error?) -> RemoteTmuxMirrorFileOpenRefusal? {
        error as? RemoteTmuxMirrorFileOpenRefusal
    }

    // R1, R8: the remote file's bytes open from a private cache folder, read-only.
    @Test func aMarkdownLinkOpensTheRemoteBytesFromAPrivateCopy() async throws {
        let h = try harness()
        defer { try? FileManager.default.removeItem(at: h.cache) }
        h.fetcher.files["/home/owner/project/notes.md"] = Data("# From petit\n".utf8)

        #expect(h.opener.open(workspace: h.workspace, surfaceID: h.surfaceID, tokens: ["notes.md"]))
        await waitForIdle(h.opener)

        let path = try #require(h.recorder.presented.first)
        #expect(path.hasPrefix(h.cache.path + "/"))
        #expect(try String(contentsOfFile: path, encoding: .utf8) == "# From petit\n")
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o444)
        let folder = try FileManager.default.attributesOfItem(atPath: (path as NSString).deletingLastPathComponent)
        #expect((folder[.posixPermissions] as? NSNumber)?.intValue == 0o700)
        #expect(h.recorder.reported.isEmpty)
    }

    // R2: paths resolve on the remote only.
    @Test func relativeLinksResolveAgainstThePanesRemoteDirectory() async throws {
        let h = try harness(directory: "/home/owner/project")
        defer { try? FileManager.default.removeItem(at: h.cache) }
        h.fetcher.files["/home/owner/project/docs/a.md"] = Data("a".utf8)

        _ = h.opener.open(workspace: h.workspace, surfaceID: h.surfaceID, tokens: ["docs/a.md"])
        await waitForIdle(h.opener)

        #expect(h.recorder.fetches.map(\.candidates) == [["/home/owner/project/docs/a.md"]])
        #expect(h.recorder.homeLookups == 0)
    }

    @Test func aTildeLinkUsesTheRemoteHome() async throws {
        let h = try harness()
        defer { try? FileManager.default.removeItem(at: h.cache) }
        h.fetcher.files["/home/owner/a.md"] = Data("a".utf8)

        _ = h.opener.open(workspace: h.workspace, surfaceID: h.surfaceID, tokens: ["~/a.md"])
        await waitForIdle(h.opener)

        #expect(h.recorder.homeLookups == 1)
        #expect(h.recorder.fetches.map(\.candidates) == [["/home/owner/a.md"]])
        #expect(h.recorder.presented.count == 1)
    }

    @Test func aRelativeLinkWithNoKnownDirectoryIsRefused() async throws {
        let h = try harness(directory: nil)
        defer { try? FileManager.default.removeItem(at: h.cache) }

        _ = h.opener.open(workspace: h.workspace, surfaceID: h.surfaceID, tokens: ["docs/a.md"])
        await waitForIdle(h.opener)

        #expect(h.recorder.fetches.isEmpty)
        #expect(h.recorder.presented.isEmpty)
        #expect(refusal(h.recorder.reported.first) == .noRemotePath(host: "petit", link: "docs/a.md"))
    }

    @Test func aFileURLForAnotherHostIsRefused() async throws {
        let h = try harness()
        defer { try? FileManager.default.removeItem(at: h.cache) }

        _ = h.opener.open(workspace: h.workspace, surfaceID: h.surfaceID, tokens: ["file://otherhost/a.md"])
        await waitForIdle(h.opener)

        #expect(h.recorder.fetches.isEmpty)
        #expect(refusal(h.recorder.reported.first) == .noRemotePath(host: "petit", link: "file://otherhost/a.md"))
    }

    @Test func aFileURLForTheMirrorsHostIsFetched() async throws {
        let h = try harness()
        defer { try? FileManager.default.removeItem(at: h.cache) }
        h.fetcher.files["/srv/a.md"] = Data("a".utf8)

        _ = h.opener.open(workspace: h.workspace, surfaceID: h.surfaceID, tokens: ["file://petit/srv/a.md"])
        await waitForIdle(h.opener)

        #expect(h.recorder.fetches.map(\.candidates) == [["/srv/a.md"]])
        #expect(h.recorder.presented.count == 1)
    }

    // R4: nothing is fetched while the mirror is not connected.
    @Test(arguments: [RemoteTmuxConnectionState.connecting, .reconnecting, .ended])
    func aClickWhileTheMirrorIsDownIsRefused(state: RemoteTmuxConnectionState) async throws {
        let h = try harness(source: Self.source(state))
        defer { try? FileManager.default.removeItem(at: h.cache) }

        #expect(h.opener.open(workspace: h.workspace, surfaceID: h.surfaceID, tokens: ["notes.md"]))
        await waitForIdle(h.opener)

        #expect(h.recorder.fetches.isEmpty)
        #expect(h.recorder.presented.isEmpty)
        #expect(refusal(h.recorder.reported.first) == .mirrorNotConnected(host: "petit"))
    }

    @Test func aFetchThatEndsAfterTheConnectionDroppedOpensNothing() async throws {
        let h = try harness()
        defer { try? FileManager.default.removeItem(at: h.cache) }
        let state = h.state
        h.fetcher.files["/home/owner/project/notes.md"] = Data("x".utf8)
        h.fetcher.onFetch = { state.source = RemoteMirrorFileOpenerTests.source(.reconnecting) }
        let opener = h.opener

        _ = opener.open(workspace: h.workspace, surfaceID: h.surfaceID, tokens: ["notes.md"])
        await waitForIdle(opener)

        #expect(h.recorder.presented.isEmpty)
        #expect(refusal(h.recorder.reported.first) == .mirrorNotConnected(host: "petit"))
    }

    // R5: each failure names its reason, and nothing opens.
    @Test func remoteFailuresAreReportedAndNothingOpens() async throws {
        let h = try harness()
        defer { try? FileManager.default.removeItem(at: h.cache) }
        let path = "/home/owner/project/x.md"
        for failure: RemoteTmuxMirrorFileOpenRefusal in [
            .notFound(host: "petit", path: path),
            .notRegularFile(host: "petit", path: path),
            .unreadable(host: "petit", path: path),
            .tooLarge(host: "petit", path: path, byteCount: 9_000_000),
        ] {
            h.fetcher.failures[path] = failure
            _ = h.opener.open(workspace: h.workspace, surfaceID: h.surfaceID, tokens: ["x.md"])
            await waitForIdle(h.opener)
            #expect(refusal(h.recorder.reported.last) == failure)
        }
        #expect(h.recorder.presented.isEmpty)
        #expect(Self.regularFiles(in: h.cache).isEmpty)
    }

    @Test func aBinaryFileIsRefusedAsNotText() async throws {
        let h = try harness()
        defer { try? FileManager.default.removeItem(at: h.cache) }
        h.fetcher.files["/home/owner/project/x.md"] = Data([0x89, 0x50, 0x4e, 0x47, 0x00, 0x0d, 0x0a])

        _ = h.opener.open(workspace: h.workspace, surfaceID: h.surfaceID, tokens: ["x.md"])
        await waitForIdle(h.opener)

        #expect(h.recorder.presented.isEmpty)
        #expect(refusal(h.recorder.reported.first) == .notText(host: "petit", path: "/home/owner/project/x.md"))
        #expect(Self.regularFiles(in: h.cache).isEmpty)
    }

    // R7: a file that grew past the limit while it was read is refused too.
    @Test func aCopyOverTheLimitIsRefusedWithItsSize() async throws {
        let h = try harness(byteLimit: 10)
        defer { try? FileManager.default.removeItem(at: h.cache) }
        h.fetcher.files["/home/owner/project/x.md"] = Data(repeating: 0x61, count: 11)

        _ = h.opener.open(workspace: h.workspace, surfaceID: h.surfaceID, tokens: ["x.md"])
        await waitForIdle(h.opener)

        #expect(h.recorder.presented.isEmpty)
        #expect(refusal(h.recorder.reported.first) == .tooLarge(host: "petit", path: "/home/owner/project/x.md", byteCount: 11))
        #expect(h.recorder.fetches.first?.byteLimit == 10)
    }

    @Test func theTooLargeMessageGivesTheSize() {
        let message = RemoteTmuxMirrorFileOpenRefusal
            .tooLarge(host: "petit", path: "/a.md", byteCount: 9_000_000)
            .errorDescription ?? ""
        #expect(message.contains("/a.md"))
        #expect(message.contains("petit"))
        #expect(message.contains("9"))
        #expect(message.contains("5 MB"))
    }

    // R6: a new click on the same pane cancels the fetch in progress.
    @Test(.timeLimit(.minutes(1))) func aSecondClickCancelsTheFirstFetch() async throws {
        let h = try harness()
        defer { try? FileManager.default.removeItem(at: h.cache) }
        h.fetcher.holdUntilCancelled = true
        var started = h.fetcher.started.makeAsyncIterator()
        _ = h.opener.open(workspace: h.workspace, surfaceID: h.surfaceID, tokens: ["first.md"])
        _ = await started.next()

        h.fetcher.holdUntilCancelled = false
        h.fetcher.files["/home/owner/project/second.md"] = Data("2".utf8)
        _ = h.opener.open(workspace: h.workspace, surfaceID: h.surfaceID, tokens: ["second.md"])
        await waitForIdle(h.opener)

        #expect(h.recorder.presented.count == 1)
        #expect(h.recorder.presented.first?.hasSuffix("/second.md") == true)
        #expect(h.recorder.reported.isEmpty)
    }

    // R10: the viewer shows where the copy came from, and Refresh fetches it again
    // into the same file.
    @Test func theViewerIsMarkedAsARemoteCopyAndRefreshFetchesAgain() async throws {
        let h = try harness()
        defer { try? FileManager.default.removeItem(at: h.cache) }
        h.fetcher.files["/home/owner/project/notes.md"] = Data("one\n".utf8)
        _ = h.opener.open(workspace: h.workspace, surfaceID: h.surfaceID, tokens: ["notes.md"])
        await waitForIdle(h.opener)
        let panel = try #require(h.recorder.panels.first)
        let copy = try #require(panel.remoteCopy)
        #expect(copy.hostName == "petit")
        #expect(copy.remotePath == "/home/owner/project/notes.md")

        h.fetcher.files["/home/owner/project/notes.md"] = Data("two\n".utf8)
        copy.refresh()
        await waitForIdle(h.opener)

        #expect(h.recorder.fetches.last?.candidates == ["/home/owner/project/notes.md"])
        #expect(h.recorder.presented.count == 2)
        #expect(h.recorder.presented[0] == h.recorder.presented[1])
        #expect(try String(contentsOfFile: h.recorder.presented[1], encoding: .utf8) == "two\n")
    }

    // R8: copies older than a day go, and the folder is held under its byte limit,
    // oldest first, never removing the copy just fetched.
    @Test func theCacheIsSweptByAgeAndSizeButKeepsTheNewCopy() async throws {
        let now = Date()
        let h = try harness(cacheByteLimit: 25, now: now)
        defer { try? FileManager.default.removeItem(at: h.cache) }
        let old = h.cache.appendingPathComponent(RemoteTmuxMirrorFileOpener.copiesFolderName + "/ns/old/old.md")
        let older = h.cache.appendingPathComponent(RemoteTmuxMirrorFileOpener.copiesFolderName + "/ns/b/b.md")
        let newer = h.cache.appendingPathComponent(RemoteTmuxMirrorFileOpener.copiesFolderName + "/ns/c/c.md")
        for (url, age) in [(old, 25.0 * 3600), (older, 600.0), (newer, 60.0)] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(repeating: 0x61, count: 10).write(to: url)
            try FileManager.default.setAttributes(
                [.modificationDate: now.addingTimeInterval(-age)], ofItemAtPath: url.path
            )
        }
        h.fetcher.files["/home/owner/project/notes.md"] = Data(repeating: 0x62, count: 10)

        _ = h.opener.open(workspace: h.workspace, surfaceID: h.surfaceID, tokens: ["notes.md"])
        await waitForIdle(h.opener)

        let fetched = try #require(h.recorder.presented.first)
        #expect(FileManager.default.fileExists(atPath: fetched))
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(!FileManager.default.fileExists(atPath: older.path))
        #expect(FileManager.default.fileExists(atPath: newer.path))
    }

    // Review F44: `cmux ssh` previews share the folder. A mirror link never removes them, however
    // old or large; only the mirror's own copies are swept.
    @Test func aCmuxSSHPreviewIsNeverSweptByAMirrorLink() async throws {
        let now = Date()
        let h = try harness(cacheByteLimit: 5, now: now)
        defer { try? FileManager.default.removeItem(at: h.cache) }
        let preview = h.cache.appendingPathComponent("0123abcd/4567ef/notes.md")
        try FileManager.default.createDirectory(at: preview.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 0x61, count: 50).write(to: preview)
        try FileManager.default.setAttributes(
            [.modificationDate: now.addingTimeInterval(-48 * 3600)], ofItemAtPath: preview.path
        )
        h.fetcher.files["/home/owner/project/notes.md"] = Data("x".utf8)

        _ = h.opener.open(workspace: h.workspace, surfaceID: h.surfaceID, tokens: ["notes.md"])
        await waitForIdle(h.opener)

        #expect(h.recorder.presented.count == 1)
        #expect(FileManager.default.fileExists(atPath: preview.path))
    }

    // A13: a cache folder that is a symlink is never written through.
    @Test func aSymlinkedCacheFolderIsRefused() async throws {
        let h = try harness()
        let elsewhere = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-remote-link-elsewhere-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: h.cache, withDestinationURL: elsewhere)
        defer {
            try? FileManager.default.removeItem(at: h.cache)
            try? FileManager.default.removeItem(at: elsewhere)
        }
        h.fetcher.files["/home/owner/project/notes.md"] = Data("x".utf8)

        _ = h.opener.open(workspace: h.workspace, surfaceID: h.surfaceID, tokens: ["notes.md"])
        await waitForIdle(h.opener)

        #expect(h.recorder.presented.isEmpty)
        #expect(h.recorder.fetches.isEmpty)
        #expect(h.recorder.reported.count == 1)
        #expect(Self.regularFiles(in: elsewhere).isEmpty)
    }

    // R9: a pane that is not a remote mirror pane is not this opener's.
    @Test func aPaneWithNoRemoteSourceIsNotHandled() throws {
        let h = try harness(source: nil)
        defer { try? FileManager.default.removeItem(at: h.cache) }

        #expect(!h.opener.open(workspace: h.workspace, surfaceID: h.surfaceID, tokens: ["notes.md"]))
    }

    /// Review F109: a command asked for the file and was told it is on its way, so a fetch
    /// that ends while its workspace is not selected still opens. A click there opens nothing,
    /// as `cmux ssh` clicks behave.
    @Test func aRequestedFileOpensEvenWhenItsWorkspaceIsNotSelected() async throws {
        let h = try harness(requiresSelectedWorkspace: true, workspaceSelected: false)
        defer { try? FileManager.default.removeItem(at: h.cache) }
        h.fetcher.files["/home/owner/project/plan.md"] = Data("# Plan\n".utf8)

        #expect(h.opener.open(workspace: h.workspace, surfaceID: h.surfaceID, tokens: ["/home/owner/project/plan.md"]))
        await waitForIdle(h.opener)
        #expect(h.recorder.presented.isEmpty)

        #expect(h.opener.openRequested(workspace: h.workspace, surfaceID: h.surfaceID, path: "/home/owner/project/plan.md"))
        await waitForIdle(h.opener)
        #expect(h.recorder.presented.count == 1)
        #expect(h.recorder.reported.isEmpty)
    }

    /// Q-V4: a click focuses the copy's tab; a command's request focuses it only with
    /// `--focus true`.
    @Test func onlyAClickOrFocusTrueFocusesTheCopy() async throws {
        let h = try harness()
        defer { try? FileManager.default.removeItem(at: h.cache) }
        h.fetcher.files["/home/owner/project/plan.md"] = Data("# Plan\n".utf8)

        #expect(h.opener.open(workspace: h.workspace, surfaceID: h.surfaceID, tokens: ["/home/owner/project/plan.md"]))
        await waitForIdle(h.opener)
        #expect(h.opener.openRequested(workspace: h.workspace, surfaceID: h.surfaceID, path: "/home/owner/project/plan.md"))
        await waitForIdle(h.opener)
        #expect(h.opener.openRequested(workspace: h.workspace, surfaceID: h.surfaceID, path: "/home/owner/project/plan.md", focus: true))
        await waitForIdle(h.opener)
        #expect(h.recorder.focuses == [true, false, true])
    }

    static func regularFiles(in folder: URL) -> [String] {
        guard let walker = FileManager.default.enumerator(atPath: folder.path) else { return [] }
        return walker.compactMap { item in
            guard let item = item as? String else { return nil }
            var isDirectory: ObjCBool = false
            let path = folder.appendingPathComponent(item).path
            guard FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue else {
                return nil
            }
            return item
        }
    }
}
