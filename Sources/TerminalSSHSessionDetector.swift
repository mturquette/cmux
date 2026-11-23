import CmuxCloud
import CmuxFoundation
import CmuxSettings
import CmuxRemoteSession
import Foundation
import Darwin

struct DetectedSSHSession: Equatable, Sendable {
    let destination: String
    let port: Int?
    let identityFile: String?
    let configFile: String?
    let jumpHost: String?
    let controlPath: String?
    let useIPv4: Bool
    let useIPv6: Bool
    let forwardAgent: Bool
    let compressionEnabled: Bool
    let sshOptions: [String]
    let remotePastePolicy: RemotePasteFileTransferPolicy
    /// Seconds a file copy may go without progress before it is stopped as
    /// stalled. A copy that keeps moving has no deadline, however large (R7).
    let copyStallLimit: TimeInterval
    /// The deadline for the short ssh steps around a copy: preparing the
    /// drop's folder, finalizing it, and removing a failed drop. A macOS
    /// remote can take ten seconds or more to start an ssh session when it is
    /// busy, and on a slow link a new session over the shared connection
    /// waits behind every copy still in flight on it.
    let remoteStepTimeout: TimeInterval

    static func ==(lhs: DetectedSSHSession, rhs: DetectedSSHSession) -> Bool {
        lhs.destination == rhs.destination &&
            lhs.port == rhs.port &&
            lhs.identityFile == rhs.identityFile &&
            lhs.configFile == rhs.configFile &&
            lhs.jumpHost == rhs.jumpHost &&
            lhs.controlPath == rhs.controlPath &&
            lhs.useIPv4 == rhs.useIPv4 &&
            lhs.useIPv6 == rhs.useIPv6 &&
            lhs.forwardAgent == rhs.forwardAgent &&
            lhs.compressionEnabled == rhs.compressionEnabled &&
            lhs.sshOptions == rhs.sshOptions
    }

    init(
        destination: String,
        port: Int?,
        identityFile: String?,
        configFile: String?,
        jumpHost: String?,
        controlPath: String?,
        useIPv4: Bool,
        useIPv6: Bool,
        forwardAgent: Bool,
        compressionEnabled: Bool,
        sshOptions: [String],
        remotePastePolicy: RemotePasteFileTransferPolicy = RemotePasteFileTransferPolicy(),
        copyStallLimit: TimeInterval = 30,
        remoteStepTimeout: TimeInterval = 30
    ) {
        self.destination = destination
        self.port = port
        self.identityFile = identityFile
        self.configFile = configFile
        self.jumpHost = jumpHost
        self.controlPath = controlPath
        self.useIPv4 = useIPv4
        self.useIPv6 = useIPv6
        self.forwardAgent = forwardAgent
        self.compressionEnabled = compressionEnabled
        self.sshOptions = sshOptions
        self.remotePastePolicy = remotePastePolicy
        self.copyStallLimit = copyStallLimit
        self.remoteStepTimeout = remoteStepTimeout
    }

    /// A short ssh step around a copy did not finish in time. The copy itself
    /// may be fine; the host, or the shared connection, was too slow to answer.
    struct RemoteStepTimeout: LocalizedError, Equatable, Sendable {
        let host: String

        var errorDescription: String? {
            String.localizedStringWithFormat(
                String(
                    localized: "detectedSSH.fileDrop.error.remoteStepTimedOut",
                    defaultValue: "%@ did not respond in time to start the upload. Check the remote host and network connection, then try again."
                ),
                host
            )
        }
    }

    func uploadDroppedFiles(
        _ fileURLs: [URL],
        operation: TerminalImageTransferOperation,
        completion: @escaping (Result<[String], Error>) -> Void
    ) {
        let session = self
        DispatchQueue.global(qos: .userInitiated).async {
            let result: Result<[String], Error>
            do {
                let remotePaths = try session.uploadDroppedFilesSync(fileURLs, operation: operation)
                do {
                    try operation.throwIfCancelled()
                    result = .success(remotePaths)
                } catch {
                    session.cleanupUploadedRemotePathsAsync(remotePaths)
                    result = .failure(error)
                }
            } catch {
                result = .failure(error)
            }
            DispatchQueue.main.async {
                if operation.isCancelled {
                    if case .success(let remotePaths) = result {
                        session.cleanupUploadedRemotePathsAsync(remotePaths)
                    }
                    completion(.failure(TerminalImageTransferExecutionError.cancelled))
                } else {
                    completion(result)
                }
            }
        }
    }

    func uploadDroppedFiles(
        _ fileURLs: [URL],
        completion: @escaping (Result<[String], Error>) -> Void
    ) {
        uploadDroppedFiles(
            fileURLs,
            operation: TerminalImageTransferOperation(),
            completion: completion
        )
    }

#if DEBUG
    typealias ProcessOverrideResultForTesting = (
        status: Int32,
        stdout: String,
        stderr: String
    )

    static var runProcessOverrideForTesting: ((
        String,
        [String],
        TimeInterval,
        TerminalImageTransferOperation?
    ) throws -> ProcessOverrideResultForTesting)?

    func uploadDroppedFilesSyncForTesting(
        _ fileURLs: [URL],
        operation: TerminalImageTransferOperation = TerminalImageTransferOperation()
    ) throws -> [String] {
        try uploadDroppedFilesSync(fileURLs, operation: operation)
    }

