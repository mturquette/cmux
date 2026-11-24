import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// A Markdown viewer showing a copy of a remote file is read-only, says where the copy
/// came from, and refreshes from the remote (R10, R11; owner answers Q-L3 and Q-L5).
@MainActor
@Suite(.serialized) struct RemoteFileCopyViewerTests {
    private func copyFile() throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("cmux-remote-copy-\(UUID().uuidString).md")
        try "# Copy\n".write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    private func origin(refreshes: @escaping @MainActor () -> Void = {}) -> RemoteFileCopyOrigin {
        RemoteFileCopyOrigin(
            hostName: "petit",
            remotePath: "/home/owner/notes.md",
            fetchedAt: Date(timeIntervalSince1970: 1_800_000_000),
            refresh: refreshes
        )
    }

    @Test func aRemoteCopyCannotBeEditedAndSaysWhereToEditIt() async throws {
        let url = try copyFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let panel = MarkdownPanel(workspaceId: UUID(), filePath: url.path)
        defer { panel.close() }
        panel.markAsRemoteCopy(origin())

        panel.setDisplayMode(.text)
        #expect(panel.displayMode == .preview)
        #expect(panel.showsRemoteCopyEditNotice)

        panel.updateTextContent("# Changed\n")
        #expect(!panel.isDirty)
        #expect(panel.saveTextContent() == nil)
        #expect(try String(contentsOf: url, encoding: .utf8) == "# Copy\n")
    }

    @Test func theEditNoticeNamesTheHost() {
        let notice = RemoteFileCopyOrigin.editNotice(hostName: "petit")
        #expect(notice.contains("petit"))
        #expect(notice.contains("Edit it there"))
    }

    @Test func theBannerNamesTheHostThePathAndTheTime() {
        let copy = origin()
        let banner = copy.bannerText(timeZone: TimeZone(identifier: "UTC")!, locale: Locale(identifier: "en_US_POSIX"))
        #expect(banner.contains("petit:/home/owner/notes.md"))
        #expect(banner.contains("fetched"))
        #expect(banner.contains("08:00") || banner.contains("8:00"))
    }

    @Test func refreshAsksTheRemoteAgain() throws {
        let url = try copyFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let panel = MarkdownPanel(workspaceId: UUID(), filePath: url.path)
        defer { panel.close() }
        var refreshes = 0
        panel.markAsRemoteCopy(origin { refreshes += 1 })

        panel.remoteCopy?.refresh()

        #expect(refreshes == 1)
    }

    @Test func anOrdinaryFileStaysEditable() throws {
        let url = try copyFile()
        defer { try? FileManager.default.removeItem(at: url) }
        let panel = MarkdownPanel(workspaceId: UUID(), filePath: url.path)
        defer { panel.close() }

        panel.setDisplayMode(.text)

        #expect(panel.displayMode == .text)
        #expect(!panel.showsRemoteCopyEditNotice)
        #expect(panel.remoteCopy == nil)
    }
}
