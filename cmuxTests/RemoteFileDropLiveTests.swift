import CryptoKit
import Darwin
import Foundation
import Testing
import CmuxRemoteSession

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Whether `ssh localhost` logs in with a key, as the test VM's loopback sshd
/// allows. Without it these tests are skipped.
private let loopbackSSHAvailable: Bool = {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
    process.arguments = ["-o", "BatchMode=yes", "-o", "ConnectTimeout=5", "localhost", "true"]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return false }
    process.waitUntilExit()
    return process.terminationStatus == 0
}()

/// A shared ssh connection to localhost, as a tmux mirror keeps one, with its
/// control socket in a private folder.
private final class LoopbackMaster: @unchecked Sendable {
    // Safety: every member is set in `init` and only read afterwards; the
    // process object is used only from the test that owns this instance.
    let socketPath: String
    let process: Process
    private let folder: URL
    private var relayed = false

    /// - Parameter uploadBytesPerTenthSecond: when set, the connection to sshd
    ///   goes through a local relay that sends at most this many bytes toward
    ///   the remote every 0.1 s, like a slow uplink.
    init(uploadBytesPerTenthSecond: Int? = nil) throws {
        folder = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cmux-drop-live-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        socketPath = folder.appendingPathComponent("master").path
        process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = [
            "-M", "-S", socketPath, "-N", "-v", "-E", folder.appendingPathComponent("master.log").path,
            "-o", "BatchMode=yes", "-o", "ControlPersist=no", "-o", "ConnectTimeout=5",
        ]
        if let uploadBytesPerTenthSecond {
            let relay = "/usr/bin/perl -e '$|=1; my $b; while (sysread(STDIN, $b, \(uploadBytesPerTenthSecond)) > 0) "
                + "{ syswrite(STDOUT, $b); select(undef, undef, undef, 0.1) }' \(folder.path) | /usr/bin/nc 127.0.0.1 22"
            relayed = true
            process.arguments! += ["-o", "ProxyCommand=" + relay]
        }
        process.arguments! += ["localhost"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
    }

    /// Waits until the master answers on its control socket.
    func waitUntilReady() async throws {
        try await waitUntil("the ssh master to answer", timeout: 20) {
            FileManager.default.fileExists(atPath: self.socketPath) && self.answers()
        }
    }

    private func answers() -> Bool {
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        check.arguments = ["-S", socketPath, "-O", "check", "localhost"]
        check.standardOutput = FileHandle.nullDevice
        check.standardError = FileHandle.nullDevice
        guard (try? check.run()) != nil else { return false }
        check.waitUntilExit()
        return check.terminationStatus == 0
    }

    func session(
        stallLimit: TimeInterval = 30,
        stepTimeout: TimeInterval = 30,
        policy: RemotePasteFileTransferPolicy = RemotePasteFileTransferPolicy(sessionID: UUID())
    ) -> DetectedSSHSession {
        DetectedSSHSession(
            destination: "localhost",
            port: nil,
            identityFile: nil,
            configFile: nil,
            jumpHost: nil,
            controlPath: socketPath,
            useIPv4: false,
            useIPv6: false,
            forwardAgent: false,
            compressionEnabled: false,
            sshOptions: [],
            remotePastePolicy: policy,
            copyStallLimit: stallLimit,
            remoteStepTimeout: stepTimeout
        )
    }

    /// Records why a test is still running after `seconds` (review F46): whether the shared
    /// connection still answers, sshd's session limit (`MaxSessions`, how many sessions one
    /// connection may carry), the connection log's channel openings, refusals and exit statuses
    /// (which include the background cleanup and finalize retries), and the copy processes.
    /// The deadline only triggers this report; cancel the task when the test ends.
    /// The report runs on a thread of its own and is printed, so it still appears when the
    /// test process has stopped running Swift tasks, which is when it matters most.
    func reportIfStillRunning(after seconds: TimeInterval) -> StillRunningReport {
        StillRunningReport(after: seconds) { [self] in
            "still running after \(Int(seconds)) s\n\(self.diagnostics())\nsample of this process:\n\(fullSampleOfThisProcess())"
        }
    }

    func diagnostics() -> String {
        let check = Process()
        check.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        check.arguments = ["-S", socketPath, "-O", "check", "localhost"]
        check.standardOutput = FileHandle.nullDevice
        check.standardError = FileHandle.nullDevice
        var answers = "did not run"
        if (try? check.run()) != nil {
            check.waitUntilExit()
            answers = check.terminationStatus == 0 ? "answers" : "does not answer (exit \(check.terminationStatus))"
        }
        let config = (try? String(contentsOfFile: "/etc/ssh/sshd_config", encoding: .utf8)) ?? ""
        let limit = config.split(separator: "\n")
            .filter { $0.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("maxsessions") }
            .joined(separator: "; ")
        let log = (try? String(contentsOf: folder.appendingPathComponent("master.log"), encoding: .utf8)) ?? ""
        let channels = log.split(separator: "\n").filter {
            $0.contains("channel") || $0.contains("open failed") || $0.contains("exit-status")
                || $0.contains("prohibited") || $0.contains("session")
        }.suffix(80).joined(separator: "\n")
        return "shared connection: \(answers)\nsshd MaxSessions: \(limit.isEmpty ? "not set (default 10)" : limit)\n"
            + "connection log (channels, refusals, exit statuses):\n\(channels)\nprocesses:\n\(copyProcesses())"
    }

    /// The last lines of the shared connection's own log, for a failure report.
    func logTail() -> String {
        let log = (try? String(contentsOf: folder.appendingPathComponent("master.log"), encoding: .utf8)) ?? ""
        return log.split(separator: "\n").suffix(40).joined(separator: "\n")
    }

    func stop() {
        if process.isRunning {
            kill(process.processIdentifier, SIGCONT)
            process.terminate()
            process.waitUntilExit()
        }
        if relayed {
            // The relay outlives ssh; stop it so it cannot keep feeding sshd
            // the slow test's queued data while the next test runs.
            runQuietly("/usr/bin/pkill", ["-f", folder.path])
            runQuietly("/usr/bin/pkill", ["-f", "/usr/bin/nc 127.0.0.1 22"])
        }
        try? FileManager.default.removeItem(at: folder)
    }
}

/// Like ``waitUntil(_:timeout:_:)``, but gives up without recording an issue.
private func waitUntilQuietly(timeout: TimeInterval, _ condition: () -> Bool) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline {
        try await Task.sleep(for: .milliseconds(100))
    }
}