    /// Runs `executable` the way a file copy runs, with the copy's deadline
    /// rules, bypassing ``runProcessOverrideForTesting``.
    func runCopyForTesting(
        executable: String,
        arguments: [String],
        standardInput: FileHandle? = nil,
        operation: TerminalImageTransferOperation = TerminalImageTransferOperation()
    ) throws -> ProcessOverrideResultForTesting {
        let result = try runCopy(
            executable: executable,
            arguments: arguments,
            operation: operation,
            standardInput: standardInput,
            allowOverride: false
        )
        return (result.status, result.stdout, result.stderr)
    }

    /// Runs `executable` the way a short ssh step runs, with a fixed
    /// deadline, bypassing ``runProcessOverrideForTesting``.
    func runStepForTesting(
        executable: String,
        arguments: [String],
        timeout: TimeInterval
    ) throws -> ProcessOverrideResultForTesting {
        let result = try runProcess(
            executable: executable,
            arguments: arguments,
            timeout: timeout,
            allowOverride: false
        )
        return (result.status, result.stdout, result.stderr)
    }
#endif

    func uploadDroppedFilesSync(
        _ fileURLs: [URL],
        operation: TerminalImageTransferOperation,
        managedDevicePolicy: ManagedDevicePolicy = ManagedDevicePolicy()
    ) throws -> [String] {
        // `DisableFileTransfer` (MDM): the detected-SSH transfer is cmux
        // mediating an upload, so it fails closed. A user's own `scp` typed
        // into the same terminal is deliberately out of scope.
        guard !managedDevicePolicy.isEnforced(.disableFileTransfer) else {
            throw ManagedFileTransferPolicy.refusalError()
        }
        guard !fileURLs.isEmpty else { return [] }
        // A folder that cannot arrive whole is refused before anything reaches
        // the remote, so a refusal never leaves a partial copy behind.
        if let refusal = TerminalRemoteDropItemCheck().folderRefusal(for: fileURLs) {
            throw refusal
        }

        // Each drop gets its own folder, and every item keeps its own name (Q-I3).
        let dropID = UUID()
        let itemNames = remotePastePolicy.remoteItemNames(for: fileURLs.map(\.standardizedFileURL))
        var uploadedRemotePaths: [String] = []
        var dropPrepared = false
        do {
            try operation.throwIfCancelled()
            let remoteHomeDirectory = try prepareRemotePasteDirectory(creatingDrop: dropID)
            dropPrepared = true
            let dropDirectory = remotePastePolicy.dropDirectoryPath(
                dropID: dropID,
                homeDirectory: remoteHomeDirectory
            )
            for (localURL, itemName) in zip(fileURLs, itemNames) {
                try operation.throwIfCancelled()
                let normalizedLocalURL = localURL.standardizedFileURL
                guard normalizedLocalURL.isFileURL else {
                    throw NSError(domain: "cmux.detected-ssh.drop", code: 1, userInfo: [
                        NSLocalizedDescriptionKey: String(
                            localized: "detectedSSH.fileDrop.error.notFileURL",
                            defaultValue: "Couldn't upload the dropped item because it isn't a local file. Drop a file from Finder, then try again."
                        ),
                    ])
                }

                let remotePath = dropDirectory + "/" + itemName
                uploadedRemotePaths.append(remotePath)
                let result = try runCopy(
                    executable: "/usr/bin/scp",
                    arguments: scpArguments(
                        localPath: normalizedLocalURL.path,
                        remotePath: remotePath,
                        recursive: Self.isFolder(normalizedLocalURL)
                    ),
                    operation: operation
                )
                guard result.status == 0 else {
                    // scp's own stderr is the only thing that says WHY, and it is
                    // often the whole answer — "Permission denied
                    // (keyboard-interactive)" for a host whose 2FA this transport
                    // cannot answer, say, which the generic "check the host is
                    // reachable" actively misdirects away from. It is already
                    // captured, so carry it.
                    let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    let message: String
                    if detail.isEmpty {
                        message = String(
                            localized: "detectedSSH.fileDrop.error.uploadFailed",
                            defaultValue: "Couldn't upload the file to the remote session. Check that the remote host is reachable, then try again."
                        )
                    } else {
                        message = String.localizedStringWithFormat(
                            String(
                                localized: "detectedSSH.fileDrop.error.uploadFailedWithDetail",
                                defaultValue: "Couldn't upload the file to the remote session: %@"
                            ),
                            detail
                        )
                    }
                    throw NSError(domain: "cmux.detected-ssh.drop", code: 2, userInfo: [
                        NSLocalizedDescriptionKey: message,
                    ])
                }

            }
            try finalizeCopiedDrop(dropID)

            return uploadedRemotePaths
        } catch {
            if dropPrepared {
                cleanupRemoteDrops([dropID])
            }
            throw error
        }
    }

