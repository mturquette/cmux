import Darwin
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// A folder of real items to drop, under the test's temporary directory.
private struct DropTree {
    let root: URL

    init() throws {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
        root = base.appendingPathComponent("cmux-remote-drop-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    func url(_ path: String) -> URL {
        root.appendingPathComponent(path)
    }

    @discardableResult
    func file(_ path: String, _ contents: String = "contents") throws -> URL {
        let fileURL = url(path)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(contents.utf8).write(to: fileURL)
        return fileURL
    }

    @discardableResult
    func folder(_ path: String) throws -> URL {
        let folderURL = url(path)
        try FileManager.default.createDirectory(at: folderURL, withIntermediateDirectories: true)
        return folderURL
    }

    @discardableResult
    func link(_ path: String, to destination: String) throws -> URL {
        let linkURL = url(path)
        try FileManager.default.createSymbolicLink(atPath: linkURL.path, withDestinationPath: destination)
        return linkURL
    }

    func remove() {
        try? FileManager.default.removeItem(at: root)
    }
}

/// One process the upload ran, as the fake runner saw it.
private struct RecordedProcess {
    let executable: String
    let arguments: [String]

    var isSCP: Bool { executable == "/usr/bin/scp" }
    var isSSH: Bool { executable == "/usr/bin/ssh" }
    var commandLine: String { arguments.joined(separator: " ") }
}

/// Collects the processes an upload runs and answers them like a reachable
/// remote whose home is `/home/dev`.
@MainActor
private final class FakeRemote {
    var processes: [RecordedProcess] = []
    var scpResult: (status: Int32, stdout: String, stderr: String) = (0, "", "")
    private var scpCount = 0
    private var failAfter: Int?
    private var failResult: (status: Int32, stdout: String, stderr: String) = (1, "", "")

    /// Makes every scp run after the first `count` fail with `result`.
    func failSCP(after count: Int, with result: (status: Int32, stdout: String, stderr: String)) {
        failAfter = count
        failResult = result
    }

    func install() {
        DetectedSSHSession.runProcessOverrideForTesting = { [self] executable, arguments, _, _ in
            MainActor.assumeIsolated { () -> (status: Int32, stdout: String, stderr: String) in
                processes.append(RecordedProcess(executable: executable, arguments: arguments))
                if executable == "/usr/bin/scp" {
                    scpCount += 1
                    if let failAfter, scpCount > failAfter { return failResult }
                    return scpResult
                }
                let marker = arguments.contains { $0.contains("__CMUX_REMOTE_PASTE_HOME__") }
                return (status: 0, stdout: marker ? "__CMUX_REMOTE_PASTE_HOME__/home/dev\n" : "", stderr: "")
            }
        }
    }

    func uninstall() {
        DetectedSSHSession.runProcessOverrideForTesting = nil
    }

    var scpRuns: [RecordedProcess] { processes.filter(\.isSCP) }
}

private func mirrorSession() -> DetectedSSHSession {
    DetectedSSHSession(
        destination: "dev@petit",
        port: nil,
        identityFile: nil,
        configFile: nil,
        jumpHost: nil,
        controlPath: "/tmp/cmux-test-master-socket",
        useIPv4: false,
        useIPv6: false,
        forwardAgent: false,
        compressionEnabled: false,
        sshOptions: []
    )
}

/// Step 1 of the remote drop work (R3, R6; A1 and A5 at unit level). A drop on
/// an ssh tmux mirror pane, or on a pane running plain `ssh`, uploads its files
/// and folders or is refused with a reason. It never types a path from this Mac
/// into a pane whose program runs on another machine.
@MainActor
@Suite(.serialized)
struct RemoteFileDropPlannerTests {
    @Test func filesAndAFolderInOneDropAllUpload() throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let note = try tree.file("notes.txt")
        let logs = try tree.folder("logs")
        try tree.file("logs/a.log")
        let session = mirrorSession()

        for mode in [TerminalImageTransferMode.drop, .paste] {
            let plan = TerminalImageTransferPlanner.plan(
                fileURLs: [note, logs],
                target: .remote(.detectedSSH(session)),
                mode: mode
            )
            #expect(plan == .uploadFiles([note, logs], .detectedSSH(session)))
        }
    }

    @Test func anItemThatCannotBeSentIsRefusedNotTyped() throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let note = try tree.file("notes.txt")
        let gone = tree.url("gone.png")
        let pipe = tree.url("pipe")
        try #require(mkfifo(pipe.path, 0o600) == 0)
        let session = mirrorSession()

        let missingPlan = TerminalImageTransferPlanner.plan(
            fileURLs: [note, gone],
            target: .remote(.detectedSSH(session)),
            mode: .drop
        )
        #expect(missingPlan == .refuse(.unsupportedItem(name: "gone.png")))