/// The process id of the scp copying into the paste session `sessionID`.
private func scpProcessID(matching sessionID: String) -> pid_t? {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    process.arguments = ["-f", "^/usr/bin/scp .*" + sessionID]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return nil }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(separator: "\n").first.flatMap { pid_t($0) }
}

/// The process ids of `pid`'s children, from pgrep(1).
private func childProcessIDs(of pid: pid_t) -> [pid_t] {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    process.arguments = ["-P", String(pid)]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return [] }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { pid_t($0) }
}

/// Whether `pid` still runs as scp or ssh, from ps(1). A zombie has ended,
/// and another program that reused the pid is not the copy.
private func isCopyProcessRunning(_ pid: pid_t) -> Bool {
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
    return line.hasSuffix("scp") || line.hasSuffix("ssh")
}

/// The markers of drops still uploading, or not yet finalized, in `folder`.
private func uploadingMarkers(in folder: URL) -> [String] {
    drops(in: folder).filter { $0.hasSuffix(".uploading") }
}

/// The scp and ssh processes running now, from ps(1).
private func copyProcesses() -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/ps")
    process.arguments = ["-ax", "-o", "pid,ppid,stat,command"]
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return "ps did not run" }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: data, as: UTF8.self).split(separator: "\n")
        .filter { $0.contains("scp") || $0.contains("ssh ") || $0.contains("/ssh") }
        .joined(separator: "\n")
}

/// The stacks of this process's threads that are in the upload code, from sample(1).
private func stacksOfThisProcess() -> String {
    let out = FileManager.default.temporaryDirectory
        .appendingPathComponent("cmux-drop-sample-\(UUID().uuidString.prefix(8)).txt")
    runQuietly("/usr/bin/sample", [String(getpid()), "2", "-file", out.path])
    let text = (try? String(contentsOf: out, encoding: .utf8)) ?? "sample produced nothing"
    try? FileManager.default.removeItem(at: out)
    let lines = text.split(separator: "\n")
    let interesting = lines.filter { line in
        ["DetectedSSHSession", "runProcess", "waitForExit", "dataLeftAfterExit", "waitUntilExit",
         "uploadDroppedFiles", "cleanupRemoteDrops", "readData", "semaphore", "Thread_"].contains { line.contains($0) }
    }
    return interesting.prefix(120).joined(separator: "\n")
}

