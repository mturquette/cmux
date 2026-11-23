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

    /// A10: a hostile remote. When the paste folder, or this session's folder
    /// in it, is a symbolic link, preparing a drop fails and nothing is
    /// written through the link.
    @Test("a drop is refused when the paste folder is a symbolic link", arguments: [false, true])
    func dropRefusesASymlinkedPasteFolder(linkSessionFolder: Bool) throws {
        let policy = RemotePasteFileTransferPolicy()
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux paste link \(UUID().uuidString)", isDirectory: true)
        let elsewhere = home.appendingPathComponent("elsewhere", isDirectory: true)
        let paste = home.appendingPathComponent(".cache/cmux/paste", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        if linkSessionFolder {
            try FileManager.default.createDirectory(at: paste, withIntermediateDirectories: true)
            let session = URL(fileURLWithPath: policy.dropDirectoryPath(dropID: UUID(), homeDirectory: home.path))
                .deletingLastPathComponent()
            try FileManager.default.createSymbolicLink(at: session, withDestinationURL: elsewhere)
        } else {
            try FileManager.default.createDirectory(
                at: paste.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try FileManager.default.createSymbolicLink(at: paste, withDestinationURL: elsewhere)
        }

        let status = try shellStatus(policy.maintenanceScript(creatingDrop: UUID()), home: home)

        #expect(status != 0)
        #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
    }

    /// Drops older than the age limit go when the next drop is prepared, and
    /// a fresh one stays.
    @Test("preparing a drop removes drops older than the age limit")
    func dropMaintenanceRemovesOldDrops() throws {
        let policy = RemotePasteFileTransferPolicy()
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux paste age \(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let old = UUID()
        let fresh = UUID()
        try runShell(policy.maintenanceScript(creatingDrop: old), home: home)
        try runShell(policy.maintenanceScript(creatingDrop: fresh), home: home)
        let oldFolder = policy.dropDirectoryPath(dropID: old, homeDirectory: home.path)
        let freshFolder = policy.dropDirectoryPath(dropID: fresh, homeDirectory: home.path)
        try Data("old".utf8).write(to: URL(fileURLWithPath: oldFolder + "/old.txt"))
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -(policy.maximumAge + 120))],
            ofItemAtPath: oldFolder
        )

        try runShell(policy.maintenanceScript(creatingDrop: UUID()), home: home)

        #expect(!FileManager.default.fileExists(atPath: oldFolder))
        #expect(FileManager.default.fileExists(atPath: freshFolder))
    }

    /// A9: over the size cap, older drops are removed oldest first, and the
    /// drop just finished is never removed, even when it alone is over the
    /// cap. The session folder stays private.
    @Test("the size cap removes the oldest drops and never the one just finished")
    func dropSizeCapKeepsTheCurrentDrop() throws {
        let policy = RemotePasteFileTransferPolicy(maximumByteCount: 250 * 1024)
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux paste cap \(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let drops = [UUID(), UUID(), UUID()]
        for (index, drop) in drops.enumerated() {
            try runShell(policy.maintenanceScript(creatingDrop: drop), home: home)
            let folder = policy.dropDirectoryPath(dropID: drop, homeDirectory: home.path)
            try Data(repeating: 7, count: 100 * 1024).write(to: URL(fileURLWithPath: folder + "/f.bin"))
            try runShell(policy.finalizeScript(forDrop: drop), home: home)
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: TimeInterval(-600 + index * 120))],
                ofItemAtPath: folder
            )
        }

        try runShell(policy.finalizeScript(forDrop: drops[2]), home: home)

        let exists = drops.map {
            FileManager.default.fileExists(atPath: policy.dropDirectoryPath(dropID: $0, homeDirectory: home.path))
        }
        #expect(exists == [false, true, true])

        let small = RemotePasteFileTransferPolicy(
            sessionID: policy.sessionID,
            maximumByteCount: 50 * 1024
        )
        try runShell(small.finalizeScript(forDrop: drops[2]), home: home)
        let current = small.dropDirectoryPath(dropID: drops[2], homeDirectory: home.path)
        #expect(FileManager.default.fileExists(atPath: current + "/f.bin"))
        #expect(!FileManager.default.fileExists(atPath: small.dropDirectoryPath(dropID: drops[1], homeDirectory: home.path)))
        let sessionFolder = (current as NSString).deletingLastPathComponent
        let mode = try FileManager.default.attributesOfItem(atPath: sessionFolder)[.posixPermissions] as? NSNumber
        #expect(mode == 0o700)
    }

    /// F31: a drop still uploading (another pane's, or another Mac's) is never
    /// removed by the size cap when a different drop finishes.
    @Test("the size cap never removes a drop that is still uploading")
    func dropSizeCapKeepsDropsStillUploading() throws {
        let policy = RemotePasteFileTransferPolicy(maximumByteCount: 50 * 1024)
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux paste busy \(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let uploading = UUID()
        let finished = UUID()
        for drop in [uploading, finished] {
            try runShell(policy.maintenanceScript(creatingDrop: drop), home: home)
            let folder = policy.dropDirectoryPath(dropID: drop, homeDirectory: home.path)
            try Data(repeating: 1, count: 100 * 1024).write(to: URL(fileURLWithPath: folder + "/f.bin"))
            try FileManager.default.setAttributes(
                [.modificationDate: Date(timeIntervalSinceNow: -3600)],
                ofItemAtPath: folder
            )
        }

        try runShell(policy.finalizeScript(forDrop: finished), home: home)

        let busy = policy.dropDirectoryPath(dropID: uploading, homeDirectory: home.path)
        #expect(FileManager.default.fileExists(atPath: busy + "/f.bin"))
    }

    /// F31: a drop finished a moment ago, whose path may just have been typed,
    /// is kept even when the next drop puts the folder over the cap.
    @Test("the size cap keeps drops finished in the last few minutes")
    func dropSizeCapKeepsRecentDrops() throws {
        let policy = RemotePasteFileTransferPolicy(maximumByteCount: 50 * 1024)
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux paste recent \(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let recent = UUID()
        let old = UUID()
        let next = UUID()
        for drop in [old, recent, next] {
            try runShell(policy.maintenanceScript(creatingDrop: drop), home: home)
            let folder = policy.dropDirectoryPath(dropID: drop, homeDirectory: home.path)
            try Data(repeating: 2, count: 100 * 1024).write(to: URL(fileURLWithPath: folder + "/f.bin"))
            if drop != next {
                try runShell(RemotePasteFileTransferPolicy(sessionID: policy.sessionID).finalizeScript(forDrop: drop), home: home)
            }
        }
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -3600)],
            ofItemAtPath: policy.dropDirectoryPath(dropID: old, homeDirectory: home.path)
        )

        try runShell(policy.finalizeScript(forDrop: next), home: home)

        #expect(!FileManager.default.fileExists(atPath: policy.dropDirectoryPath(dropID: old, homeDirectory: home.path)))
        #expect(FileManager.default.fileExists(atPath: policy.dropDirectoryPath(dropID: recent, homeDirectory: home.path) + "/f.bin"))
    }

    /// F37: a drop left marked as uploading by a copy that failed, whose own
    /// cleanup never reached the host, is removed when the next drop is
    /// prepared, once neither its marker nor anything in it has changed for
    /// an hour. A marked drop whose contents are still being written is kept,
    /// however old its marker, and so is a finished drop.
    @Test("preparing a drop removes a drop abandoned while uploading, and keeps one still being written")
    func dropMaintenanceRemovesAbandonedDrops() throws {
        let policy = RemotePasteFileTransferPolicy()
        let home = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux paste abandoned \(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: home) }
        let abandoned = UUID()
        let writing = UUID()
        let finished = UUID()
        for drop in [abandoned, writing, finished] {
            try runShell(policy.maintenanceScript(creatingDrop: drop), home: home)
        }
        try runShell(policy.finalizeScript(forDrop: finished), home: home)
        let twoHoursAgo = Date(timeIntervalSinceNow: -2 * 3600)
        let session = (policy.dropDirectoryPath(dropID: abandoned, homeDirectory: home.path) as NSString)
            .deletingLastPathComponent
        func marker(_ drop: UUID) -> String { session + "/." + drop.uuidString.lowercased() + ".uploading" }
        for drop in [abandoned, writing, finished] {
            let folder = policy.dropDirectoryPath(dropID: drop, homeDirectory: home.path)
            let item = folder + "/part.bin"
            try Data(repeating: 3, count: 1024).write(to: URL(fileURLWithPath: item))
            if drop != writing {
                try FileManager.default.setAttributes([.modificationDate: twoHoursAgo], ofItemAtPath: item)
            }
            try FileManager.default.setAttributes([.modificationDate: twoHoursAgo], ofItemAtPath: folder)
            if FileManager.default.fileExists(atPath: marker(drop)) {
                try FileManager.default.setAttributes([.modificationDate: twoHoursAgo], ofItemAtPath: marker(drop))
            }
        }

        try runShell(policy.maintenanceScript(creatingDrop: UUID()), home: home)

        func exists(_ drop: UUID) -> Bool {
            FileManager.default.fileExists(atPath: policy.dropDirectoryPath(dropID: drop, homeDirectory: home.path))
        }
        #expect(!exists(abandoned))
        #expect(!FileManager.default.fileExists(atPath: marker(abandoned)))
        #expect(exists(writing))
        #expect(FileManager.default.fileExists(atPath: marker(writing)))
        #expect(exists(finished))
    }

    /// Runs a generated remote script in an isolated home and returns its exit status.
    private func shellStatus(_ script: String, home: URL) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        process.environment = ["HOME": home.path, "PATH": "/bin:/usr/bin"]
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        return process.terminationStatus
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