    private func prepareRemotePasteDirectory(creatingDrop dropID: UUID) throws -> String {
        let script = remotePastePolicy.maintenanceScript(creatingDrop: dropID)
        let result = try runProcess(
            executable: "/usr/bin/ssh",
            arguments: sshArguments(command: "sh -c \(Self.shellSingleQuoted(script))"),
            timeout: remoteStepTimeout
        )
        guard result.status == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = detail.isEmpty
                ? String(
                    localized: "detectedSSH.fileDrop.error.uploadFailed",
                    defaultValue: "Couldn't upload the file to the remote session. Check that the remote host is reachable, then try again."
                )
                : String.localizedStringWithFormat(
                    String(
                        localized: "detectedSSH.fileDrop.error.uploadFailedWithDetail",
                        defaultValue: "Couldn't upload the file to the remote session: %@"
                    ),
                    detail
                )
            throw NSError(domain: "cmux.detected-ssh.drop", code: 3, userInfo: [
                NSLocalizedDescriptionKey: message,
            ])
        }
        guard let remoteHomeDirectory = remotePastePolicy.remoteHomeDirectory(
            fromMaintenanceOutput: result.stdout
        ) else {
            throw NSError(domain: "cmux.detected-ssh.drop", code: 5, userInfo: [
                NSLocalizedDescriptionKey: String(
                    localized: "detectedSSH.fileDrop.error.uploadFailed",
                    defaultValue: "Couldn't upload the file to the remote session. Check that the remote host is reachable, then try again."
                ),
            ])
        }
        return remoteHomeDirectory
    }

    /// The deadline for a step retried in the background, where nobody waits
    /// on it: long enough for a session queued behind a large copy on a slow
    /// shared connection.
    private static let backgroundRetryTimeout: TimeInterval = 300

    /// Finalizes a drop whose items have all arrived.
    ///
    /// The drop's folder was created with mode 700, so its items are already
    /// private. When the host does not answer the finalize step in time (it is
    /// busy, or its session waits behind another copy on the shared
    /// connection), the paths are delivered anyway and finalize is retried
    /// once in the background. Until it runs, the drop keeps its uploading
    /// marker, so no other drop's size cap removes it. A finalize the remote
    /// refuses still fails the drop.
    private func finalizeCopiedDrop(_ dropID: UUID) throws {
        do {
            try finalizeRemotePasteDrop(dropID, timeout: remoteStepTimeout)
        } catch is RemoteStepTimeout {
#if DEBUG
            cmuxDebugLog("terminal.remotePasteDrop.finalizeRetry drop=\(dropID.uuidString.lowercased())")
#endif
            retryInBackground { session in
                try session.finalizeRemotePasteDrop(dropID, timeout: Self.backgroundRetryTimeout)
            }
        }
    }

    /// Runs `step` once more off the calling thread, ignoring its outcome.
    /// The step blocks on a helper process, so it runs on a dispatch queue
    /// rather than the Swift concurrency pool.
    private func retryInBackground(_ step: @escaping @Sendable (DetectedSSHSession) throws -> Void) {
        let session = self
        DispatchQueue.global(qos: .utility).async {
            _ = try? step(session)
        }
    }

    private func finalizeRemotePasteDrop(_ dropID: UUID, timeout: TimeInterval) throws {
        let script = remotePastePolicy.finalizeScript(forDrop: dropID)
        let result = try runProcess(
            executable: "/usr/bin/ssh",
            arguments: sshArguments(command: "sh -c \(Self.shellSingleQuoted(script))"),
            timeout: timeout
        )
        guard result.status == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            let message = detail.isEmpty
                ? String(
                    localized: "detectedSSH.fileDrop.error.uploadFailed",
                    defaultValue: "Couldn't upload the file to the remote session. Check that the remote host is reachable, then try again."
                )
                : String.localizedStringWithFormat(
                    String(
                        localized: "detectedSSH.fileDrop.error.uploadFailedWithDetail",
                        defaultValue: "Couldn't upload the file to the remote session: %@"
                    ),
                    detail
                )
            throw NSError(domain: "cmux.detected-ssh.drop", code: 4, userInfo: [
                NSLocalizedDescriptionKey: message,
            ])
        }
    }

    /// Whether `fileURL` names a folder, directly or through a link; scp
    /// copies a folder only with `-r`.
    private static func isFolder(_ fileURL: URL) -> Bool {
        (try? fileURL.resolvingSymlinksInPath().resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
    }

    private func scpArguments(localPath: String, remotePath: String, recursive: Bool = false) -> [String] {
        var args: [String] = [
            "-q",
        ]
        if recursive {
            args.append("-r")
        }
        args += [
            "-o", "ConnectTimeout=6",
            "-o", "ServerAliveInterval=20",
            "-o", "ServerAliveCountMax=2",
            "-o", "BatchMode=yes",
            "-o", "ControlMaster=no",
        ]
        // Uploads and their cleanup run beside the user's session and never
        // become its master, so they forward nothing even when that session
        // used `-A`. Ahead of the user's options: OpenSSH keeps the first value.
        args += SSHBackgroundForwarding.allOff.optionArguments

        if useIPv4 {
            args.append("-4")
        } else if useIPv6 {
            args.append("-6")
        }
        if compressionEnabled {
            args.append("-C")
        }
        if let configFile, !configFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args += ["-F", configFile]
        }
        if let jumpHost, !jumpHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args += ["-J", jumpHost]
        }
        if let port {
            args += ["-P", String(port)]
        }
        if let identityFile, !identityFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args += ["-i", identityFile]
        }
        if let controlPath,
           !controlPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !Self.hasSSHOptionKey(sshOptions, key: "ControlPath") {
            args += ["-o", "ControlPath=\(controlPath)"]
        }
        if !Self.hasSSHOptionKey(sshOptions, key: "StrictHostKeyChecking") {
            args += ["-o", "StrictHostKeyChecking=accept-new"]
        }
        let nonInteractiveSSHOptions = SSHAgentSocketResolver().nonInteractiveOptions(
            from: sshOptions
        )
        for option in nonInteractiveSSHOptions {
            args += ["-o", option]
        }

        args += ["--", localPath, "\(Self.scpRemoteDestination(destination)):\(remotePath)"]
        return args
    }

    private func sshArguments(command: String) -> [String] {
        var args: [String] = ["-T"] + SSHHostConfiguredRemoteCommand().overrideArguments
        args += [
            "-o", "ConnectTimeout=6",
            "-o", "ServerAliveInterval=20",
            "-o", "ServerAliveCountMax=2",
            "-o", "BatchMode=yes",
            "-o", "ControlMaster=no",
        ]
        // Uploads and their cleanup run beside the user's session and never
        // become its master, so they forward nothing even when that session
        // used `-A`. Ahead of the user's options: OpenSSH keeps the first value.
        args += SSHBackgroundForwarding.allOff.optionArguments

        if useIPv4 {
            args.append("-4")
        } else if useIPv6 {
            args.append("-6")
        }
        if compressionEnabled {
            args.append("-C")
        }
        if let configFile, !configFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args += ["-F", configFile]
        }
        if let jumpHost, !jumpHost.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args += ["-J", jumpHost]
        }
        if let port {
            args += ["-p", String(port)]
        }
        if let identityFile, !identityFile.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            args += ["-i", identityFile]
        }
        if let controlPath,
           !controlPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !Self.hasSSHOptionKey(sshOptions, key: "ControlPath") {
            args += ["-o", "ControlPath=\(controlPath)"]
        }
        if !Self.hasSSHOptionKey(sshOptions, key: "StrictHostKeyChecking") {
            args += ["-o", "StrictHostKeyChecking=accept-new"]
        }
        for option in sshOptions {
            args += ["-o", option]
        }

        args += ["--", destination, command]
        return args
    }

    /// Removes whole drops from the remote, such as one that failed part way.
    /// When that does not succeed in time, it is retried once in the
    /// background with a longer deadline (F37). A drop that still cannot be
    /// removed keeps its uploading marker, and the next drop prepared on the
    /// host removes it once it has been left unchanged for an hour.
    private func cleanupRemoteDrops(_ dropIDs: [UUID]) {
        guard !dropIDs.isEmpty else { return }
        if (try? removeRemoteDrops(dropIDs, timeout: 8))?.status == 0 { return }
#if DEBUG
        cmuxDebugLog("terminal.remotePasteDrop.cleanupRetry drops=\(dropIDs.count)")
#endif
        retryInBackground { session in
            _ = try session.removeRemoteDrops(dropIDs, timeout: Self.backgroundRetryTimeout)
        }
    }

    private func removeRemoteDrops(_ dropIDs: [UUID], timeout: TimeInterval) throws -> CommandResult {
        let cleanupScript = remotePastePolicy.cleanupScript(forDrops: dropIDs)
        return try runProcess(
            executable: "/usr/bin/ssh",
            arguments: sshArguments(command: "sh -c \(Self.shellSingleQuoted(cleanupScript))"),
            timeout: timeout
        )
    }

    /// Removes the drops that hold `remotePaths`, for an upload cancelled after
    /// it finished. Every uploaded path sits directly in its drop's folder.
    private func cleanupUploadedRemotePathsAsync(_ remotePaths: [String]) {
        let dropIDs = Array(Set(remotePaths.compactMap { path in
            UUID(uuidString: ((path as NSString).deletingLastPathComponent as NSString).lastPathComponent)
        }))
        guard !dropIDs.isEmpty else { return }
        let session = self
        DispatchQueue.global(qos: .utility).async {
            session.cleanupRemoteDrops(dropIDs)
        }
    }

    private struct CommandResult {
        let status: Int32
        let stdout: String
        let stderr: String
    }

    /// Runs one file copy (scp). Its deadline rules live here, so the upload and
    /// its tests use the same ones.
    private func runCopy(
        executable: String,
        arguments: [String],
        operation: TerminalImageTransferOperation,
        standardInput: FileHandle? = nil,
        allowOverride: Bool = true
    ) throws -> CommandResult {
        try runProcess(
            executable: executable,
            arguments: arguments,
            timeout: .infinity,
            operation: operation,
            standardInput: standardInput,
            allowOverride: allowOverride,
            stallLimit: copyStallLimit
        )
    }

    /// Runs an SSH transfer subprocess with a deadline and optional cancellation, capturing its output.
    ///
    /// With `stallLimit`, `timeout` is ignored: the process may run as long as
    /// it keeps making progress, and is stopped once its open files' read
    /// offsets have not moved for `stallLimit` seconds.
    private func runProcess(
        executable: String,
        arguments: [String],
        timeout: TimeInterval,
        operation: TerminalImageTransferOperation? = nil,
        standardInput: FileHandle? = nil,
        allowOverride: Bool = true,
        stallLimit: TimeInterval? = nil
    ) throws -> CommandResult {
#if DEBUG
        if allowOverride, let runProcessOverrideForTesting = Self.runProcessOverrideForTesting {
            let result = try runProcessOverrideForTesting(executable, arguments, timeout, operation)
            return CommandResult(status: result.status, stdout: result.stdout, stderr: result.stderr)
        }
#endif

#if DEBUG
        cmuxDebugLog(
            "terminal.remotePasteProcess.start " +
                "executable=\(executable) args=\(arguments.joined(separator: " | "))"
        )
#endif

        try operation?.throwIfCancelled()
        // Its own process group, so a stop reaches scp's ssh child too (F35).
        let process = try TerminalUploadSubprocess.spawn(
            executable: executable,
            arguments: arguments,
            environment: SSHAgentSocketResolver().environmentForIdentityAgent(in: sshOptions),
            standardInput: standardInput?.fileDescriptor
        )
        operation?.installCancellationHandler {
            process.signalGroup(SIGTERM)
        }
        defer { operation?.clearCancellationHandler() }

        let exited = Self.waitForExit(
            process,
            timeout: timeout,
            stallLimit: stallLimit,
            operation: operation
        )
        if !exited {
            process.stop()
        }
        let result = process.finish()
        let stdout = String(data: result.standardOutput, encoding: .utf8) ?? ""
        let stderr = String(data: result.standardError, encoding: .utf8) ?? ""
#if DEBUG
        cmuxDebugLog(
                "terminal.remotePasteProcess.end " +
                "executable=\(executable) status=\(result.status) exited=\(exited) " +
                "stdout=\(Self.processOutputSnippet(stdout)) stderr=\(Self.processOutputSnippet(stderr))"
        )
#endif
        if operation?.isCancelled == true {
            throw TerminalImageTransferExecutionError.cancelled
        }
        guard exited else {
            // A copy that stopped making progress, and a short step the host
            // did not answer in time, are different failures with different
            // remedies, so they say different things (F36).
            guard stallLimit != nil else {
                throw RemoteStepTimeout(host: destination)
            }
            throw NSError(domain: "cmux.detected-ssh.drop", code: 3, userInfo: [
                NSLocalizedDescriptionKey: String(
                    localized: "detectedSSH.fileDrop.error.scpTimedOut",
                    defaultValue: "File transfer timed out. Check the remote host and network connection, then try again."
                ),
            ])
        }
        return CommandResult(status: result.status, stdout: stdout, stderr: stderr)
    }

    /// Waits for the process to exit. Returns false when it ran out of time,
    /// or was cancelled: past `timeout`, or, with `stallLimit`, that long
    /// without its open files' read offsets moving. Each wait ends on the
    /// exit itself; the samples in between only feed the stall watch.
    private static func waitForExit(
        _ process: TerminalUploadSubprocess,
        timeout: TimeInterval,
        stallLimit: TimeInterval?,
        operation: TerminalImageTransferOperation?
    ) -> Bool {
        guard let stallLimit else {
            return process.waitForExit(timeout: timeout)
        }
        let probe = TerminalUploadProgressProbe(processIdentifier: process.processIdentifier)
        let sampleInterval = min(1, stallLimit / 4)
        // A drain of the ~2 MiB scp keeps in flight gets ten times the stall
        // limit: 300 s for the default 30 s, enough down to about 7 KB/s.
        var watch = TerminalUploadStallWatch(
            limit: stallLimit,
            drainLimit: stallLimit * 10,
            start: ProcessInfo.processInfo.systemUptime
        )
        while !process.waitForExit(timeout: sampleInterval) {
            if operation?.isCancelled == true { return false }
            if watch.hasStalled(progress: probe.progress(), at: ProcessInfo.processInfo.systemUptime) {
                return false
            }
        }
        return true
    }

    private static func hasSSHOptionKey(_ options: [String], key: String) -> Bool {
        let loweredKey = key.lowercased()
        return options.contains { optionKey($0) == loweredKey }
    }

    private static func optionKey(_ option: String) -> String? {
        let trimmed = option.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return trimmed
            .split(whereSeparator: { $0 == "=" || $0.isWhitespace })
            .first
            .map(String.init)?
            .lowercased()
    }

    /// Escapes line breaks and limits captured output to 240 characters for process diagnostics.
    private static func processOutputSnippet(_ output: String) -> String {
        let normalized = output
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        return String(normalized.prefix(240))
    }

    private static func scpRemoteDestination(_ destination: String) -> String {
        let trimmedDestination = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDestination.isEmpty else { return destination }

        let parts = trimmedDestination.split(separator: "@", maxSplits: 1, omittingEmptySubsequences: false)
        let userPart: String?
        let hostPart: String
        if parts.count == 2 {
            userPart = String(parts[0])
            hostPart = String(parts[1])
        } else {
            userPart = nil
            hostPart = trimmedDestination
        }

        guard shouldBracketIPv6Literal(hostPart) else {
            return trimmedDestination
        }

        let bracketedHost = "[\(hostPart)]"
        if let userPart {
            return "\(userPart)@\(bracketedHost)"
        }
        return bracketedHost
    }

    private static func shouldBracketIPv6Literal(_ host: String) -> Bool {
        let trimmedHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmedHost.isEmpty &&
            trimmedHost.contains(":") &&
            !trimmedHost.hasPrefix("[") &&
            !trimmedHost.hasSuffix("]")
    }

    private static func shellSingleQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\"'\"'") + "'"
    }

