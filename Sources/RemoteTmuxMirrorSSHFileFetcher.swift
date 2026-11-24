import CmuxCore
import CmuxFoundation
import Darwin
import Foundation

/// Fetches a remote file over a tmux mirror's shared ssh connection.
///
/// One ssh process runs ``RemoteTmuxMirrorFileFetchScript`` with the mirror's
/// ControlPath and `ControlMaster=no`, so it multiplexes over the connection the
/// mirror already authenticated and never becomes its master. It runs in its own
/// process group through ``TerminalUploadSubprocess``, writing straight into the
/// destination file, and the drop's stall rule (``TerminalUploadStallWatch``)
/// stops it once that file has stopped growing for `stallLimit` seconds.
struct RemoteTmuxMirrorSSHFileFetcher: RemoteTmuxMirrorFileFetching {
    let sshExecutable: String
    /// Seconds without a new byte after which the fetch stops.
    let stallLimit: TimeInterval
    /// The deadline for the short home-folder question.
    let stepTimeout: TimeInterval

    init(sshExecutable: String = "/usr/bin/ssh", stallLimit: TimeInterval = 30, stepTimeout: TimeInterval = 30) {
        self.sshExecutable = sshExecutable
        self.stallLimit = stallLimit
        self.stepTimeout = stepTimeout
    }

    func homeDirectory(of source: RemoteTmuxMirrorFileSource) async throws -> String {
        let folder = try Self.makeScratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = try Self.open(text: RemoteTmuxMirrorFileFetchScript.homeText, in: folder)
        defer { Darwin.close(script) }
        let process = try spawn(source: source, standardInput: script, standardOutput: nil)
        let result = await Self.wait(for: process) { process in
            process.waitForExit(timeout: stepTimeout)
        }
        try Task.checkCancellation()
        let home = String(data: result.output.standardOutput, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard result.exited, result.output.status == 0, home.hasPrefix("/") else {
            throw RemoteTmuxMirrorFileOpenRefusal.failed(
                host: source.hostName,
                path: "~",
                detail: Self.detail(result.output.standardError, exited: result.exited)
            )
        }
        return home
    }

    func fetch(_ request: RemoteTmuxMirrorFileFetchRequest) async throws -> RemoteTmuxMirrorFetchedFile {
        let host = request.source.hostName
        let firstPath = request.candidates.first ?? ""
        let folder = try Self.makeScratchFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let script = try Self.open(
            text: RemoteTmuxMirrorFileFetchScript(candidates: request.candidates, byteLimit: request.byteLimit).text,
            in: folder
        )
        defer { Darwin.close(script) }
        let output = Darwin.open(request.destination.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard output >= 0 else {
            throw RemoteTmuxMirrorFileOpenRefusal.cacheUnavailable(path: request.destination.deletingLastPathComponent().path)
        }
        var delivered = false
        defer {
            Darwin.close(output)
            if !delivered { try? FileManager.default.removeItem(at: request.destination) }
        }

        let process = try spawn(source: request.source, standardInput: script, standardOutput: output)
        let stallLimit = stallLimit
        let result = await Self.wait(for: process) { process in
            Self.waitWhileGrowing(process, file: output, stallLimit: stallLimit)
        }
        try Task.checkCancellation()

        let errorText = String(data: result.output.standardError, encoding: .utf8) ?? ""
        let report = RemoteTmuxMirrorFileFetchScript.report(fromStandardError: errorText)
        let path = report.index.flatMap { request.candidates.indices.contains($0) ? request.candidates[$0] : nil }
            ?? firstPath
        guard result.exited else {
            throw RemoteTmuxMirrorFileOpenRefusal.stalled(host: host, path: path)
        }
        switch RemoteTmuxMirrorFileFetchScript.Status(rawValue: result.output.status) {
        case .sent:
            var info = stat()
            let received = fstat(output, &info) == 0 ? Int64(info.st_size) : 0
            guard received <= request.byteLimit else {
                throw RemoteTmuxMirrorFileOpenRefusal.tooLarge(host: host, path: path, byteCount: received)
            }
            delivered = true
            return RemoteTmuxMirrorFetchedFile(remotePath: path, byteCount: received)
        case .notFound:
            throw RemoteTmuxMirrorFileOpenRefusal.notFound(host: host, path: firstPath)
        case .notRegularFile:
            throw RemoteTmuxMirrorFileOpenRefusal.notRegularFile(host: host, path: path)
        case .unreadable:
            throw RemoteTmuxMirrorFileOpenRefusal.unreadable(host: host, path: path)
        case .tooLarge:
            throw RemoteTmuxMirrorFileOpenRefusal.tooLarge(
                host: host, path: path, byteCount: report.size ?? request.byteLimit + 1
            )
        case nil:
            throw RemoteTmuxMirrorFileOpenRefusal.failed(
                host: host, path: path, detail: Self.detail(result.output.standardError, exited: true)
            )
        }
    }

    // MARK: - Process

    private func spawn(
        source: RemoteTmuxMirrorFileSource,
        standardInput: Int32,
        standardOutput: Int32?
    ) throws -> TerminalUploadSubprocess {
        let options = ["ControlPath=\(source.controlPath)"]
        let arguments = WorkspaceRemoteConfiguration(
            destination: source.destination,
            port: source.port,
            identityFile: source.identityFile,
            sshOptions: options,
            localProxyPort: nil,
            relayPort: nil,
            relayID: nil,
            relayToken: nil,
            localSocketPath: nil,
            terminalStartupCommand: nil
        ).batchSSHCommandArguments(
            command: RemoteTmuxMirrorFileFetchScript.remoteCommand,
            effectiveSSHOptions: options
        )
        return try TerminalUploadSubprocess.spawn(
            executable: sshExecutable,
            arguments: arguments,
            environment: SSHAgentSocketResolver().environmentForIdentityAgent(in: options),
            standardInput: standardInput,
            standardOutput: standardOutput
        )
    }

    private struct Outcome: Sendable {
        let exited: Bool
        let output: TerminalUploadSubprocess.Result
    }

    /// Runs `waitForExit` off the cooperative pool, stops the process if it did not
    /// exit, and reaps it. Cancelling the task signals the whole process group,
    /// which ends the wait.
    private static func wait(
        for process: TerminalUploadSubprocess,
        _ waitForExit: @escaping @Sendable (TerminalUploadSubprocess) -> Bool
    ) async -> Outcome {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                // A blocking kqueue wait belongs on a thread of its own, not on the
                // cooperative pool (as the drop's uploader runs it).
                DispatchQueue.global(qos: .userInitiated).async {
                    let exited = waitForExit(process)
                    if !exited { process.stop() }
                    continuation.resume(returning: Outcome(exited: exited, output: process.finish()))
                }
            }
        } onCancel: {
            process.signalGroup(SIGTERM)
        }
    }

