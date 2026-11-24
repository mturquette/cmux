import Darwin
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// The fetch half of a remote mirror link: the POSIX script that runs on the
/// remote, and the ssh runner around it (R3, R5, R6, R7; adversarial A1 to A4,
/// A7, A11 in LINK-PLAN.md).
///
/// A stand-in `ssh` drops ssh's own options and runs the remote command on this
/// Mac, the way the remote's login shell would, so the script itself runs for
/// real against files made by each test.
@Suite(.serialized) struct RemoteMirrorFileFetchTests {
    private struct Sandbox {
        let folder: URL
        let ssh: String
        let argumentsLog: URL

        func path(_ name: String) -> String { folder.appendingPathComponent(name).path }

        func remove() {
            _ = chmod(folder.path, 0o700)
            if let walker = FileManager.default.enumerator(atPath: folder.path) {
                for case let item as String in walker {
                    _ = chmod(folder.appendingPathComponent(item).path, 0o700)
                }
            }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// - Parameter remoteBody: replaces running the remote command, for a
    ///   remote that never answers.
    private func sandbox(remoteBody: String? = nil) throws -> Sandbox {
        let folder = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("cmux-link-fetch-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let log = folder.appendingPathComponent("ssh-arguments")
        let run = remoteBody ?? #"exec /bin/sh -c "$1""#
        let script = """
            #!/bin/sh
            for argument in "$@"; do printf '%s\\n' "$argument" >> '\(log.path)'; done
            while [ $# -gt 0 ]; do
              case "$1" in
                --) shift; shift; break ;;
                *) shift ;;
              esac
            done
            \(run)
            """
        let ssh = folder.appendingPathComponent("fake-ssh")
        try script.write(to: ssh, atomically: true, encoding: .utf8)
        _ = chmod(ssh.path, 0o755)
        return Sandbox(folder: folder, ssh: ssh.path, argumentsLog: log)
    }

    private func source() -> RemoteTmuxMirrorFileSource {
        RemoteTmuxMirrorFileSource(
            hostName: "petit",
            destination: "owner@petit",
            port: nil,
            identityFile: nil,
            controlPath: "/tmp/cmux-link-fetch-master",
            connectionHash: "abc",
            connectionState: .connected
        )
    }

    private func fetch(
        _ sandbox: Sandbox,
        _ candidates: [String],
        limit: Int64 = 5 * 1024 * 1024,
        stallLimit: TimeInterval = 30
    ) async throws -> (RemoteTmuxMirrorFetchedFile, Data) {
        let fetcher = RemoteTmuxMirrorSSHFileFetcher(sshExecutable: sandbox.ssh, stallLimit: stallLimit)
        let destination = sandbox.folder.appendingPathComponent("staging-\(UUID().uuidString)")
        let fetched = try await fetcher.fetch(RemoteTmuxMirrorFileFetchRequest(
            source: source(), candidates: candidates, byteLimit: limit, destination: destination
        ))
        return (fetched, try Data(contentsOf: destination))
    }

    private func refusal(
        _ sandbox: Sandbox, _ candidates: [String], limit: Int64 = 5 * 1024 * 1024
    ) async -> RemoteTmuxMirrorFileOpenRefusal? {
        do {
            _ = try await fetch(sandbox, candidates, limit: limit)
            return nil
        } catch {
            return error as? RemoteTmuxMirrorFileOpenRefusal
        }
    }

    // R3: the fetch reuses the mirror's shared connection, never becomes its master,
    // never prompts, and gives the remote login shell nothing but `exec sh -s`.
    @Test func theFetchRidesTheMirrorsConnection() async throws {
        let box = try sandbox()
        defer { box.remove() }
        try Data("hello".utf8).write(to: URL(fileURLWithPath: box.path("a.md")))

        let (fetched, data) = try await fetch(box, [box.path("a.md")])

        #expect(data == Data("hello".utf8))
        #expect(fetched == RemoteTmuxMirrorFetchedFile(remotePath: box.path("a.md"), byteCount: 5))
        let arguments = try String(contentsOf: box.argumentsLog, encoding: .utf8)
            .split(separator: "\n").map(String.init)
        #expect(arguments.contains("ControlPath=/tmp/cmux-link-fetch-master"))
        #expect(arguments.contains("ControlMaster=no"))
        #expect(arguments.contains("BatchMode=yes"))
        #expect(arguments.suffix(3) == ["--", "owner@petit", "exec sh -s"])
    }

    @Test func theFirstCandidateThatExistsWins() async throws {
        let box = try sandbox()
        defer { box.remove() }
        try Data("b".utf8).write(to: URL(fileURLWithPath: box.path("b.md")))

        let (fetched, data) = try await fetch(box, [box.path("missing.md"), box.path("b.md")])

        #expect(fetched.remotePath == box.path("b.md"))
        #expect(data == Data("b".utf8))
    }

    // A4: names the shell would otherwise read as code arrive intact and run nothing.
    @Test(arguments: [
        "with space.md", "quote'.md", "double\".md", "$HOME.md", "back`tick`.md", "back\\slash.md",
        "-leading.md", ";touch SENTINEL;.md", "$(touch SENTINEL).md", "emoji-\u{1F600}.md", "cafe\u{301}.md",
        String(repeating: "n", count: 252) + ".md",
    ])
    func hostileNamesArriveIntactAndRunNothing(name: String) async throws {
        let box = try sandbox()
        defer { box.remove() }
        let path = box.path(name)
        try Data(name.utf8).write(to: URL(fileURLWithPath: path))

        let (fetched, data) = try await fetch(box, [path])

        #expect(fetched.remotePath == path)
        #expect(data == Data(name.utf8))
        #expect(!FileManager.default.fileExists(atPath: box.path("SENTINEL")))
        #expect(!FileManager.default.fileExists(atPath: "SENTINEL"))
    }

    // R5, A3, A7: each failure has its own reason, and special files never hang the fetch.
    @Test func aMissingFileIsNotFound() async throws {
        let box = try sandbox()
        defer { box.remove() }
        #expect(await refusal(box, [box.path("gone.md")]) == .notFound(host: "petit", path: box.path("gone.md")))
    }

    @Test func aFolderIsNotARegularFile() async throws {
        let box = try sandbox()
        defer { box.remove() }
        try FileManager.default.createDirectory(atPath: box.path("dir.md"), withIntermediateDirectories: true)
        #expect(await refusal(box, [box.path("dir.md")]) == .notRegularFile(host: "petit", path: box.path("dir.md")))
    }

    @Test func aPipeAndADeviceAreRefusedWithoutHanging() async throws {
        let box = try sandbox()
        defer { box.remove() }
        #expect(mkfifo(box.path("fifo.md"), 0o600) == 0)
        try FileManager.default.createSymbolicLink(atPath: box.path("zero.md"), withDestinationPath: "/dev/zero")

        #expect(await refusal(box, [box.path("fifo.md")]) == .notRegularFile(host: "petit", path: box.path("fifo.md")))
        #expect(await refusal(box, [box.path("zero.md")]) == .notRegularFile(host: "petit", path: box.path("zero.md")))
    }

    @Test func aLinkToAReadableFileOutsideTheFolderOpens() async throws {
        let box = try sandbox()
        defer { box.remove() }
        try FileManager.default.createSymbolicLink(atPath: box.path("hosts.md"), withDestinationPath: "/etc/hosts")

        let (fetched, data) = try await fetch(box, [box.path("hosts.md")])

        #expect(fetched.remotePath == box.path("hosts.md"))
        #expect(data == (try Data(contentsOf: URL(fileURLWithPath: "/etc/hosts"))))
    }

    @Test func anUnreadableFileIsRefused() async throws {
        guard getuid() != 0 else { return }
        let box = try sandbox()
        defer { box.remove() }
        try Data("secret".utf8).write(to: URL(fileURLWithPath: box.path("locked.md")))
        _ = chmod(box.path("locked.md"), 0)

        #expect(await refusal(box, [box.path("locked.md")]) == .unreadable(host: "petit", path: box.path("locked.md")))
    }

    // R7, A1: a file over the limit is refused with its size, and no more than the
    // limit plus one byte is ever read.
    @Test func aFileOverTheLimitIsRefusedWithItsSize() async throws {
        let box = try sandbox()
        defer { box.remove() }
        try Data(repeating: 0x61, count: 11).write(to: URL(fileURLWithPath: box.path("big.md")))

        #expect(await refusal(box, [box.path("big.md")], limit: 10)
            == .tooLarge(host: "petit", path: box.path("big.md"), byteCount: 11))
    }

    @Test func aFileOfExactlyTheLimitOpens() async throws {
        let box = try sandbox()
        defer { box.remove() }
        try Data(repeating: 0x61, count: 10).write(to: URL(fileURLWithPath: box.path("ten.md")))

        let (fetched, data) = try await fetch(box, [box.path("ten.md")], limit: 10)

        #expect(fetched.byteCount == 10)
        #expect(data.count == 10)
    }

    // R6: a remote that sends nothing is stopped by the stall rule, and its whole
    // process group goes with it.
    @Test func aFetchThatMakesNoProgressStops() async throws {
        let box = try sandbox(remoteBody: "/bin/sleep 60")
        defer { box.remove() }
        let marker = box.folder.lastPathComponent
        let started = Date()

        await #expect(throws: RemoteTmuxMirrorFileOpenRefusal.stalled(host: "petit", path: box.path("a.md"))) {
            _ = try await fetch(box, [box.path("a.md")], stallLimit: 1)
        }

        #expect(Date().timeIntervalSince(started) < 15)
        #expect(!Self.processRuns(matching: marker))
    }