        let pipePlan = TerminalImageTransferPlanner.plan(
            fileURLs: [pipe],
            target: .remote(.detectedSSH(session)),
            mode: .drop
        )
        #expect(pipePlan == .refuse(.unsupportedItem(name: "pipe")))
    }

    @Test func aRefusalReportsItsReasonAndTypesNothing() {
        var typed: [String] = []
        var failures: [Error] = []
        TerminalImageTransferPlanner.executeForTesting(
            plan: .refuse(.linkLeavesFolder(name: "logs/escape")),
            uploadWorkspaceRemote: { _, _, _ in Issue.record("no upload for a refusal") },
            uploadDetectedSSH: { _, _, _, _ in Issue.record("no upload for a refusal") },
            insertText: { typed.append($0) },
            onFailure: { failures.append($0) }
        )
        #expect(typed.isEmpty)
        #expect(failures.count == 1)
        let detail = failures.first.flatMap { TerminalUploadFailureNotification.detail(for: $0) }
        #expect(detail?.contains("logs/escape") == true)
    }

    @Test func aFolderIsCopiedWithItsContents() throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let logs = try tree.folder("logs")
        try tree.file("logs/a.log")
        try tree.file("logs/deeper/b.log")
        let note = try tree.file("notes.txt")
        let remote = FakeRemote()
        remote.install()
        defer { remote.uninstall() }

        let remotePaths = try mirrorSession().uploadDroppedFilesSyncForTesting([logs, note])

        #expect(remotePaths.count == 2)
        let runs = remote.scpRuns
        #expect(runs.count == 2)
        let folderRun = runs.first { $0.arguments.contains(logs.path) }
        let fileRun = runs.first { $0.arguments.contains(note.path) }
        #expect(folderRun?.arguments.contains("-r") == true)
        #expect(fileRun?.arguments.contains("-r") == false)
    }

    @Test func anUnreadableFileRefusesTheFolderBeforeAnythingIsSent() throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let logs = try tree.folder("logs")
        try tree.file("logs/a.log")
        let secret = try tree.file("logs/secret.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: secret.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: secret.path) }
        let remote = FakeRemote()
        remote.install()
        defer { remote.uninstall() }

        #expect(throws: TerminalRemoteDropRefusal.unreadableItem(name: "logs/secret.txt")) {
            try mirrorSession().uploadDroppedFilesSyncForTesting([logs])
        }
        #expect(remote.processes.isEmpty)
    }

    @Test func aLinkOutOfTheFolderRefusesTheDrop() throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let outside = try tree.file("outside.txt")
        let logs = try tree.folder("logs")
        try tree.link("logs/escape", to: outside.path)
        let dangling = try tree.folder("dangling")
        try tree.link("dangling/nothing", to: "missing-target")
        let loop = try tree.folder("loop")
        try tree.folder("loop/inner")
        try tree.link("loop/inner/up", to: "..")
        let remote = FakeRemote()
        remote.install()
        defer { remote.uninstall() }

        #expect(throws: TerminalRemoteDropRefusal.linkLeavesFolder(name: "logs/escape")) {
            try mirrorSession().uploadDroppedFilesSyncForTesting([logs])
        }
        #expect(throws: TerminalRemoteDropRefusal.linkLeavesFolder(name: "dangling/nothing")) {
            try mirrorSession().uploadDroppedFilesSyncForTesting([dangling])
        }
        #expect(throws: TerminalRemoteDropRefusal.linkLeavesFolder(name: "loop/inner/up")) {
            try mirrorSession().uploadDroppedFilesSyncForTesting([loop])
        }
        #expect(remote.processes.isEmpty)
    }

    @Test func aLinkThatStaysInsideTheFolderIsAccepted() throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let bundle = try tree.folder("Tool.app")
        try tree.file("Tool.app/Versions/A/tool")
        try tree.link("Tool.app/Versions/Current", to: "A")
        let remote = FakeRemote()
        remote.install()
        defer { remote.uninstall() }

        let remotePaths = try mirrorSession().uploadDroppedFilesSyncForTesting([bundle])

        #expect(remotePaths.count == 1)
        #expect(remote.scpRuns.count == 1)
    }

    /// A1 at unit level: the shared ssh connection goes away in the middle of
    /// a drop. The drop fails with scp's own reason, and the remote copies made
    /// so far, the folder included, are removed.
    @Test func aFailedFolderCopyRemovesWhatArrived() throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let logs = try tree.folder("logs")
        try tree.file("logs/a.log")
        let remote = FakeRemote()
        remote.scpResult = (255, "", "Control socket connect(/tmp/cmux-test-master-socket): No such file or directory")
        remote.install()
        defer { remote.uninstall() }

        do {
            _ = try mirrorSession().uploadDroppedFilesSyncForTesting([logs])
            Issue.record("a failed copy must fail the drop")
        } catch {
            #expect(TerminalUploadFailureNotification.detail(for: error)?.contains("Control socket") == true)
        }
        let lastSSH = remote.processes.last { $0.isSSH }
        let cleanup = try #require(lastSSH)
        let copied = try #require(remote.scpRuns.first?.arguments.last)
        // The folder that holds the copy is what cleanup removes.
        let holder = try #require(copied.split(separator: "/").dropLast().last)
        #expect(cleanup.commandLine.contains("rm -rf --"))
        #expect(cleanup.commandLine.contains(String(holder)))
    }
}