    /// Waits for the process to exit while the file it writes keeps growing.
    /// Returns false once the file has not grown for `stallLimit` seconds.
    private static func waitWhileGrowing(
        _ process: TerminalUploadSubprocess,
        file: Int32,
        stallLimit: TimeInterval
    ) -> Bool {
        let sampleInterval = min(1, stallLimit / 4)
        var watch = TerminalUploadStallWatch(
            limit: stallLimit,
            drainLimit: stallLimit,
            start: ProcessInfo.processInfo.systemUptime
        )
        while !process.waitForExit(timeout: sampleInterval) {
            var info = stat()
            let progress = fstat(file, &info) == 0
                ? TerminalUploadProgress(offsets: [Int64(info.st_size)], everyFileReadToEnd: false)
                : nil
            if watch.hasStalled(progress: progress, at: ProcessInfo.processInfo.systemUptime) {
                return false
            }
        }
        return true
    }

    // MARK: - Files

    private static func makeScratchFolder() throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-remote-fetch-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        return folder
    }

    /// Writes `text` to a new file in `folder` and returns it open for reading.
    private static func open(text: String, in folder: URL) throws -> Int32 {
        let url = folder.appendingPathComponent("script.sh")
        try Data(text.utf8).write(to: url, options: .withoutOverwriting)
        let descriptor = Darwin.open(url.path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        return descriptor
    }

    private static func detail(_ standardError: Data, exited: Bool) -> String {
        let text = RemoteTmuxMirrorFileFetchScript.diagnostic(
            fromStandardError: String(data: standardError, encoding: .utf8) ?? ""
        )
        let cleaned = TerminalUploadFailureNotification.sanitized(text)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !cleaned.isEmpty { return cleaned }
        return exited
            ? String(localized: "remoteLink.error.sshFailed", defaultValue: "ssh failed without a message.")
            : String(localized: "remoteLink.error.noAnswer", defaultValue: "the host did not answer in time.")
    }
}
