import Foundation
import Testing
@testable import CmuxRemoteSession

@Suite("Remote paste file transfer policy")
struct RemotePasteFileTransferPolicyTests {
    @Test("maintenance reports the remote home used for absolute paste paths")
    func maintenanceReportsRemoteHome() {
        let policy = RemotePasteFileTransferPolicy(
            sessionID: UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!
        )

        #expect(
            policy.maintenanceScript().contains(
                "printf '__CMUX_REMOTE_PASTE_HOME__%s\\n' \"$HOME\""
            )
        )
    }

    @Test("remote paths use a private random directory and sanitized extension")
    func remotePathUsesPrivateRandomName() {
        let policy = RemotePasteFileTransferPolicy(
            sessionID: UUID(uuidString: "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee")!
        )
        let path = policy.remotePath(
            for: URL(fileURLWithPath: "/tmp/clipboard image.PnG;touch") ,
            homeDirectory: "/home/test user/",
            uuid: UUID(uuidString: "01234567-89AB-CDEF-0123-456789ABCDEF")!
        )

        #expect(path == "/home/test user/.cache/cmux/paste/aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee/cmux-paste-01234567-89ab-cdef-0123-456789abcdef.pngtouch")
        #expect(!path.contains("/tmp"))
        #expect(!path.contains(";"))
    }

    @Test("maintenance output resolves an absolute home and accepts absolute paths")
    func maintenanceOutputResolvesAbsoluteHome() {
        let policy = RemotePasteFileTransferPolicy(
            sessionID: UUID(uuidString: "bbbbbbbb-cccc-dddd-eeee-ffffffffffff")!
        )
        let output = "login banner\n__CMUX_REMOTE_PASTE_HOME__/home/test user\n"
        #expect(policy.remoteHomeDirectory(fromMaintenanceOutput: output) == "/home/test user")
        #expect(policy.remoteHomeDirectory(fromMaintenanceOutput: "__CMUX_REMOTE_PASTE_HOME__relative") == nil)

        let path = policy.remotePath(
            for: URL(fileURLWithPath: "/tmp/a.png"),
            homeDirectory: "/home/test user",
            uuid: UUID(uuidString: "01234567-89AB-CDEF-0123-456789ABCDEF")!
        )
        #expect(policy.finalizeScript(for: path) != "false")
        #expect(policy.cleanupScript(for: [path]).contains("cmux-paste-01234567-89ab-cdef-0123-456789abcdef.png"))
    }

    @Test("maintenance removes old files and trims oldest files over the cap")
    func maintenanceCleansByAgeAndSize() throws {
        let policy = RemotePasteFileTransferPolicy(
            sessionID: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
            maximumByteCount: 10
        )
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-remote-paste-\(UUID().uuidString)", isDirectory: true)
        let directory = home.appendingPathComponent(
            ".cache/cmux/paste/11111111-2222-3333-4444-555555555555",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let stale = directory.appendingPathComponent("cmux-paste-stale.png")
        let old = directory.appendingPathComponent("cmux-paste-old.png")
        let newest = directory.appendingPathComponent("cmux-paste-new.png")
        try Data(repeating: 0, count: 1).write(to: stale)
        try Data(repeating: 1, count: 8).write(to: old)
        try Data(repeating: 2, count: 8).write(to: newest)
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -(policy.maximumAge + 60))],
            ofItemAtPath: stale.path
        )
        // Shell mtimes have one-second resolution; give the size-capped files
        // distinct ages so "oldest" does not fall back to glob order.
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -120)],
            ofItemAtPath: old.path
        )

        try runShell(policy.maintenanceScript(), home: home)

        #expect(!FileManager.default.fileExists(atPath: stale.path))
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: newest.path))
        #expect(try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber == 0o700)
    }

    @Test("teardown cleanup removes only cmux paste files")
    func teardownCleanupRemovesPasteFiles() throws {
        let policy = RemotePasteFileTransferPolicy(
            sessionID: UUID(uuidString: "66666666-7777-8888-9999-aaaaaaaaaaaa")!
        )
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-remote-paste-teardown-\(UUID().uuidString)", isDirectory: true)
        let directory = home.appendingPathComponent(
            ".cache/cmux/paste/66666666-7777-8888-9999-aaaaaaaaaaaa",
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: home) }

        let pasteFile = directory.appendingPathComponent("cmux-paste-one.png")
        let otherFile = directory.appendingPathComponent("keep.txt")
        try Data("paste".utf8).write(to: pasteFile)
        try Data("keep".utf8).write(to: otherFile)

        try runShell(policy.teardownCleanupScript(), home: home)

        #expect(!FileManager.default.fileExists(atPath: pasteFile.path))
        #expect(FileManager.default.fileExists(atPath: otherFile.path))
    }

    /// Executes finalization with system utilities and verifies the uploaded bytes and private mode.
    @Test("finalization succeeds with system chmod and makes uploaded files private", arguments: ["png", "txt"])
    func finalizeUploadedFileWithSystemShell(fileExtension: String) throws {
        let policy = RemotePasteFileTransferPolicy()
        // Exercise shell quoting as well as BSD/GNU chmod argument parsing.
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux paste home '\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try runShell(policy.maintenanceScript(), home: home)

        let remotePath = policy.remotePath(for: URL(fileURLWithPath: "/tmp/upload.\(fileExtension)"))
        let file = home.appendingPathComponent(String(remotePath.dropFirst(2)))
        let contents = Data("uploaded contents".utf8)
        try contents.write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)

        try runShell(policy.finalizeScript(for: remotePath), home: home)

        #expect(try Data(contentsOf: file) == contents)
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber == 0o600)
    }

    /// A dropped folder arrives as a folder (Q-I1). Finalizing makes it and
    /// everything in it private, and cleanup after a failed drop removes it.
    @Test("finalization makes an uploaded folder private, and cleanup removes it")
    func finalizeAndCleanUpUploadedFolder() throws {
        let policy = RemotePasteFileTransferPolicy()
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux paste folder '\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try runShell(policy.maintenanceScript(), home: home)

        let remotePath = policy.remotePath(for: URL(fileURLWithPath: "/tmp/logs", isDirectory: true))
        let folder = home.appendingPathComponent(String(remotePath.dropFirst(2)), isDirectory: true)
        let nested = folder.appendingPathComponent("deeper", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        let file = nested.appendingPathComponent("a.log")
        try Data("log".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: nested.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)

        try runShell(policy.finalizeScript(for: remotePath), home: home)

        for path in [folder.path, nested.path, file.path] {
            let mode = try #require(
                FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? NSNumber
            )
            #expect(mode.intValue & 0o077 == 0, "\(path) keeps group or other access")
        }
        #expect(try Data(contentsOf: file) == Data("log".utf8))

        try runShell(policy.cleanupScript(for: [remotePath]), home: home)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
    }

    /// Each drop gets its own private folder, and every item keeps its own
    /// name (Q-I3). A control character becomes `_`, so the typed path stays
    /// one line, and a repeated name in one drop gets a number.
    @Test("drop items keep their names, with control characters replaced and repeats numbered")
    func dropItemNames() {
        let policy = RemotePasteFileTransferPolicy()
        let names = policy.remoteItemNames(for: [
            URL(fileURLWithPath: "/a/report.pdf"),
            URL(fileURLWithPath: "/b/report.pdf"),
            URL(fileURLWithPath: "/c/two\nlines\t.txt"),
            URL(fileURLWithPath: "/d/caf\u{65}\u{301} 🎉 $x 'q'.png"),
            URL(fileURLWithPath: "/e/logs", isDirectory: true),
            URL(fileURLWithPath: "/f/logs", isDirectory: true),
        ])
        #expect(names == [
            "report.pdf", "report 2.pdf", "two_lines_.txt",
            "caf\u{65}\u{301} 🎉 $x 'q'.png", "logs", "logs 2",
        ])
        #expect(Array(names[3].unicodeScalars).count == Array("caf\u{65}\u{301} 🎉 $x 'q'.png".unicodeScalars).count)
    }

    @Test("a drop folder is created private, finalized, and removed on its own")
    func dropFolderLifecycle() throws {
        let policy = RemotePasteFileTransferPolicy()
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux paste drop '\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let keep = UUID()
        let drop = UUID()
        try runShell(policy.maintenanceScript(creatingDrop: keep), home: home)
        try runShell(policy.maintenanceScript(creatingDrop: drop), home: home)

        let folder = URL(fileURLWithPath: policy.dropDirectoryPath(dropID: drop, homeDirectory: home.path))
        let kept = URL(fileURLWithPath: policy.dropDirectoryPath(dropID: keep, homeDirectory: home.path))
        let mode = try #require(
            FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? NSNumber
        )
        #expect(mode == 0o700)
        let file = folder.appendingPathComponent("say \"hi\" $HOME.txt")
        try Data("x".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)

        try runShell(policy.finalizeScript(forDrop: drop), home: home)
        let fileMode = try #require(
            FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
        )
        #expect(fileMode.intValue & 0o077 == 0)

        try runShell(policy.cleanupScript(forDrops: [drop]), home: home)
        #expect(!FileManager.default.fileExists(atPath: folder.path))
        #expect(FileManager.default.fileExists(atPath: kept.path))
    }

    /// Runs a generated remote script in an isolated home using only system utilities.
    private func runShell(_ script: String, home: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        // Do not let Homebrew coreutils or a user's chmod shim mask BSD behavior.
        process.environment = ["HOME": home.path, "PATH": "/bin:/usr/bin"]
        try process.run()
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }
}