/// Step 2 of the remote drop work (Q-I2, A2, A8). A drop on a mirror pane
/// whose connection is down or reconnecting is refused with a reason and types
/// nothing, and paths that finish uploading after the connection drops are
/// not typed either. A local mirror's pane gets its local path, with no upload.
@MainActor
@Suite(.serialized)
struct RemoteFileDropMirrorTargetTests {
    @Test func aConnectedSSHMirrorUploadsOverItsOwnConnection() {
        let session = mirrorSession()
        let decision = RemoteTmuxMirrorDropTarget(
            connectionState: .connected,
            pastedFilesNeedUpload: true,
            hostName: "petit"
        )
        #expect(decision.target { session } == .remote(.detectedSSH(session)))
        #expect(decision.deliveryRefusal == nil)
    }

    @Test(arguments: [RemoteTmuxConnectionState.connecting, .reconnecting, .ended])
    func aMirrorThatIsNotConnectedRefusesTheDrop(state: RemoteTmuxConnectionState) throws {
        let decision = RemoteTmuxMirrorDropTarget(
            connectionState: state,
            pastedFilesNeedUpload: true,
            hostName: "petit"
        )
        let target = try #require(decision.target { mirrorSession() })
        let tree = try DropTree()
        defer { tree.remove() }
        let note = try tree.file("notes.txt")

        let plan = TerminalImageTransferPlanner.plan(fileURLs: [note], target: target, mode: .drop)

        #expect(plan == .refuse(.mirrorNotConnected(host: "petit")))
        var typed: [String] = []
        var failures: [Error] = []
        TerminalImageTransferPlanner.executeForTesting(
            plan: plan,
            uploadWorkspaceRemote: { _, _, _ in Issue.record("no upload while the mirror is down") },
            uploadDetectedSSH: { _, _, _, _ in Issue.record("no upload while the mirror is down") },
            insertText: { typed.append($0) },
            onFailure: { failures.append($0) }
        )
        #expect(typed.isEmpty)
        let detail = failures.first.flatMap { TerminalUploadFailureNotification.detail(for: $0) }
        #expect(detail?.contains("petit") == true)
    }

    /// A2, second half: the upload started while the mirror was connected and
    /// finished after the connection dropped. The remote paths are not typed.
    @Test(arguments: [RemoteTmuxConnectionState.reconnecting, .ended])
    func pathsThatFinishAfterTheConnectionDropsAreNotTyped(state: RemoteTmuxConnectionState) {
        let decision = RemoteTmuxMirrorDropTarget(
            connectionState: state,
            pastedFilesNeedUpload: true,
            hostName: "petit"
        )
        #expect(decision.deliveryRefusal == .mirrorNotConnected(host: "petit"))
    }

    /// A8: a local mirror's pane reads this Mac's files, in every connection
    /// state, so it gets no remote target and nothing is uploaded.
    @Test(arguments: [RemoteTmuxConnectionState.connecting, .connected, .reconnecting, .ended])
    func aLocalMirrorNeverUploads(state: RemoteTmuxConnectionState) throws {
        let decision = RemoteTmuxMirrorDropTarget(
            connectionState: state,
            pastedFilesNeedUpload: false,
            hostName: "local"
        )
        #expect(decision.target { mirrorSession() } == nil)
        #expect(decision.deliveryRefusal == nil)

        let tree = try DropTree()
        defer { tree.remove() }
        let note = try tree.file("notes.txt")
        let plan = TerminalImageTransferPlanner.plan(fileURLs: [note], target: .local, mode: .drop)
        #expect(plan == .insertText(TerminalImageTransferPlanner.escapeForShell(note.path)))
    }
}

/// The remote path an scp run copied to, without the `host:` prefix.
private func remoteDestination(of run: RecordedProcess) -> String? {
    guard let last = run.arguments.last, let colon = last.firstIndex(of: ":") else { return nil }
    return String(last[last.index(after: colon)...])
}

/// Step 3 of the remote drop work (Q-I3, R4, R5; A3, A4). Each drop lands in
/// its own folder under the private paste folder, and every item keeps its
/// own name, so the person and Claude both see what the file is.
@MainActor
@Suite(.serialized)
struct RemoteFileDropNamingTests {
    @Test func eachDropGetsItsOwnFolderAndKeepsTheName() throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let first = try tree.file("one/report.pdf", "first")
        let second = try tree.file("two/report.pdf", "second")
        let remote = FakeRemote()
        remote.install()
        defer { remote.uninstall() }

        let firstPaths = try mirrorSession().uploadDroppedFilesSyncForTesting([first])
        let secondPaths = try mirrorSession().uploadDroppedFilesSyncForTesting([second])

