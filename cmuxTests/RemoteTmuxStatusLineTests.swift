import AppKit
import CmuxRemoteSession
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// tmux status line on the session row (BACKLOG 3 and 10, STATUS-PLAN.md T1, T4, T5).
@MainActor
@Suite struct RemoteTmuxStatusLineTests {
    private func connection() -> RemoteTmuxControlConnection {
        RemoteTmuxControlConnection(host: RemoteTmuxHost(destination: "user@host"), sessionName: "work")
    }

    @Test func subscribesBothSidesOfOneWindowInOneCommand() {
        #expect(RemoteTmuxControlConnection.windowStatusLineSubscriptionCommand(windowId: 3)
            == "refresh-client -B \"cmux_stl_3:@3:#{T:status-left}\" -B \"cmux_str_3:@3:#{T:status-right}\"")
    }

    @Test func reportsBecomeTheWindowsStatusLineAndNotifyOnlyOnChange() {
        let connection = connection()
        var changed: [Int] = []
        let token = connection.addObserver(onStatusLineChanged: { changed.append($0) })
        defer { connection.removeObserver(token) }

        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_stl_4", value: "#[fg=red]L-work"))
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_str_4", value: "R"))
        #expect(connection.statusLine(forWindow: 4)?.left.plainText == "L-work")
        #expect(connection.statusLine(forWindow: 4)?.left.runs.first?.foreground == .palette(1))
        #expect(connection.statusLine(forWindow: 4)?.right.plainText == "R")
        #expect(changed == [4, 4])

        // The same value again: no notification.
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_str_4", value: "R"))
        #expect(changed == [4, 4])

        // Another window's report stays on that window.
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_str_5", value: "other"))
        #expect(connection.statusLine(forWindow: 4)?.right.plainText == "R")
        #expect(connection.statusLine(forWindow: 5)?.right.plainText == "other")
    }

    @Test func emptyReportsLeaveAnEmptyLine() {
        let connection = connection()
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_stl_1", value: ""))
        #expect(connection.statusLine(forWindow: 1)?.isEmpty ?? true)
    }

    @Test func rowTextIsOneLineCutInTheMiddleWithTmuxColours() throws {
        let line = RemoteTmuxStatusLine(
            left: TmuxStyledText(parsing: "#[fg=#268bd2,bg=#002b36]petit"),
            right: TmuxStyledText(parsing: "12:04")
        )
        let text = try #require(SidebarTmuxStatusLineRenderer.attributedString(
            for: line, fontSize: 10, defaultColor: .gray
        ))
        #expect(text.string == "petit  12:04")
        let foreground = try #require(text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
        #expect(abs(foreground.redComponent - 0x26 / 255.0) < 0.01)
        #expect(text.attribute(.backgroundColor, at: 0, effectiveRange: nil) != nil)
        let paragraph = try #require(text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(paragraph.lineBreakMode == .byTruncatingMiddle)
        #expect(SidebarTmuxStatusLineRenderer.attributedString(for: RemoteTmuxStatusLine(), fontSize: 10, defaultColor: .gray) == nil)
    }

    @Test func paletteColoursFollowTmux() {
        let red = SidebarTmuxStatusLineRenderer.paletteRGB(1)
        #expect(red.0 == 205 && red.1 == 0 && red.2 == 0)
        let cube = SidebarTmuxStatusLineRenderer.paletteRGB(33)
        #expect(cube.0 == 0 && cube.1 == 135 && cube.2 == 255)
        let grey = SidebarTmuxStatusLineRenderer.paletteRGB(244)
        #expect(grey.0 == 128 && grey.1 == 128 && grey.2 == 128)
    }
}
