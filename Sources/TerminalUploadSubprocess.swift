import Darwin
import Foundation

/// One scp or ssh helper of a remote file drop, spawned as the leader of its
/// own process group.
///
/// `Foundation.Process` cannot set `POSIX_SPAWN_SETPGROUP`. Without a group,
/// stopping a copy reached only scp: when scp had to be killed, the ssh child
/// it started lived on, holding scp's pipes and a channel on the shared
/// connection. Here a stop signals the whole group, and the group is killed
/// once more just before the leader is reaped, so nothing a helper started
/// outlives it. Every helper runs with `ControlMaster=no`, so none of them is
/// ever the master of a shared connection, and killing a group never drops a
/// session that shares one (compare `CloudLinkProcess`, which must spare an
/// SSH master's ProxyCommand child).
///
/// The spawning thread waits on a kqueue for the leader's exit
/// (`EVFILT_PROC`) and for output (`EVFILT_READ`), so both pipes drain while
/// the helper runs and a helper that writes more than a pipe holds never
/// blocks. The leader is reaped only in ``finish()``, after the last group
/// signal: until then its PID cannot be handed out again, so a group signal
/// never reaches an unrelated process.
///
/// Unchecked Sendable: ``signalGroup(_:)`` is the only member called from
/// another thread (a transfer's cancellation handler, which can run after the
/// handler was cleared). It and the reap in ``finish()`` both hold `lock`, so
/// no signal is sent once the leader has been reaped. Everything else is used
/// only by the thread that spawned the helper.
final class TerminalUploadSubprocess: @unchecked Sendable {
    struct Result: Sendable {
        /// The exit code, or the terminating signal number, as
        /// `Process.terminationStatus` reports it; -1 when it could not be read.
        let status: Int32
        let standardOutput: Data
        let standardError: Data
    }

    let processIdentifier: pid_t

    /// Output kept per stream; the rest is read and dropped. scp and ssh write
    /// a few lines at most.
    private static let outputLimit = 4 << 20

    private let lock = NSLock()
    private var reapedStatus: Int32?
    private var queue: Int32 = -1
    private var outputDescriptors: [Int32]
    private var output: [Data] = [Data(), Data()]
    private var leaderExited = false

    private init(processIdentifier: pid_t, standardOutput: Int32, standardError: Int32) {
        self.processIdentifier = processIdentifier
        outputDescriptors = [standardOutput, standardError]
    }

    deinit {
        if reapedStatus == nil {
            _ = finish()
        }
    }