        let firstPath = try #require(firstPaths.first)
        let secondPath = try #require(secondPaths.first)
        #expect(firstPath.hasPrefix("/home/dev/.cache/cmux/paste/"))
        #expect((firstPath as NSString).lastPathComponent == "report.pdf")
        #expect((secondPath as NSString).lastPathComponent == "report.pdf")
        #expect(firstPath != secondPath)
        let destinations = remote.scpRuns.compactMap { remoteDestination(of: $0) }
        #expect(destinations == [firstPath, secondPath])
    }

    @Test func twoItemsWithOneNameInOneDropBothArrive() throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let first = try tree.file("one/report.pdf")
        let second = try tree.file("two/report.pdf")
        let remote = FakeRemote()
        remote.install()
        defer { remote.uninstall() }

        let paths = try mirrorSession().uploadDroppedFilesSyncForTesting([first, second])

        let arrivedNames = paths.map { ($0 as NSString).lastPathComponent }
        let holders = Set(paths.map { ($0 as NSString).deletingLastPathComponent })
        #expect(arrivedNames == ["report.pdf", "report 2.pdf"])
        #expect(holders.count == 1)
    }

    /// A3: awkward names arrive intact, a newline becomes `_`, and the typed
    /// paste reads back in sh as exactly the remote paths, in drop order (R5).
    @Test func awkwardNamesArriveIntactAndTheTypedPasteReadsBack() throws {
        let names = [
            "with space.txt", "it's.txt", "say \"hi\".txt", "$HOME.txt", "`id`.txt",
            "back\\slash.txt", "-leading.txt", "party 🎉.png", "cafe\u{301}.txt",
            "glob*?[x].txt", "~tilde.txt", String(repeating: "a", count: 251) + ".txt",
            "two\nlines.txt",
        ]
        let tree = try DropTree()
        defer { tree.remove() }
        let urls = try names.map { try tree.file($0) }
        let remote = FakeRemote()
        remote.install()
        defer { remote.uninstall() }

        let paths = try mirrorSession().uploadDroppedFilesSyncForTesting(urls)

        let arrived = paths.map { Array(($0 as NSString).lastPathComponent.unicodeScalars) }
        var expected = names.map { Array($0.unicodeScalars) }
        expected[expected.count - 1] = Array("two_lines.txt".unicodeScalars)
        #expect(arrived == expected)

        let typed = TerminalImageTransferPlanner.insertedText(forPathStrings: paths)
        #expect(!typed.contains("\n") && !typed.contains("\r"))
        #expect(try wordsAsShellReadsThem(typed) == paths)
    }

    /// A1: a copy fails part way through a drop. The drop's whole folder is
    /// removed, and nothing outside it.
    @Test func aFailedDropRemovesItsWholeFolder() throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let first = try tree.file("first.txt")
        let second = try tree.file("second.txt")
        let remote = FakeRemote()
        remote.failSCP(after: 1, with: (255, "", "Connection closed"))
        remote.install()
        defer { remote.uninstall() }

        #expect(throws: (any Error).self) {
            try mirrorSession().uploadDroppedFilesSyncForTesting([first, second])
        }
        let firstDestination = remote.scpRuns.first.flatMap { remoteDestination(of: $0) }
        let dropFolder = try #require(firstDestination?.split(separator: "/").dropLast().last)
        let lastSSH = remote.processes.last { $0.isSSH }
        let cleanup = try #require(lastSSH)
        #expect(cleanup.commandLine.contains("rm -rf --"))
        #expect(cleanup.commandLine.contains(String(dropFolder)))
        #expect(!cleanup.commandLine.contains("first.txt"))
    }

    /// Runs `/bin/sh` on `typed` as the arguments of printf and returns the
    /// words it read.
    private func wordsAsShellReadsThem(_ typed: String) throws -> [String] {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "printf '%s\\0' " + typed]
        process.environment = ["PATH": "/bin:/usr/bin", "HOME": "/nonexistent-home"]
        let output = Pipe()
        process.standardOutput = output
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return data.split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }
}

/// Step 4 of the remote drop work (R7; A1 and A6 at unit level). A copy has no
/// fixed deadline: it runs as long as it keeps making progress, is stopped
/// once it makes none for the stall limit, and a cancel stops it at once and
/// removes what arrived.
@MainActor
@Suite(.serialized)
struct RemoteFileDropStallTests {
    /// A 1 GB file over a slow link: an hour of steady progress never stalls.
    @Test func aCopyThatKeepsMovingNeverStalls() {
        var watch = TerminalUploadStallWatch(limit: 30, drainLimit: 300, start: 0)
        var offset: Int64 = 0
        for second in 1...3600 {
            offset += 300_000
            let stalled = watch.hasStalled(progress: midFile([3, offset]), at: TimeInterval(second))
            #expect(!stalled)
        }
    }

    @Test func aCopyWithNoProgressForTheLimitStalls() {
        var watch = TerminalUploadStallWatch(limit: 30, drainLimit: 300, start: 0)
        let samples = [5.0, 34, 35].map { watch.hasStalled(progress: midFile([3, 10]), at: $0) }
        #expect(samples == [false, false, true])

        var unreadable = TerminalUploadStallWatch(limit: 30, drainLimit: 300, start: 0)
        let unreadableSamples = [29.0, 30].map { unreadable.hasStalled(progress: nil, at: $0) }
        #expect(unreadableSamples == [false, true])
    }

    /// The probe reads a process's file offsets: moving the shared offset of
    /// its standard input is seen as progress.
    @Test func theProbeSeesAProcessReadOffsetMove() throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let input = try tree.file("input.bin", String(repeating: "x", count: 4096))
        let handle = try FileHandle(forReadingFrom: input)
        defer { try? handle.close() }
        try handle.seek(toOffset: 100)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        process.standardInput = handle
        try process.run()
        defer { process.terminate(); process.waitUntilExit() }
        let probe = TerminalUploadProgressProbe(processIdentifier: process.processIdentifier)

        let before = try #require(probe.progress()?.offsets)
        try handle.seek(toOffset: 2000)
        let after = try #require(probe.progress()?.offsets)