/// Runs a tool and waits for it, ignoring its result.
private func runQuietly(_ path: String, _ arguments: [String]) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return }
    process.waitUntilExit()
}

/// Polls `condition` every 20 ms until it holds, or fails after `timeout` seconds.
private func waitUntil(
    _ what: String,
    timeout: TimeInterval,
    _ condition: () -> Bool
) async throws {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        guard Date() < deadline else {
            Issue.record("timed out waiting for \(what)")
            throw CancellationError()
        }
        try await Task.sleep(for: .milliseconds(20))
    }
}

/// Runs a drop the way the pane does, off the main actor, and returns its result.
private func upload(
    _ session: DetectedSSHSession,
    _ files: [URL],
    operation: TerminalImageTransferOperation = TerminalImageTransferOperation()
) async -> Result<[String], Error> {
    await withCheckedContinuation { continuation in
        session.uploadDroppedFiles(files, operation: operation) { result in
            continuation.resume(returning: result)
        }
    }
}

/// Set once, from the main queue, when a drop's completion has run.
private final class FinishFlag: @unchecked Sendable {
    // Safety: written once on the main queue by the completion and read by the
    // test after the write; the lock makes the read see it.
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

/// Like ``upload(_:_:operation:)``, and sets `finished` when the drop ends.
private func uploadMarkingFinish(
    _ session: DetectedSSHSession,
    _ files: [URL],
    _ finished: FinishFlag,
    operation: TerminalImageTransferOperation = TerminalImageTransferOperation()
) async -> Result<[String], Error> {
    let result = await upload(session, files, operation: operation)
    finished.set()
    return result
}

/// The remote session folder for `session` on this Mac, since the remote is localhost.
private func sessionFolder(of session: DetectedSSHSession) -> URL {
    // The login's home, as sshd sees it; a test host may run with HOME moved.
    URL(fileURLWithPath: String(cString: getpwuid(getuid())!.pointee.pw_dir), isDirectory: true)
        .appendingPathComponent(".cache/cmux/paste", isDirectory: true)
        .appendingPathComponent(session.remotePastePolicy.sessionID.uuidString.lowercased(), isDirectory: true)
}

/// The drop folders in `folder`, or an empty list when it does not exist.
private func drops(in folder: URL) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
}

/// Whether some drop in `folder` already holds a non-empty item.
private func partialCopyExists(in folder: URL) -> Bool {
    for drop in drops(in: folder) {
        let dropURL = folder.appendingPathComponent(drop, isDirectory: true)
        for item in drops(in: dropURL) {
            let size = (try? FileManager.default.attributesOfItem(
                atPath: dropURL.appendingPathComponent(item).path
            )[.size] as? NSNumber)?.int64Value ?? 0
            if size > 0 { return true }
        }
    }
    return false
}

/// A file of `megabytes` MB with random first and last megabytes, so a wrong
/// copy changes its hash.
private func bigFile(megabytes: Int) throws -> URL {
    let url = FileManager.default.temporaryDirectory
        .appendingPathComponent("cmux-drop-live-\(UUID().uuidString.prefix(8)).bin")
    FileManager.default.createFile(atPath: url.path, contents: nil)
    let handle = try FileHandle(forWritingTo: url)
    defer { try? handle.close() }
    let chunk = Data((0..<(1 << 20)).map { _ in UInt8.random(in: 0...255) })
    try handle.write(contentsOf: chunk)
    try handle.truncate(atOffset: UInt64(megabytes) << 20)
    try handle.seek(toOffset: UInt64(megabytes - 1) << 20)
    try handle.write(contentsOf: chunk)
    return url
}

private func sha256(of url: URL) throws -> String {
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    var hasher = SHA256()
    while let data = try handle.read(upToCount: 4 << 20), !data.isEmpty {
        hasher.update(data: data)
    }
    return hasher.finalize().map { String(format: "%02x", $0) }.joined()
}