    // R6, A11: cancelling the fetch (a second click) stops the remote command.
    @Test func cancellingTheFetchStopsItsProcessGroup() async throws {
        let box = try sandbox(remoteBody: "/bin/sleep 60")
        defer { box.remove() }
        let marker = box.folder.lastPathComponent
        let task = Task { try await fetch(box, [box.path("a.md")]) }
        try await waitUntil(timeout: 10) { Self.processRuns(matching: marker) }

        task.cancel()
        let outcome = await task.result

        #expect(throws: CancellationError.self) { try outcome.get() }
        try await waitUntil(timeout: 10) { !Self.processRuns(matching: marker) }
    }

    @Test func theRemoteHomeIsAsked() async throws {
        let box = try sandbox(remoteBody: #"HOME=/home/remote-owner exec /bin/sh -c "$1""#)
        defer { box.remove() }
        let fetcher = RemoteTmuxMirrorSSHFileFetcher(sshExecutable: box.ssh)

        #expect(try await fetcher.homeDirectory(of: source()) == "/home/remote-owner")
    }

    private func waitUntil(timeout: TimeInterval, _ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else {
                Issue.record("condition not met in \(timeout) s")
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
    }

    static func processRuns(matching marker: String) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
        process.arguments = ["-f", marker]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return false }
        process.waitUntilExit()
        return process.terminationStatus == 0
    }
}