#if DEBUG
    func scpArgumentsForTesting(localPath: String, remotePath: String) -> [String] {
        scpArguments(localPath: localPath, remotePath: remotePath)
    }
#endif
}

enum TerminalSSHSessionDetector {
    private static let noArgumentFlags = Set("46AaCfGgKkMNnqsTtVvXxYy")
    private static let nonInteractiveFlags = Set("nNGV")
    private static let valueArgumentFlags = Set("BbcDEeFIiJLlmOopQRSWw")

    struct ProcessSnapshot: Equatable {
        let pid: Int32
        let pgid: Int32
        let tpgid: Int32
        let tty: String
        let executableName: String
    }

    static func detect(forTTY ttyName: String) -> DetectedSSHSession? {
        let normalizedTTY = normalizeTTYName(ttyName)
        guard !normalizedTTY.isEmpty else { return nil }
        let processes = processSnapshots(forTTY: normalizedTTY)
        guard !processes.isEmpty else { return nil }

        var argumentsByPID: [Int32: [String]] = [:]
        for process in processes where isForegroundRemoteShellProcess(process, ttyName: normalizedTTY) {
            if let args = commandLineArguments(forPID: process.pid) {
                argumentsByPID[process.pid] = args
            }
        }

        return detectForTesting(
            ttyName: normalizedTTY,
            processes: processes,
            argumentsByPID: argumentsByPID
        )
    }