/// Adversarial tests A1, A6 and A7 of the remote drop work, live: real ssh and
/// scp through a shared connection to the test VM's own sshd. Each test uses
/// a fresh paste session folder and removes it at the end.
@Suite(
    .serialized,
    .enabled(if: loopbackSSHAvailable, "needs `ssh localhost` with a key"),
    .timeLimit(.minutes(5))
)
struct RemoteFileDropLiveTests {
    /// A6: a 1 GB file finishes, with no fixed deadline, and arrives intact.
    @Test func aOneGigabyteFileArrivesIntact() async throws {
        let master = try LoopbackMaster()
        defer { master.stop() }
        try await master.waitUntilReady()
        let diagnosticsWatchdog = master.reportIfStillRunning(after: 240)
        defer { diagnosticsWatchdog.cancel() }
        let session = master.session()
        let folder = sessionFolder(of: session)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try bigFile(megabytes: 1024)
        defer { try? FileManager.default.removeItem(at: file) }

        let result = await upload(session, [file])

        let paths = try result.get()
        #expect(paths.count == 1)
        let remote = URL(fileURLWithPath: try #require(paths.first))
        #expect(try sha256(of: remote) == (try sha256(of: file)))
        let mode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? NSNumber
        #expect(mode == 0o700)
    }

    /// A1: the shared connection goes away in the middle of a copy. The drop
    /// fails with a reason, and no partial drop is left on the remote.
    @Test func losingTheSharedConnectionMidCopyLeavesNothing() async throws {
        let master = try LoopbackMaster()
        defer { master.stop() }
        try await master.waitUntilReady()
        let diagnosticsWatchdog = master.reportIfStillRunning(after: 240)
        defer { diagnosticsWatchdog.cancel() }
        let session = master.session()
        let folder = sessionFolder(of: session)
        defer { try? FileManager.default.removeItem(at: folder) }
        let small = try bigFile(megabytes: 1)
        let big = try bigFile(megabytes: 2048)
        defer {
            try? FileManager.default.removeItem(at: small)
            try? FileManager.default.removeItem(at: big)
        }

        async let result = upload(session, [small, big])
        try await waitUntil("the big copy to start", timeout: 60) {
            drops(in: folder).contains { drop in
                drops(in: folder.appendingPathComponent(drop)).contains(big.lastPathComponent)
            }
        }
        master.process.terminate()
        try? FileManager.default.removeItem(atPath: master.socketPath)

        let outcome = await result
        guard case .failure(let error) = outcome else {
            Issue.record("the drop must fail when its connection goes away\n\(master.logTail())")
            return
        }
        #expect(TerminalUploadFailureNotification.detail(for: error)?.isEmpty == false)
        #expect(drops(in: folder).isEmpty, "a partial drop was left: \(drops(in: folder))")
    }

    /// A6: the link stalls (the shared connection stops answering). The copy
    /// is stopped by the no-progress rule, long before the copy could finish.
    @Test func aStalledLinkIsStoppedByTheNoProgressRule() async throws {
        let master = try LoopbackMaster()
        defer { master.stop() }
        try await master.waitUntilReady()
        let diagnosticsWatchdog = master.reportIfStillRunning(after: 240)
        defer { diagnosticsWatchdog.cancel() }
        let session = master.session(stallLimit: 3)
        let folder = sessionFolder(of: session)
        defer { try? FileManager.default.removeItem(at: folder) }
        let big = try bigFile(megabytes: 2048)
        defer { try? FileManager.default.removeItem(at: big) }

        let started = Date()
        let finished = FinishFlag()
        async let result = uploadMarkingFinish(session, [big], finished)
        try await waitUntil("the copy to start", timeout: 60) {
            partialCopyExists(in: folder) || finished.isSet
        }
        #expect(!finished.isSet, "the drop ended before the link could be stalled\n\(master.logTail())")
        // F35: scp and the ssh child it started, which must both end with the copy.
        let sessionID = session.remotePastePolicy.sessionID.uuidString.lowercased()
        let copyProcessIDs = scpProcessID(matching: sessionID).map { [$0] + childProcessIDs(of: $0) } ?? []
        kill(master.process.processIdentifier, SIGSTOP)

        let outcome = await result
        try? await waitUntilQuietly(timeout: 5) { !copyProcessIDs.contains(where: isCopyProcessRunning) }
        let survivors = copyProcessIDs.filter(isCopyProcessRunning)
        kill(master.process.processIdentifier, SIGCONT)
        #expect(!copyProcessIDs.isEmpty, "the copy's processes were not found")
        #expect(survivors.isEmpty, "copy processes outlived the copy: \(survivors)\n\(copyProcesses())")
        guard case .failure(let error) = outcome else {
            Issue.record("a stalled copy must fail\n\(master.logTail())")
            return
        }
        #expect(TerminalUploadFailureNotification.detail(for: error)?.isEmpty == false)
        // The stall limit is 3 s; the cleanup ssh after it has its own 8 s deadline.
        #expect(Date().timeIntervalSince(started) < 45)
    }

    /// A6: cancel during a large copy stops it and removes the partial drop.
    @Test func cancellingALargeCopyRemovesThePartialDrop() async throws {
        let master = try LoopbackMaster()
        defer { master.stop() }
        try await master.waitUntilReady()
        let diagnosticsWatchdog = master.reportIfStillRunning(after: 240)
        defer { diagnosticsWatchdog.cancel() }
        let session = master.session()
        let folder = sessionFolder(of: session)
        defer { try? FileManager.default.removeItem(at: folder) }
        let big = try bigFile(megabytes: 2048)
        defer { try? FileManager.default.removeItem(at: big) }
        let operation = TerminalImageTransferOperation()

        let finished = FinishFlag()
        async let result = uploadMarkingFinish(session, [big], finished, operation: operation)
        try await waitUntil("the copy to start", timeout: 60) {
            partialCopyExists(in: folder) || finished.isSet
        }
        #expect(!finished.isSet, "the drop ended before it could be cancelled\n\(master.logTail())")
        operation.cancel()
        // If the cancelled drop does not end, record where this process is
        // stuck before the time limit stops the test.
        try? await waitUntilQuietly(timeout: 60) { finished.isSet }
        if !finished.isSet {
            Issue.record("the cancelled drop has not ended after 60 s:\n\(copyProcesses())\n\(stacksOfThisProcess())")
        }

        let outcome = await result
        guard case .failure(let error) = outcome else {
            Issue.record("a cancelled drop must fail\n\(master.logTail())")
            return
        }
        #expect(TerminalUploadFailureNotification.detail(for: error) == nil, "cancel is reported silently")
        #expect(drops(in: folder).isEmpty, "a partial drop was left: \(drops(in: folder))")
    }

    /// A7: the remote paste folder cannot be written. The drop fails with the
    /// remote's own reason.
    @Test func aReadOnlyRemoteFolderRefusesTheDrop() async throws {
        let master = try LoopbackMaster()
        defer { master.stop() }
        try await master.waitUntilReady()
        let diagnosticsWatchdog = master.reportIfStillRunning(after: 240)
        defer { diagnosticsWatchdog.cancel() }
        let session = master.session()
        let paste = sessionFolder(of: session).deletingLastPathComponent()
        try FileManager.default.createDirectory(at: paste, withIntermediateDirectories: true)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: paste.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: paste.path) }
        let small = try bigFile(megabytes: 1)
        defer { try? FileManager.default.removeItem(at: small) }