    /// Spawns `executable` with `standardInput` (or `/dev/null`) as its input,
    /// `standardOutput` (or a fresh pipe) as its output, a fresh pipe for its
    /// errors, default signal dispositions, an empty signal mask, and no other
    /// inherited descriptors.
    ///
    /// A `standardOutput` descriptor is a file the helper writes into directly,
    /// as a remote file fetch does; its output is then not captured.
    static func spawn(
        executable: String,
        arguments: [String],
        environment: [String: String],
        standardInput: Int32? = nil,
        standardOutput: Int32? = nil
    ) throws -> TerminalUploadSubprocess {
        var closeAfterSpawn: [Int32] = []
        var closeOnFailure: [Int32] = []
        var spawned = false
        defer {
            closeAfterSpawn.forEach { _ = Darwin.close($0) }
            if !spawned { closeOnFailure.forEach { _ = Darwin.close($0) } }
        }
        // The read end the output is captured from, or -1 when the helper writes
        // into the caller's file.
        var outputRead: Int32 = -1
        let outputWrite: Int32
        if let standardOutput {
            outputWrite = fcntl(standardOutput, F_DUPFD_CLOEXEC, 3)
            guard outputWrite >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EBADF) }
            closeAfterSpawn.append(outputWrite)
        } else {
            let outputPipe = try makePipe()
            outputRead = outputPipe.read
            outputWrite = outputPipe.write
            closeOnFailure.append(outputPipe.read)
            closeAfterSpawn.append(outputPipe.write)
        }
        let errorPipe = try makePipe()
        closeOnFailure.append(errorPipe.read)
        closeAfterSpawn.append(errorPipe.write)
        var input: Int32 = -1
        if let standardInput {
            // Above 2, so a dup2 into 0 never overwrites another source.
            input = fcntl(standardInput, F_DUPFD_CLOEXEC, 3)
            guard input >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EBADF) }
            closeAfterSpawn.append(input)
        }

        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { throw POSIXError(.ENOMEM) }
        defer { posix_spawn_file_actions_destroy(&actions) }
        // POSIX_SPAWN_CLOEXEC_DEFAULT closes every descriptor not named here,
        // including the read ends and this app's own descriptors.
        let inputAction = input >= 0
            ? posix_spawn_file_actions_adddup2(&actions, input, STDIN_FILENO)
            : posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        guard inputAction == 0,
              posix_spawn_file_actions_adddup2(&actions, outputWrite, STDOUT_FILENO) == 0,
              posix_spawn_file_actions_adddup2(&actions, errorPipe.write, STDERR_FILENO) == 0
        else { throw POSIXError(.ENOMEM) }

        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { throw POSIXError(.ENOMEM) }
        defer { posix_spawnattr_destroy(&attributes) }
        var defaultSignals = sigset_t()
        var signalMask = sigset_t()
        sigfillset(&defaultSignals)
        sigemptyset(&signalMask)
        let flags = POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK
        guard posix_spawnattr_setpgroup(&attributes, 0) == 0,
              posix_spawnattr_setsigdefault(&attributes, &defaultSignals) == 0,
              posix_spawnattr_setsigmask(&attributes, &signalMask) == 0,
              posix_spawnattr_setflags(&attributes, Int16(flags)) == 0
        else { throw POSIXError(.EINVAL) }

        let environmentStrings = environment.map { "\($0.key)=\($0.value)" }
        var processIdentifier: pid_t = 0
        let status = withCStringArray([executable] + arguments) { argv in
            withCStringArray(environmentStrings) { envp in
                posix_spawn(&processIdentifier, executable, &actions, &attributes, argv, envp)
            }
        }
        guard status == 0 else { throw spawnError(status, path: executable) }
        spawned = true

        let process = TerminalUploadSubprocess(
            processIdentifier: processIdentifier,
            standardOutput: outputRead,
            standardError: errorPipe.read
        )
        do {
            try process.startWatching()
        } catch {
            _ = process.finish()
            throw error
        }
        return process
    }

    /// Signals every process still in the helper's group, unless the leader
    /// has been reaped.
    func signalGroup(_ signal: Int32) {
        lock.lock()
        defer { lock.unlock() }
        guard reapedStatus == nil else { return }
        _ = Darwin.kill(-processIdentifier, signal)
    }

    /// Reads output until the leader exits or `timeout` seconds pass. Returns
    /// whether the leader has exited. It is not reaped yet.
    func waitForExit(timeout: TimeInterval) -> Bool {
        let deadline = ProcessInfo.processInfo.systemUptime + timeout
        var events = Array(repeating: kevent(), count: 3)
        while !leaderExited {
            let remaining = deadline - ProcessInfo.processInfo.systemUptime
            guard remaining > 0 else { return false }
            let slice = min(remaining, 3600)
            var wait = timespec(tv_sec: Int(slice), tv_nsec: Int((slice - slice.rounded(.down)) * 1_000_000_000))
            let count = kevent(queue, nil, 0, &events, Int32(events.count), &wait)
            if count < 0 {
                if errno == EINTR { continue }
                // The queue failed; ask the kernel directly.
                leaderExited = leaderHasExited()
                return leaderExited
            }
            for event in events.prefix(Int(count)) {
                if event.filter == Int16(EVFILT_PROC) {
                    leaderExited = true
                } else if event.filter == Int16(EVFILT_READ) {
                    readAvailable(fromDescriptor: Int32(event.ident))
                }
            }
        }
        return true
    }

    /// Stops the helper: SIGTERM to the group, then SIGKILL after a second.
    /// Returns once the leader has exited.
    func stop() {
        signalGroup(SIGTERM)
        if waitForExit(timeout: 1) { return }
        signalGroup(SIGKILL)
        if waitForExit(timeout: 5) { return }
        var info = siginfo_t()
        while waitid(P_PID, id_t(processIdentifier), &info, WEXITED | WNOWAIT) == -1, errno == EINTR {}
        leaderExited = true
    }

    /// Kills whatever is left of the group, reaps the leader, reads what is
    /// left in the pipes without waiting for end of file, and closes every
    /// descriptor. Call it once the leader has exited, or to abandon a helper.
    func finish() -> Result {
        lock.lock()
        if reapedStatus == nil {
            // Whatever the helper started and left running, such as the ssh
            // child of a killed scp. The group ID stays ours until the leader
            // is reaped below.
            _ = Darwin.kill(-processIdentifier, SIGKILL)
            var rawStatus: Int32 = 0
            var result: pid_t
            repeat {
                result = waitpid(processIdentifier, &rawStatus, 0)
            } while result == -1 && errno == EINTR
            reapedStatus = result == processIdentifier ? Self.terminationStatus(rawStatus) : -1
        }
        let status = reapedStatus ?? -1
        lock.unlock()
        leaderExited = true
        for descriptor in outputDescriptors where descriptor >= 0 {
            readAvailable(fromDescriptor: descriptor)
        }
        for index in outputDescriptors.indices where outputDescriptors[index] >= 0 {
            Darwin.close(outputDescriptors[index])
            outputDescriptors[index] = -1
        }
        if queue >= 0 {
            Darwin.close(queue)
            queue = -1
        }
        return Result(status: status, standardOutput: output[0], standardError: output[1])
    }

    private func startWatching() throws {
        for descriptor in outputDescriptors where descriptor >= 0 {
            let flags = fcntl(descriptor, F_GETFL)
            guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
        }
        queue = kqueue()
        guard queue >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EMFILE) }
        var reads = outputDescriptors.filter { $0 >= 0 }.map { descriptor in
            kevent(
                ident: UInt(descriptor), filter: Int16(EVFILT_READ),
                flags: UInt16(EV_ADD), fflags: 0, data: 0, udata: nil
            )
        }
        guard kevent(queue, &reads, Int32(reads.count), nil, 0, nil) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        var exit = kevent(
            ident: UInt(processIdentifier), filter: Int16(EVFILT_PROC),
            flags: UInt16(EV_ADD | EV_ONESHOT), fflags: UInt32(NOTE_EXIT), data: 0, udata: nil
        )
        if kevent(queue, &exit, 1, nil, 0, nil) != 0 {
            // ESRCH: the leader exited before the watch was registered.
            guard errno == ESRCH else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            leaderExited = true
        }
    }

    /// Reads what `descriptor` holds now, and closes it at end of file, which
    /// also removes its kqueue registration.
    private func readAvailable(fromDescriptor descriptor: Int32) {
        guard let index = outputDescriptors.firstIndex(of: descriptor), descriptor >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 16 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if count > 0 {
                let room = Self.outputLimit - output[index].count
                if room > 0 {
                    output[index].append(contentsOf: buffer[0..<min(count, room)])
                }
            } else if count < 0, errno == EINTR {
                continue
            } else if count < 0, errno == EAGAIN {
                return
            } else {
                Darwin.close(descriptor)
                outputDescriptors[index] = -1
                return
            }
        }
    }

    /// Whether the leader has exited, without reaping it.
    private func leaderHasExited() -> Bool {
        var info = siginfo_t()
        while true {
            let result = waitid(P_PID, id_t(processIdentifier), &info, WEXITED | WNOHANG | WNOWAIT)
            if result == -1, errno == EINTR { continue }
            // With WNOHANG, si_pid stays 0 while the process runs.
            return result == -1 || info.si_pid == processIdentifier
        }
    }

    private static func makePipe() throws -> (read: Int32, write: Int32) {
        var descriptors: [Int32] = [-1, -1]
        guard Darwin.pipe(&descriptors) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EMFILE)
        }
        // Above the standard descriptors, and closed on exec in any other
        // child this app starts while the helper runs.
        let read = fcntl(descriptors[0], F_DUPFD_CLOEXEC, 3)
        let write = fcntl(descriptors[1], F_DUPFD_CLOEXEC, 3)
        Darwin.close(descriptors[0])
        Darwin.close(descriptors[1])
        guard read >= 0, write >= 0 else {
            if read >= 0 { Darwin.close(read) }
            if write >= 0 { Darwin.close(write) }
            throw POSIXError(.EMFILE)
        }
        return (read, write)
    }

    /// Keeps the wording `Process.run()` used for a missing or unusable executable.
    private static func spawnError(_ code: Int32, path: String) -> Error {
        switch code {
        case ENOENT: return CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: path])
        case EACCES, EPERM: return CocoaError(.fileReadNoPermission, userInfo: [NSFilePathErrorKey: path])
        default: return POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
    }

    /// The exit code, or the terminating signal number, as `Process` reports it.
    private static func terminationStatus(_ rawStatus: Int32) -> Int32 {
        let signal = rawStatus & 0x7f
        return signal == 0 ? (rawStatus >> 8) & 0xff : signal
    }

    private static func withCStringArray<T>(
        _ strings: [String],
        _ body: (UnsafeMutablePointer<UnsafeMutablePointer<CChar>?>) -> T
    ) -> T {
        var pointers = strings.map { strdup($0) }
        pointers.append(nil)
        defer { pointers.forEach { free($0) } }
        return pointers.withUnsafeMutableBufferPointer { body($0.baseAddress!) }
    }
}
