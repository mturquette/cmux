import Darwin
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// The remote mirror fetch against a real sshd: the test VM's loopback sshd, reached
/// through a shared ssh connection (a ControlMaster) as a tmux mirror keeps one
/// (T1, T5; adversarial A9). Skipped where `ssh localhost` cannot log in with a key.
@Suite(.serialized) struct RemoteMirrorFileFetchLiveTests {
    private static let loopbackAvailable: Bool = {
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

    /// A shared ssh connection to localhost in a private folder, optionally through
    /// a relay that sends at most `downloadBytesPerTenthSecond` toward this Mac.
    private final class Master {
        let folder: URL
        let socketPath: String
        let process = Process()
        private var relayed = false

        init(downloadBytesPerTenthSecond: Int? = nil) throws {
            folder = URL(fileURLWithPath: "/tmp", isDirectory: true)
                .appendingPathComponent("cmux-link-live-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            socketPath = folder.appendingPathComponent("master").path
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
            var arguments = [
                "-M", "-S", socketPath, "-N",
                "-o", "BatchMode=yes", "-o", "ControlPersist=no", "-o", "ConnectTimeout=5",
            ]
            if let rate = downloadBytesPerTenthSecond {
                // Slows what sshd sends back, which is the direction a fetch uses.
                let relay = "/usr/bin/nc 127.0.0.1 22 | /usr/bin/perl -e '$|=1; my $b; "
                    + "while (sysread(STDIN, $b, \(rate)) > 0) { syswrite(STDOUT, $b); select(undef, undef, undef, 0.1) }' "
                    + folder.path
                relayed = true
                arguments += ["-o", "ProxyCommand=" + relay]
            }
            process.arguments = arguments + ["localhost"]
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            try process.run()
        }

        func waitUntilReady() async throws {
            let deadline = Date().addingTimeInterval(20)
            while Date() < deadline {
                if FileManager.default.fileExists(atPath: socketPath), answers() { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            Issue.record("the ssh master did not answer")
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

        var source: RemoteTmuxMirrorFileSource {
            RemoteTmuxMirrorFileSource(
                hostName: "localhost",
                destination: "localhost",
                port: nil,
                identityFile: nil,
                controlPath: socketPath,
                connectionHash: "live",
                connectionState: .connected
            )
        }

        func stop() {
            if process.isRunning {
                process.terminate()
                process.waitUntilExit()
            }
            let pkill = Process()
            pkill.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
            pkill.arguments = ["-f", folder.path]
            try? pkill.run()
            pkill.waitUntilExit()
            if relayed {
                let nc = Process()
                nc.executableURL = URL(fileURLWithPath: "/usr/bin/pkill")
                nc.arguments = ["-f", "/usr/bin/nc 127.0.0.1 22"]
                try? nc.run()
                nc.waitUntilExit()
            }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    @Test(.enabled(if: loopbackAvailable))
    func aFileArrivesOverTheSharedConnection() async throws {
        let master = try Master()
        defer { master.stop() }
        try await master.waitUntilReady()
        let remote = master.folder.appendingPathComponent("notes with space.md")
        let body = Data("# From the remote\n".utf8)
        try body.write(to: remote)
        let destination = master.folder.appendingPathComponent("staging")

        let fetched = try await RemoteTmuxMirrorSSHFileFetcher().fetch(RemoteTmuxMirrorFileFetchRequest(
            source: master.source, candidates: [remote.path], byteLimit: 5 * 1024 * 1024, destination: destination
        ))

        #expect(fetched.remotePath == remote.path)
        #expect(try Data(contentsOf: destination) == body)
    }

    @Test(.enabled(if: loopbackAvailable))
    func aMissingFileIsNotFoundOverTheSharedConnection() async throws {
        let master = try Master()
        defer { master.stop() }
        try await master.waitUntilReady()
        let missing = master.folder.appendingPathComponent("gone.md").path

        await #expect(throws: RemoteTmuxMirrorFileOpenRefusal.notFound(host: "localhost", path: missing)) {
            _ = try await RemoteTmuxMirrorSSHFileFetcher().fetch(RemoteTmuxMirrorFileFetchRequest(
                source: master.source, candidates: [missing], byteLimit: 1024,
                destination: master.folder.appendingPathComponent("staging")
            ))
        }
    }

    // A9: a slow link that keeps moving is never mistaken for a stalled one.
    @Test(.enabled(if: loopbackAvailable))
    func aSlowButMovingFetchFinishes() async throws {
        let master = try Master(downloadBytesPerTenthSecond: 4096)
        defer { master.stop() }
        try await master.waitUntilReady()
        let remote = master.folder.appendingPathComponent("slow.md")
        let body = Data(repeating: 0x61, count: 200 * 1024)
        try body.write(to: remote)
        let destination = master.folder.appendingPathComponent("staging")

        let fetched = try await RemoteTmuxMirrorSSHFileFetcher(stallLimit: 3).fetch(RemoteTmuxMirrorFileFetchRequest(
            source: master.source, candidates: [remote.path], byteLimit: 5 * 1024 * 1024, destination: destination
        ))

        #expect(fetched.byteCount == Int64(body.count))
        #expect(try Data(contentsOf: destination) == body)
    }
}