    static func detectForTesting(
        ttyName: String,
        processes: [ProcessSnapshot],
        argumentsByPID: [Int32: [String]]
    ) -> DetectedSSHSession? {
        let normalizedTTY = normalizeTTYName(ttyName)
        guard !normalizedTTY.isEmpty else { return nil }

        let candidates = processes
            .filter { isForegroundRemoteShellProcess($0, ttyName: normalizedTTY) }
            .sorted { lhs, rhs in
                if lhs.pid != rhs.pid { return lhs.pid > rhs.pid }
                return lhs.pgid > rhs.pgid
            }

        for candidate in candidates {
            guard let transport = RemoteShellTransport(executableName: candidate.executableName),
                  let arguments = argumentsByPID[candidate.pid] else {
                continue
            }
            if case .ssh = transport,
               !isInteractiveSSHArguments(arguments, allowsForcedTTYRemoteCommand: true) {
                continue
            }
            guard let session = parseCommandLine(arguments, for: transport) else {
                continue
            }
            return session
        }

        return nil
    }

    /// Builds a restore binding for a foreground, interactive plain-SSH
    /// process. Managed `cmux ssh` wrappers are excluded because their stable
    /// remote PTY binding is authoritative; this path is only the muscle-memory
    /// `ssh host` command typed into a local pane.
    static func resumeBinding(
        processName: String,
        processPath: String?,
        arguments: [String],
        environment: [String: String],
        capturedAt: TimeInterval = Date().timeIntervalSince1970
    ) -> SurfaceResumeBindingSnapshot? {
        let executableName = processPath ?? processName
        guard let transport = RemoteShellTransport(executableName: executableName),
              case .ssh = transport,
              !isManagedSSHWrapper(environment: environment),
              isInteractiveSSHArguments(arguments),
              let session = parseSSHCommandLine(arguments) else {
            return nil
        }

        // libproc's argv[0] is often the bare `ssh` name even when the
        // process was launched from a company wrapper or an absolute path.
        // Preserve the resolved executable path so restore does not silently
        // switch binaries (or fail when that bare name is not on PATH).
        let resolvedExecutable = processPath?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
        let launchArguments: [String] = {
            guard let resolvedExecutable, !arguments.isEmpty else { return arguments }
            return [resolvedExecutable] + arguments.dropFirst()
        }()
        let command = launchArguments
            .map(SurfaceResumeBindingSnapshot.shellSingleQuoted)
            .joined(separator: " ")
        guard SurfaceResumeCommandCanonicalizer.isShellExpansionSafeCommand(command) else {
            return nil
        }
        let cwd = environment["CMUX_AGENT_LAUNCH_CWD"] ?? environment["PWD"]
        return SurfaceResumeBindingSnapshot(
            name: "ssh \(session.destination)",
            kind: "ssh",
            command: command,
            cwd: cwd,
            source: "process-detected",
            launchCommand: AgentLaunchCommandSnapshot(
                launcher: nil,
                executablePath: resolvedExecutable ?? launchArguments.first,
                arguments: launchArguments,
                workingDirectory: cwd,
                environment: nil,
                capturedAt: capturedAt,
                source: "process-detected"
            ),
            autoResume: true,
            updatedAt: capturedAt
        )
    }