        #expect(before.contains(100))
        #expect(after.contains(2000))
        #expect(before != after)
    }

    /// A6, stalled link: a copy that makes no progress is stopped by the stall
    /// limit, long before any fixed deadline.
    @Test func aStalledCopyIsStoppedByTheNoProgressRule() throws {
        let session = stallSession(limit: 1)
        let clock = ContinuousClock()
        let start = clock.now
        var stopped = false
        do {
            _ = try session.runCopyForTesting(executable: "/bin/sleep", arguments: ["20"])
        } catch {
            stopped = true
            let detail = TerminalUploadFailureNotification.detail(for: error)
            #expect(detail?.isEmpty == false)
        }
        #expect(stopped)
        #expect(clock.now - start < .seconds(10))
    }

    /// A6, slow link: a copy that keeps reading runs well past the stall limit.
    @Test func aCopyThatKeepsReadingRunsPastTheLimit() throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let input = try tree.file("input.bin", String(repeating: "x", count: 64))
        let handle = try FileHandle(forReadingFrom: input)
        defer { try? handle.close() }
        let session = stallSession(limit: 1)
        let script = "i=0; while [ $i -lt 30 ]; do dd bs=1 count=1 of=/dev/null 2>/dev/null; sleep 0.1; i=$((i+1)); done"

        let result = try session.runCopyForTesting(
            executable: "/bin/sh",
            arguments: ["-c", script],
            standardInput: handle
        )

        #expect(result.status == 0)
    }

    /// A6, cancel: the copy stops at once and the drop's folder is removed.
    @Test func aCancelledCopyRemovesItsDrop() throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let file = try tree.file("big.bin")
        let remote = FakeRemote()
        remote.install()
        defer { remote.uninstall() }
        DetectedSSHSession.runProcessOverrideForTesting = { executable, arguments, _, operation in
            try MainActor.assumeIsolated { () throws -> (status: Int32, stdout: String, stderr: String) in
                remote.processes.append(RecordedProcess(executable: executable, arguments: arguments))
                if executable == "/usr/bin/scp" {
                    operation?.cancel()
                    throw TerminalImageTransferExecutionError.cancelled
                }
                let marker = arguments.contains { $0.contains("__CMUX_REMOTE_PASTE_HOME__") }
                return (status: 0, stdout: marker ? "__CMUX_REMOTE_PASTE_HOME__/home/dev\n" : "", stderr: "")
            }
        }

        #expect(throws: TerminalImageTransferExecutionError.self) {
            try mirrorSession().uploadDroppedFilesSyncForTesting([file])
        }
        let lastSSH = remote.processes.last { $0.isSSH }
        let cleanup = try #require(lastSSH)
        let copied = try #require(remote.scpRuns.first?.arguments.last)
        let dropFolder = try #require(copied.split(separator: "/").dropLast().last)
        #expect(cleanup.commandLine.contains("rm -rf --"))
        #expect(cleanup.commandLine.contains(String(dropFolder)))
    }

    private func stallSession(limit: TimeInterval) -> DetectedSSHSession {
        DetectedSSHSession(
            destination: "dev@petit",
            port: nil,
            identityFile: nil,
            configFile: nil,
            jumpHost: nil,
            controlPath: nil,
            useIPv4: false,
            useIPv6: false,
            forwardAgent: false,
            compressionEnabled: false,
            sshOptions: [],
            copyStallLimit: limit
        )
    }
}

/// Step 5 of the remote drop work (R9, Q-I4). Every drop on one mirror host
/// lands in the same private session folder, so the 24-hour and 200 MB
/// cleanup sees the earlier drops; the folder's own rules are tested with
/// the paste policy in CmuxRemoteSession.
@MainActor
@Suite(.serialized)
struct RemoteFileDropCleanupTests {
    @Test func dropsOnOneHostShareTheirSessionFolder() {
        let petit = RemoteTmuxHost(destination: "dev@petit")
        let other = RemoteTmuxHost(destination: "dev@other")

        let first = petit.detectedSSHSession().remotePastePolicy.sessionID
        let second = petit.detectedSSHSession().remotePastePolicy.sessionID
        let elsewhere = other.detectedSSHSession().remotePastePolicy.sessionID

        #expect(first == second)
        #expect(first != elsewhere)
    }

    @Test func aDropAndItsCleanupUseTheHostsSessionFolder() throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let note = try tree.file("notes.txt")
        let session = RemoteTmuxHost(destination: "dev@petit").detectedSSHSession()
        let remote = FakeRemote()
        remote.install()
        defer { remote.uninstall() }

        let first = try session.uploadDroppedFilesSyncForTesting([note])
        let second = try RemoteTmuxHost(destination: "dev@petit").detectedSSHSession()
            .uploadDroppedFilesSyncForTesting([note])

        let firstSession = try #require(first.first).split(separator: "/").dropLast(2).last
        let secondSession = try #require(second.first).split(separator: "/").dropLast(2).last
        #expect(firstSession != nil)
        #expect(firstSession == secondSession)
    }
}

/// A progress sample from a copy still part way through its files.
private func midFile(_ offsets: [Int64]) -> TerminalUploadProgress {
    TerminalUploadProgress(offsets: offsets, everyFileReadToEnd: false)
}