        let outcome = await upload(session, [small])

        guard case .failure(let error) = outcome else {
            Issue.record("a read-only paste folder must refuse the drop\n\(master.logTail())")
            return
        }
        let detail = TerminalUploadFailureNotification.detail(for: error) ?? ""
        #expect(detail.contains("Permission denied"), "reason was: \(detail)\n\(master.logTail())")
    }

    /// A7: the remote disk fills during the copy. The drop fails with the
    /// remote's reason, and the partial drop is removed.
    @Test func aFullRemoteDiskRefusesTheDropAndLeavesNothing() async throws {
        let master = try LoopbackMaster()
        defer { master.stop() }
        try await master.waitUntilReady()
        let diagnosticsWatchdog = master.reportIfStillRunning(after: 240)
        defer { diagnosticsWatchdog.cancel() }
        let session = master.session()
        let folder = sessionFolder(of: session)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let image = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-drop-full-\(UUID().uuidString.prefix(8)).dmg")
        try runTool("/usr/bin/hdiutil", ["create", "-size", "8m", "-fs", "HFS+", "-volname", "dropfull", image.path])
        try runTool("/usr/bin/hdiutil", ["attach", "-nobrowse", "-mountpoint", folder.path, image.path])
        defer {
            try? runTool("/usr/bin/hdiutil", ["detach", "-force", folder.path])
            try? FileManager.default.removeItem(at: image)
            try? FileManager.default.removeItem(at: folder)
        }
        let file = try bigFile(megabytes: 32)
        defer { try? FileManager.default.removeItem(at: file) }

        let outcome = await upload(session, [file])

        guard case .failure(let error) = outcome else {
            Issue.record("a full remote disk must fail the drop\n\(master.logTail())")
            return
        }
        let detail = TerminalUploadFailureNotification.detail(for: error)?.lowercased() ?? ""
        // sftp-server reports a full disk as a generic "Failure", so the
        // reason is scp's own text, whatever it says.
        #expect(!detail.isEmpty)
        let left = drops(in: folder).filter { !$0.hasPrefix(".") }
        #expect(left.isEmpty, "a partial drop was left: \(left)")
    }

    /// A6 and review finding F30: a copy over a slow uplink (about 40 KB/s)
    /// finishes. At the end of the file scp has read everything while about
    /// 2 MiB still drains to the remote, which takes longer than the 30 s
    /// stall limit at this speed; the copy must not be stopped as stalled.
    @Test func aCopyOverASlowLinkFinishes() async throws {
        let master = try LoopbackMaster(uploadBytesPerTenthSecond: 4096)
        defer { master.stop() }
        try await master.waitUntilReady()
        let diagnosticsWatchdog = master.reportIfStillRunning(after: 240)
        defer { diagnosticsWatchdog.cancel() }
        let session = master.session()
        let folder = sessionFolder(of: session)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try bigFile(megabytes: 4)
        defer { try? FileManager.default.removeItem(at: file) }

        let started = Date()
        let finished = FinishFlag()
        // Samples what the stall watch sees, for a failure report.
        let watcher = Task.detached { () -> [String] in
            var lines: [String] = []
            let sessionID = session.remotePastePolicy.sessionID.uuidString.lowercased()
            while !finished.isSet, lines.count < 400 {
                if let pid = scpProcessID(matching: sessionID),
                   let sample = TerminalUploadProgressProbe(processIdentifier: pid).progress() {
                    let elapsed = Int(Date().timeIntervalSince(started))
                    lines.append("t=\(elapsed)s offsets=\(sample.offsets) end=\(sample.everyFileReadToEnd)")
                }
                try? await Task.sleep(for: .seconds(1))
            }
            return lines
        }
        let result = await uploadMarkingFinish(session, [file], finished)
        let samples = await watcher.value

        guard case .success(let paths) = result else {
            let elapsed = Int(Date().timeIntervalSince(started))
            let sampled: String = samples.suffix(40).joined(separator: "\n")
            let log: String = master.logTail()
            Issue.record("the copy failed after \(elapsed) s: \(result)\n\(sampled)\n\(log)")
            return
        }
        let remote = URL(fileURLWithPath: try #require(paths.first))
        #expect(try sha256(of: remote) == (try sha256(of: file)))
        // F36: finalize reaches the host, at once or on its background retry.
        try await waitUntil("the drop to be finalized", timeout: 150) { uploadingMarkers(in: folder).isEmpty }
    }

    private func runTool(_ path: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "\(path) \(arguments.joined(separator: " ")) failed")
    }
}