    static func normalizeTTYName(_ ttyName: String) -> String {
        let trimmed = ttyName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        if let lastComponent = trimmed.split(separator: "/").last {
            return String(lastComponent)
        }
        return trimmed
    }

    static func isForegroundRemoteShellProcess(_ process: ProcessSnapshot, ttyName: String) -> Bool {
        normalizeTTYName(process.tty) == normalizeTTYName(ttyName) &&
            RemoteShellTransport(executableName: process.executableName) != nil &&
            process.pgid > 0 &&
            process.tpgid > 0 &&
            process.pgid == process.tpgid
    }

    private static func isManagedSSHWrapper(environment: [String: String]) -> Bool {
        [
            "CMUX_SSH_PTY_SESSION_ID",
            "CMUX_REMOTE_PTY_SESSION_ID",
            "CMUX_SSH_ATTEMPT_ID",
            "CMUX_SSH_STARTUP_PID",
        ].contains { key in
            guard let value = environment[key] else { return false }
            return !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private static func isInteractiveSSHArguments(
        _ arguments: [String],
        allowsForcedTTYRemoteCommand: Bool = false
    ) -> Bool {
        guard !arguments.isEmpty else { return false }
        var index = RemoteShellSessionParsing.normalizedExecutableName(arguments[0]) == "ssh" ? 1 : 0
        var directTTY: Bool?
        var requestTTYSeen = false
        var requestTTYForced = false
        var requestTTYDisabled = false

        func processSSHOption(_ rawOption: String) -> Bool {
            if let option = Self.parsedSSHOption(rawOption), option.key == "requesttty" {
                // OpenSSH takes the first RequestTTY value from the command
                // line. Direct -t/-T flags are resolved separately below and
                // override this setting regardless of their argv position.
                guard !requestTTYSeen else { return true }
                requestTTYSeen = true
                requestTTYForced = option.value == "yes" || option.value == "force"
                requestTTYDisabled = option.value == "no" || option.value == "false"
                return true
            }
            return !Self.isNonInteractiveSSHOption(rawOption)
        }

        func allowsSession(destinationIndex: Int) -> Bool {
            if directTTY == false || (directTTY == nil && requestTTYDisabled) {
                return false
            }
            let forcedTTY = directTTY == true || (directTTY == nil && requestTTYForced)
            return (allowsForcedTTYRemoteCommand && forcedTTY) ||
                destinationIndex == arguments.count - 1
        }

        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--" {
                guard index + 1 < arguments.count else { return false }
                return allowsSession(destinationIndex: index + 1)
            }
            if !argument.hasPrefix("-") || argument == "-" {
                // OpenSSH normally runs a remote command without a terminal,
                // but `ssh -tt host command` is still an interactive PTY
                // session. This is how local panes commonly enter tmux over
                // SSH, so keep the forced-PTY lane eligible for paste upload.
                return allowsSession(destinationIndex: index)
            }

            if argument.count > 2,
               let option = argument.dropFirst().first,
               valueArgumentFlags.contains(option) {
                // -W host:port is a stream forward, not an interactive shell.
                if option == "W" { return false }
                if option == "o",
                   !processSSHOption(String(argument.dropFirst(2))) {
                    return false
                }
                index += 1
                continue
            }
            if argument.count == 2,
               let option = argument.dropFirst().first,
               valueArgumentFlags.contains(option) {
                if option == "W" { return false }
                if option == "o",
                   index + 1 < arguments.count,
                   !processSSHOption(arguments[index + 1]) {
                    return false
                }
                index += 2
                continue
            }

            let flags = Array(argument.dropFirst())
            guard !flags.isEmpty, flags.allSatisfy({ noArgumentFlags.contains($0) }) else {
                return false
            }
            if flags.contains(where: { nonInteractiveFlags.contains($0) }) {
                return false
            }
            for flag in flags {
                switch flag {
                case "t":
                    directTTY = true
                case "T":
                    directTTY = false
                default:
                    break
                }
            }
            index += 1
        }
        return false
    }