/// Findings F30, F32 and F33 of the review at 03602342abd.
@MainActor
@Suite(.serialized)
struct RemoteFileDropReviewTests {
    /// F30: once every open file is read to its end, the copy only waits for
    /// buffered data to drain. That quiet period gets the drain limit, not the
    /// stall limit, so a slow link is not stopped at the end of a file.
    @Test func aDrainAtTheEndOfAFileGetsTheDrainLimit() {
        var watch = TerminalUploadStallWatch(limit: 30, drainLimit: 300, start: 0)
        let drained = TerminalUploadProgress(offsets: [3, 4096], everyFileReadToEnd: true)
        // The first sample is the starting point; quiet time counts from it.
        let samples = [10.0, 100, 309, 310].map { watch.hasStalled(progress: drained, at: $0) }
        #expect(samples == [false, false, false, true])

        var midCopy = TerminalUploadStallWatch(limit: 30, drainLimit: 300, start: 0)
        let stuck = midFile([3, 2048])
        let midSamples = [10.0, 40].map { midCopy.hasStalled(progress: stuck, at: $0) }
        #expect(midSamples == [false, true])
    }

    /// F30: the probe says when a process has read its open file to the end.
    @Test func theProbeSeesAFileReadToItsEnd() throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let input = try tree.file("input.bin", String(repeating: "x", count: 4096))
        let handle = try FileHandle(forReadingFrom: input)
        defer { try? handle.close() }
        try handle.seek(toOffset: 100)
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sleep")
        process.arguments = ["30"]
        process.standardInput = handle
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        defer { process.terminate(); process.waitUntilExit() }
        let probe = TerminalUploadProgressProbe(processIdentifier: process.processIdentifier)

        let part = try #require(probe.progress())
        try handle.seek(toOffset: 4096)
        let end = try #require(probe.progress())

        #expect(!part.everyFileReadToEnd)
        #expect(end.everyFileReadToEnd)
    }

    /// F32: a folder dropped on a `cmux ssh` workspace is refused with a
    /// reason, like any other remote pane (R3), instead of typing its local path.
    @Test func aFolderOnACmuxSSHWorkspaceIsRefused() throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let note = try tree.file("notes.txt")
        let logs = try tree.folder("logs")

        let plan = TerminalImageTransferPlanner.plan(
            fileURLs: [note, logs],
            target: .remote(.workspaceRemote),
            mode: .drop
        )
        #expect(plan == .refuse(.folderNotSupported(name: "logs")))

        let gone = tree.url("gone.png")
        let missing = TerminalImageTransferPlanner.plan(
            fileURLs: [gone],
            target: .remote(.workspaceRemote),
            mode: .drop
        )
        #expect(missing == .refuse(.unsupportedItem(name: "gone.png")))
    }

    /// F33: two links that lead into each other's folders would make scp copy
    /// the same files until its depth limit. The drop is refused first.
    @Test func linksThatLoopThroughEachOtherRefuseTheDrop() throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let drop = try tree.folder("drop")
        try tree.file("drop/a/one.txt")
        try tree.file("drop/b/two.txt")
        try tree.link("drop/a/toB", to: "../b")
        try tree.link("drop/b/toA", to: "../a")
        let remote = FakeRemote()
        remote.install()
        defer { remote.uninstall() }

        var refusal: TerminalRemoteDropRefusal?
        do {
            _ = try mirrorSession().uploadDroppedFilesSyncForTesting([drop])
        } catch let error as TerminalRemoteDropRefusal {
            refusal = error
        }
        let loopNames: [TerminalRemoteDropRefusal] = [
            .linkLoop(name: "drop/a/toB/toA"),
            .linkLoop(name: "drop/b/toA/toB"),
        ]
        let isLoop = refusal.map { loopNames.contains($0) } ?? false
        #expect(isLoop, "refusal was \(String(describing: refusal))")
        #expect(remote.processes.isEmpty)
    }

    /// F33: links between sibling folders that never lead back are accepted.
    @Test func linksBetweenSiblingFoldersAreAccepted() throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let drop = try tree.folder("drop")
        try tree.file("drop/a/one.txt")
        try tree.file("drop/b/two.txt")
        try tree.link("drop/a/toB", to: "../b")
        let remote = FakeRemote()
        remote.install()
        defer { remote.uninstall() }

        let paths = try mirrorSession().uploadDroppedFilesSyncForTesting([drop])

        #expect(paths.count == 1)
    }
}

/// One process an upload ran, with the deadline it was given.
private struct TimedRun: Sendable {
    let executable: String
    let arguments: [String]
    let timeout: TimeInterval

    var commandLine: String { arguments.joined(separator: " ") }
    var isSSH: Bool { executable == "/usr/bin/ssh" }
    var isPrepare: Bool { isSSH && commandLine.contains("__CMUX_REMOTE_PASTE_HOME__") }
    var isFinalize: Bool { isSSH && commandLine.contains("chmod -R go-rwx") }
    var isCleanup: Bool { isSSH && !isPrepare && !isFinalize }
}