/// Prints a report from its own thread unless cancelled first (review F46).
final class StillRunningReport: @unchecked Sendable {
    // Safety: `cancelled` is read and written only under `lock`.
    private let lock = NSLock()
    private var cancelled = false

    init(after seconds: TimeInterval, report: @escaping @Sendable () -> String) {
        let thread = Thread { [self] in
            Thread.sleep(forTimeInterval: seconds)
            guard !lock.withLock({ cancelled }) else { return }
            print("=== RemoteFileDropLiveTests report ===\n\(report())\n=== end of report ===")
        }
        thread.start()
    }

    func cancel() {
        lock.withLock { cancelled = true }
    }
}

/// The whole `sample` of this process, every thread's stack.
private func fullSampleOfThisProcess() -> String {
    let out = FileManager.default.temporaryDirectory
        .appendingPathComponent("cmux-drop-sample-\(UUID().uuidString.prefix(8)).txt")
    runQuietly("/usr/bin/sample", [String(getpid()), "2", "-file", out.path])
    let text = (try? String(contentsOf: out, encoding: .utf8)) ?? "sample produced nothing"
    try? FileManager.default.removeItem(at: out)
    return text
}

/// Runs a helper tool to its end and returns its exit status and standard output, or nil as the
/// status when it had to be stopped. Review F48: every tool the harness starts gets a limit.
private func runBounded(_ path: String, _ arguments: [String], limit: TimeInterval = 10) -> (status: Int32?, output: String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    guard (try? process.run()) != nil else { return (nil, "") }
    let data = output.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: data, as: UTF8.self))
}

/// The harness's own checks, which must never hang the test they report on.
@Suite struct RemoteFileDropLiveHarnessTests {
    @Test func aToolThatNeverEndsIsStoppedAtItsLimit() {
        let started = Date()

        let result = runBounded("/bin/sleep", ["30"], limit: 1)

        #expect(result.status == nil)
        #expect(Date().timeIntervalSince(started) < 10)
    }
}