    private static func parsedSSHOption(_ rawOption: String) -> (key: String, value: String?)? {
        let trimmedOption = rawOption.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedOption.isEmpty else { return nil }
        let parts: [Substring]
        if trimmedOption.contains("=") {
            parts = trimmedOption.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        } else {
            parts = trimmedOption.split(
                maxSplits: 1,
                omittingEmptySubsequences: true,
                whereSeparator: { $0.isWhitespace }
            )
        }
        guard let keyPart = parts.first else { return nil }
        let key = keyPart.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty else { return nil }
        let value = parts.count == 2
            ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            : nil
        return (key: key, value: value)
    }

    private static func isNonInteractiveSSHOption(_ rawOption: String) -> Bool {
        guard let option = parsedSSHOption(rawOption) else { return false }
        if option.key == "remotecommand" {
            // `RemoteCommand=none` is OpenSSH's explicit request for the
            // normal interactive shell and is safe to resume.
            return option.value != "none"
        }
        if option.key == "requesttty" {
            return option.value == "no" || option.value == "false"
        }
        if option.key == "stdinnull" {
            return option.value == "yes" || option.value == "true"
        }
        return option.key == "sessiontype" && option.value == "none"
    }

    static func commandLineArguments(forPID pid: Int32) -> [String]? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size: size_t = 0
        guard sysctl(&mib, u_int(mib.count), nil, &size, nil, 0) == 0, size > 4 else {
            return nil
        }