/// A fake remote that may be called from any thread, for drops that go on
/// in the background after the upload returns.
private final class BackgroundRemote: @unchecked Sendable {
    // Safety: `recorded` is read and written only under `lock`; `respond` and
    // `arrivals` are immutable and thread-safe.
    typealias Answer = (status: Int32, stdout: String, stderr: String)
    private let lock = NSLock()
    private var recorded: [TimedRun] = []
    private let arrivals = DispatchSemaphore(value: 0)
    private let respond: @Sendable (TimedRun, [TimedRun]) throws -> Answer

    /// - Parameter respond: answers a run, given the runs before it.
    init(respond: @escaping @Sendable (TimedRun, [TimedRun]) throws -> Answer) {
        self.respond = respond
    }

    /// A reachable remote whose home is `/home/dev`.
    static func reachable(_ run: TimedRun) -> Answer {
        (0, run.isPrepare ? "__CMUX_REMOTE_PASTE_HOME__/home/dev\n" : "", "")
    }

    var runs: [TimedRun] { lock.withLock { recorded } }

    func install() {
        DetectedSSHSession.runProcessOverrideForTesting = { [self] executable, arguments, timeout, _ in
            let run = TimedRun(executable: executable, arguments: arguments, timeout: timeout)
            let earlier = lock.withLock { () -> [TimedRun] in
                let before = recorded
                recorded.append(run)
                return before
            }
            arrivals.signal()
            return try respond(run, earlier)
        }
    }

    func uninstall() {
        DetectedSSHSession.runProcessOverrideForTesting = nil
    }

    /// Waits up to `timeout` seconds for the recorded runs to satisfy `condition`.
    func waitFor(timeout: TimeInterval, _ condition: ([TimedRun]) -> Bool) -> Bool {
        let deadline = DispatchTime.now() + timeout
        while !condition(runs) {
            guard arrivals.wait(timeout: deadline) == .success else { return condition(runs) }
        }
        return true
    }
}

private func timedSession(stallLimit: TimeInterval = 30, stepTimeout: TimeInterval = 30) -> DetectedSSHSession {
    DetectedSSHSession(
        destination: "dev@petit",
        port: nil,
        identityFile: nil,
        configFile: nil,
        jumpHost: nil,
        controlPath: nil,
        useIPv4: false,
        useIPv6: false,
        forwardAgent: false,
        compressionEnabled: false,
        sshOptions: [],
        copyStallLimit: stallLimit,
        remoteStepTimeout: stepTimeout
    )
}

/// Whether a process named one of `names` still runs as `pid`, from ps(1).
/// A zombie has already ended, and another program reusing the pid is not it.
private func isRunning(_ pid: pid_t, as names: [String]) -> Bool {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/ps")
    process.arguments = ["-o", "stat=,comm=", "-p", String(pid)]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return false }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    let line = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !line.isEmpty, !line.hasPrefix("Z") else { return false }
    return names.contains { line.hasSuffix($0) }
}

/// Waits up to `timeout` seconds for `pid` to end; signal delivery is asynchronous.
private func waitForEnd(of pid: pid_t, as names: [String], timeout: TimeInterval) -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while isRunning(pid, as: names) {
        guard Date() < deadline else { return false }
        Thread.sleep(forTimeInterval: 0.05)
    }
    return true
}

private func openDescriptorCount() -> Int {
    (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd").count) ?? -1
}

/// Findings F35 to F37 of the review at 47e233dfaa1.
@MainActor
@Suite(.serialized)
struct RemoteFileDropSecondReviewTests {
    /// F35: when a copy is stopped, by the stall rule or by a cancel, every
    /// process it started ends with it. The parent here ignores SIGTERM, so
    /// it has to be killed, and its child shares its output pipes, as scp's
    /// ssh child does. The child also ignores SIGTERM, so only a SIGKILL that
    /// reaches the whole group stops it.
    @Test(arguments: [false, true])
    func aStoppedCopyLeavesNoChildRunning(byCancelling: Bool) throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let pidFile = tree.url("child.pid")
        let script = "(trap '' TERM; exec /bin/sleep 120) & echo $! > \"$1\"; trap '' TERM; wait"
        let operation = TerminalImageTransferOperation()
        let session = timedSession(stallLimit: byCancelling ? 60 : 1)
        if byCancelling {
            let path = pidFile.path
            Task.detached {
                while (try? String(contentsOfFile: path, encoding: .utf8))?.hasSuffix("\n") != true {
                    try? await Task.sleep(for: .milliseconds(20))
                }
                operation.cancel()
            }
        }
        let clock = ContinuousClock()
        let started = clock.now

        #expect(throws: (any Error).self) {
            _ = try session.runCopyForTesting(
                executable: "/bin/sh",
                arguments: ["-c", script, "sh", pidFile.path],
                operation: operation
            )
        }

        let text = try String(contentsOf: pidFile, encoding: .utf8)
        let child = try #require(pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)))
        defer { kill(child, SIGKILL) }
        #expect(waitForEnd(of: child, as: ["sleep"], timeout: 3), "the copy's child process is still running")
        #expect(clock.now - started < .seconds(20))
    }

    /// F35: a step that writes more than a pipe holds before it exits is
    /// read while it runs, so it finishes instead of waiting on a full pipe.
    @Test func aStepThatWritesALotFinishes() throws {
        let result = try timedSession().runStepForTesting(
            executable: "/bin/sh",
            arguments: ["-c", "head -c 1000000 /dev/zero | tr '\\000' x"],
            timeout: 10
        )
        #expect(result.status == 0)
        #expect(result.stdout.utf8.count == 1_000_000)
    }

    /// F35: starting and stopping helpers leaves no descriptor open.
    @Test func helpersLeaveNoDescriptorOpen() throws {
        let session = timedSession()
        _ = try session.runStepForTesting(executable: "/bin/echo", arguments: ["warm"], timeout: 10)
        let before = openDescriptorCount()
        for _ in 0..<10 {
            let result = try session.runStepForTesting(executable: "/bin/echo", arguments: ["hello"], timeout: 10)
            #expect(result.stdout == "hello\n")
            _ = try? session.runStepForTesting(executable: "/bin/sleep", arguments: ["5"], timeout: 0.2)
        }
        let after = openDescriptorCount()
        #expect(after - before < 5, "descriptors open before: \(before), after: \(after)")
    }

    /// F36: a short step that runs out of time says the host did not
    /// respond, not that the file transfer timed out.
    @Test func aStepTimeoutSaysTheHostDidNotRespond() throws {
        let clock = ContinuousClock()
        let started = clock.now
        var caught: Error?
        do {
            _ = try timedSession().runStepForTesting(executable: "/bin/sleep", arguments: ["10"], timeout: 1)
        } catch {
            caught = error
        }
        let error = try #require(caught)
        let detail = try #require(TerminalUploadFailureNotification.detail(for: error))
        #expect(detail.contains("dev@petit"), "message was: \(detail)")
        #expect(detail.contains("did not respond"), "message was: \(detail)")
        #expect(clock.now - started < .seconds(8))
    }

    /// F36: once every item is copied, a finalize step that runs out of time
    /// (the host is slow, or its session waits behind another copy on the
    /// shared connection) still delivers the paths. Nothing is removed, and
    /// finalize is retried in the background with a longer deadline.
    @Test func aSlowFinalizeStillDeliversThePathsAndRetriesInTheBackground() throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let note = try tree.file("notes.txt")
        let remote = BackgroundRemote { run, earlier in
            if run.isFinalize, !earlier.contains(where: \.isFinalize) {
                throw DetectedSSHSession.RemoteStepTimeout(host: "dev@petit")
            }
            return BackgroundRemote.reachable(run)
        }
        remote.install()
        defer { remote.uninstall() }

        let paths = try timedSession().uploadDroppedFilesSyncForTesting([note])

        #expect(paths.count == 1)
        #expect(paths.first?.hasSuffix("/notes.txt") == true)
        let retried = remote.waitFor(timeout: 10) { runs in runs.filter(\.isFinalize).count >= 2 }
        #expect(retried, "finalize was not retried: \(remote.runs.map(\.commandLine))")
        let finalizes = remote.runs.filter(\.isFinalize)
        if finalizes.count >= 2 {
            #expect(finalizes[1].timeout > finalizes[0].timeout)
            #expect(finalizes[1].commandLine == finalizes[0].commandLine)
        }
        let removed = remote.runs.contains(where: \.isCleanup)
        #expect(!removed, "a delivered drop was removed")
    }

    /// F36: a finalize step the remote refuses still fails the drop and
    /// removes it; only a step that ran out of time is retried.
    @Test func aFinalizeTheRemoteRefusesStillFailsTheDrop() throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let note = try tree.file("notes.txt")
        let remote = BackgroundRemote { run, _ in
            if run.isFinalize { return (1, "", "chmod: Operation not permitted") }
            return BackgroundRemote.reachable(run)
        }
        remote.install()
        defer { remote.uninstall() }

        #expect(throws: (any Error).self) {
            try timedSession().uploadDroppedFilesSyncForTesting([note])
        }
        let finalizeCount = remote.runs.filter(\.isFinalize).count
        let removed = remote.runs.contains(where: \.isCleanup)
        #expect(finalizeCount == 1)
        #expect(removed)
    }

    /// F37: when removing a failed drop does not succeed, the removal is
    /// retried in the background with a longer deadline.
    @Test func aFailedCleanupIsRetriedInTheBackground() throws {
        let tree = try DropTree()
        defer { tree.remove() }
        let note = try tree.file("notes.txt")
        let remote = BackgroundRemote { run, earlier in
            if run.executable == "/usr/bin/scp" { return (1, "", "Connection closed") }
            if run.isCleanup, !earlier.contains(where: \.isCleanup) {
                return (255, "", "mux_client_request_session: session request failed")
            }
            return BackgroundRemote.reachable(run)
        }
        remote.install()
        defer { remote.uninstall() }

        #expect(throws: (any Error).self) {
            try timedSession().uploadDroppedFilesSyncForTesting([note])
        }
        let retried = remote.waitFor(timeout: 10) { runs in runs.filter(\.isCleanup).count >= 2 }
        #expect(retried, "cleanup was not retried: \(remote.runs.map(\.commandLine))")
        let cleanups = remote.runs.filter(\.isCleanup)
        if cleanups.count >= 2 {
            #expect(cleanups[1].timeout > cleanups[0].timeout)
            #expect(cleanups[1].commandLine == cleanups[0].commandLine)
        }
    }
}