        var buffer = [UInt8](repeating: 0, count: size)
        let success = buffer.withUnsafeMutableBytes { rawBuffer in
            sysctl(&mib, u_int(mib.count), rawBuffer.baseAddress, &size, nil, 0) == 0
        }
        guard success else { return nil }

        return parseKernProcArgs(Array(buffer.prefix(Int(size))))
    }

    private static func parseKernProcArgs(_ bytes: [UInt8]) -> [String]? {
        guard bytes.count > 4 else { return nil }

        var argcRaw: Int32 = 0
        withUnsafeMutableBytes(of: &argcRaw) { rawBuffer in
            rawBuffer.copyBytes(from: bytes.prefix(4))
        }
        let argc = Int(Int32(littleEndian: argcRaw))
        guard argc > 0 else { return nil }

        var index = 4
        while index < bytes.count, bytes[index] != 0 {
            index += 1
        }
        while index < bytes.count, bytes[index] == 0 {
            index += 1
        }

        var arguments: [String] = []
        while index < bytes.count, arguments.count < argc {
            let start = index
            while index < bytes.count, bytes[index] != 0 {
                index += 1
            }
            guard let argument = String(bytes: bytes[start..<index], encoding: .utf8) else {
                return nil
            }
            arguments.append(argument)
            while index < bytes.count, bytes[index] == 0 {
                index += 1
            }
        }

        return arguments.count == argc ? arguments : nil
    }

    private static func parseCommandLine(
        _ arguments: [String],
        for transport: RemoteShellTransport
    ) -> DetectedSSHSession? {
        switch transport {
        case .ssh:
            return parseSSHCommandLine(arguments)
        case .eternalTerminal:
            return RemoteShellSessionParsing.parseEternalTerminalCommandLine(arguments)
        }
    }

    private static func parseSSHCommandLine(_ arguments: [String]) -> DetectedSSHSession? {
        guard !arguments.isEmpty else { return nil }

        var index = 0
        if RemoteShellSessionParsing.normalizedExecutableName(arguments[0]) == RemoteShellTransport.ssh.executableName {
            index = 1
        }

        var destination: String?
        var port: Int?
        var identityFile: String?
        var configFile: String?
        var jumpHost: String?
        var controlPath: String?
        var loginName: String?
        var useIPv4 = false
        var useIPv6 = false
        var forwardAgent = false
        var compressionEnabled = false
        var sshOptions: [String] = []

        func consumeValue(_ value: String, for option: Character) -> Bool {
            let trimmedValue = value.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedValue.isEmpty else { return false }

            switch option {
            case "p":
                guard let parsedPort = Int(trimmedValue) else { return false }
                port = parsedPort
                return true
            case "i":
                identityFile = trimmedValue
                return true
            case "F":
                configFile = trimmedValue
                return true
            case "J":
                jumpHost = trimmedValue
                return true
            case "S":
                controlPath = trimmedValue
                return true
            case "l":
                loginName = trimmedValue
                return true
            case "o":
                return RemoteShellSessionParsing.consumeSSHOption(
                    trimmedValue,
                    port: &port,
                    identityFile: &identityFile,
                    controlPath: &controlPath,
                    jumpHost: &jumpHost,
                    loginName: &loginName,
                    sshOptions: &sshOptions
                )
            default:
                return valueArgumentFlags.contains(option)
            }
        }

        while index < arguments.count {
            let argument = arguments[index]
            if argument == "--" {
                index += 1
                if index < arguments.count {
                    destination = arguments[index]
                }
                break
            }
            if !argument.hasPrefix("-") || argument == "-" {
                destination = argument
                break
            }

            if argument.count > 2,
               let option = argument.dropFirst().first,
               valueArgumentFlags.contains(option) {
                guard consumeValue(String(argument.dropFirst(2)), for: option) else { return nil }
                index += 1
                continue
            }

            if argument.count == 2,
               let optionCharacter = argument.dropFirst().first,
               valueArgumentFlags.contains(optionCharacter) {
                let nextIndex = index + 1
                guard nextIndex < arguments.count,
                      consumeValue(arguments[nextIndex], for: optionCharacter) else {
                    return nil
                }
                index += 2
                continue
            }

            let flags = Array(argument.dropFirst())
            guard !flags.isEmpty, flags.allSatisfy({ noArgumentFlags.contains($0) }) else {
                return nil
            }
            for flag in flags {
                switch flag {
                case "4":
                    useIPv4 = true
                    useIPv6 = false
                case "6":
                    useIPv6 = true
                    useIPv4 = false
                case "A":
                    forwardAgent = true
                case "C":
                    compressionEnabled = true
                default:
                    break
                }
            }
            index += 1
        }

        guard let destination else { return nil }
        let finalDestination = RemoteShellSessionParsing.resolveDestination(destination, loginName: loginName)
        guard !finalDestination.isEmpty else { return nil }

        return DetectedSSHSession(
            destination: finalDestination,
            port: port,
            identityFile: identityFile,
            configFile: configFile,
            jumpHost: jumpHost,
            controlPath: controlPath,
            useIPv4: useIPv4,
            useIPv6: useIPv6,
            forwardAgent: forwardAgent,
            compressionEnabled: compressionEnabled,
            sshOptions: sshOptions
        )
    }
}
