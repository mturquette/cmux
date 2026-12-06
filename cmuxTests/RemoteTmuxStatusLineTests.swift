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

    /// Both sides and the `status-style` they are drawn on, in one command (review F91).
    @Test func subscribesBothSidesAndTheStatusStyleOfOneWindowInOneCommand() {
        #expect(RemoteTmuxControlConnection.windowStatusLineSubscriptionCommand(windowId: 3)
            == "refresh-client -B \"cmux_stl_3:@3:#{T:status-left}\" -B \"cmux_str_3:@3:#{T:status-right}\""
            + " -B \"cmux_sts_3:@3:#{status-style}\"")
    }

    /// Exactly the status line's three reports may be dropped when over-long (review F97).
    @Test func onlyTheStatusLineReportsMayBeDroppedWhenOverlong() {
        #expect(RemoteTmuxControlConnection.droppableStatusLinePrefixes == [
            "%subscription-changed cmux_stl_", "%subscription-changed cmux_str_", "%subscription-changed cmux_sts_",
        ])
    }

    /// `status-style` becomes the line's base style (review F91).
    @Test func statusStyleReportsBecomeTheBaseStyle() async {
        let connection = connection()
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_str_3", value: "R"))
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_sts_3", value: "bg=#002b36,fg=colour7"))
        await connection.statusLineParsesSettledForTesting()
        let base = connection.statusLine(forWindow: 3)?.baseStyle
        #expect(base?.background == .rgb(red: 0x00, green: 0x2b, blue: 0x36))
        #expect(base?.foreground == .palette(7))
    }

    /// Text with no colour of its own, and text after `#[default]`, is drawn in `status-style`,
    /// as tmux draws it, not in the sidebar's own text colour (review F91).
    @Test func uncolouredTextUsesTheStatusStyle() throws {
        var line = RemoteTmuxStatusLine(right: TmuxStyledText(parsing: "a#[fg=red]b#[default]c"))
        line.baseStyle = TmuxStyledText.Run(text: "", foreground: .rgb(red: 0x10, green: 0x20, blue: 0x30), background: .rgb(red: 0, green: 0x2b, blue: 0x36))
        let text = try #require(SidebarTmuxStatusLineRenderer(fontSize: 10, defaultColor: .gray).attributedString(for: line))
        for index in [0, 2] {
            let colour = try #require(text.attribute(.foregroundColor, at: index, effectiveRange: nil) as? NSColor)
            #expect(abs(colour.redComponent - 0x10 / 255.0) < 0.01, "character \(index)")
            #expect(text.attribute(.backgroundColor, at: index, effectiveRange: nil) != nil, "character \(index)")
        }
    }

    /// Colours 0 to 15 follow the terminal theme, as they do in a terminal (review F91).
    @Test func namedColoursFollowTheTerminalTheme() throws {
        let line = RemoteTmuxStatusLine(left: TmuxStyledText(parsing: "#[fg=red]x"))
        let solarizedRed = NSColor(srgbRed: 0xDC / 255.0, green: 0x32 / 255.0, blue: 0x2F / 255.0, alpha: 1)
        let text = try #require(SidebarTmuxStatusLineRenderer(
            fontSize: 10, defaultColor: .gray, palette: [1: solarizedRed]
        ).attributedString(for: line))
        let colour = try #require(text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
        #expect(abs(colour.redComponent - 0xDC / 255.0) < 0.01)
    }

    /// "Hide all details" and compact status rows keep the row to its usual height (review F92).
    @Test func detailSettingsHideTheStatusLine() {
        #expect(SidebarWorkspaceRowTableCellView.showsTmuxStatusLine(hidesAllDetails: false, compactStatus: false))
        #expect(!SidebarWorkspaceRowTableCellView.showsTmuxStatusLine(hidesAllDetails: true, compactStatus: false))
        #expect(!SidebarWorkspaceRowTableCellView.showsTmuxStatusLine(hidesAllDetails: false, compactStatus: true))
    }

    @Test func reportsBecomeTheWindowsStatusLineAndNotifyOnlyOnChange() async {
        let connection = connection()
        var changed: [Int] = []
        let token = connection.addObserver(onStatusLineChanged: { changed.append($0) })
        defer { connection.removeObserver(token) }

        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_stl_4", value: "#[fg=red]L-work"))
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_str_4", value: "R"))
        await connection.statusLineParsesSettledForTesting()
        #expect(connection.statusLine(forWindow: 4)?.left.plainText == "L-work")
        #expect(connection.statusLine(forWindow: 4)?.left.runs.first?.foreground == .palette(1))
        #expect(connection.statusLine(forWindow: 4)?.right.plainText == "R")
        #expect(changed == [4, 4])

        // The same value again: no notification.
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_str_4", value: "R"))
        await connection.statusLineParsesSettledForTesting()
        #expect(changed == [4, 4])

        // Another window's report stays on that window.
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_str_5", value: "other"))
        await connection.statusLineParsesSettledForTesting()
        #expect(connection.statusLine(forWindow: 4)?.right.plainText == "R")
        #expect(connection.statusLine(forWindow: 5)?.right.plainText == "other")
    }

    @Test func emptyReportsLeaveAnEmptyLine() async {
        let connection = connection()
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_stl_1", value: "x"))
        await connection.statusLineParsesSettledForTesting()
        #expect(connection.statusLine(forWindow: 1)?.left.plainText == "x")
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_stl_1", value: ""))
        await connection.statusLineParsesSettledForTesting()
        let line = connection.statusLine(forWindow: 1)
        #expect(line != nil && line?.isEmpty == true)
    }

    // MARK: - Review F85, F89, F90

    /// Status text is parsed away from the main thread, and a value shared by every window
    /// (the usual case: one `status-left` for the whole session) is parsed once.
    @Test func sharedStatusTextIsParsedOnceAndOffTheMainThread() async {
        let connection = connection()
        let value = "#[fg=red]" + String(repeating: "segment ", count: 50)
        for window in 1...5 {
            connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_stl_\(window)", value: value))
        }
        await connection.statusLineParsesSettledForTesting()
        for window in 1...5 {
            #expect(connection.statusLine(forWindow: window)?.left.runs.first?.foreground == .palette(1))
        }
        #expect(connection.statusLineParseCountForTesting == 1)
        #expect(connection.statusLineParsedOnMainThreadForTesting == false)
    }

    /// A slow parse that finishes after a newer report for the same side never overwrites it.
    @Test func aNewerReportWinsOverAnOlderParse() async {
        let connection = connection()
        connection.handleMessageForTesting(.subscriptionChanged(
            name: "cmux_str_2", value: String(repeating: "#[fg=red]old ", count: 500)
        ))
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_str_2", value: "new"))
        await connection.statusLineParsesSettledForTesting()
        #expect(connection.statusLine(forWindow: 2)?.right.plainText == "new")
    }

    /// A connected stream whose sent commands can be read back.
    private func connectedWire() -> (RemoteTmuxControlConnection, RemoteTmuxControlPipeWriter, Pipe) {
        let connection = connection()
        let pipe = Pipe()
        let writer = RemoteTmuxControlPipeWriter(
            handle: pipe.fileHandleForWriting, label: "status-line-test", maxPendingBytes: 1 << 16, onFailure: {}
        )
        connection.installStdinWriterForTesting(writer)
        connection.handleMessageForTesting(.enter)
        connection.handleMessageForTesting(.commandResult(commandNumber: 0, lines: [], isError: false))
        return (connection, writer, pipe)
    }

    private func sentCommands(_ writer: RemoteTmuxControlPipeWriter, _ pipe: Pipe) throws -> [String] {
        writer.close()
        let data = try pipe.fileHandleForReading.readToEnd() ?? Data()
        try? pipe.fileHandleForReading.close()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init)
    }

    /// Closing a window in tmux drops both subscriptions and the stored line.
    @Test func closingAWindowUnsubscribesAndForgetsItsLine() async throws {
        let (connection, writer, pipe) = connectedWire()
        defer { connection.stop() }
        var changed: [Int] = []
        let token = connection.addObserver(onStatusLineChanged: { changed.append($0) })
        defer { connection.removeObserver(token) }
        // As layout publication does for every window it sees.
        connection.borderStatusSubscribedWindows.insert(7)
        connection.subscribeWindowStatusLine(windowId: 7)
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_stl_7", value: "L"))
        await connection.statusLineParsesSettledForTesting()
        #expect(connection.statusLine(forWindow: 7) != nil)
        connection.handleMessageForTesting(.windowClose(windowId: 7))
        #expect(connection.statusLine(forWindow: 7) == nil)
        #expect(changed.last == 7)
        #expect(try sentCommands(writer, pipe).contains("refresh-client -B cmux_stl_7 -B cmux_str_7 -B cmux_sts_7"))
    }

    /// A reconnect forgets every window's line: windows may have closed during the outage, and
    /// a restarted server reuses window ids from `@0`.
    @Test func reconnectForgetsStatusLines() async {
        let (connection, writer, pipe) = connectedWire()
        defer {
            connection.stop()
            writer.close()
            try? pipe.fileHandleForReading.close()
        }
        connection.handleMessageForTesting(.subscriptionChanged(name: "cmux_stl_0", value: "before"))
        await connection.statusLineParsesSettledForTesting()
        #expect(connection.statusLine(forWindow: 0) != nil)
        connection.beginReconnecting()
        #expect(connection.statusLine(forWindow: 0) == nil)
    }

    /// A 400-character line has no line breaks of its own, is never cut in the middle, and the
    /// hover text is the whole line (STATUS-PLAN.md T4, owner decision (b) 2026-12-05).
    @Test func longLinesAreNeverCutInTheMiddleAndHoverShowsAll() throws {
        let long = String(repeating: "segment ", count: 50)
        let line = RemoteTmuxStatusLine(left: TmuxStyledText(parsing: long), right: TmuxStyledText(parsing: "end"))
        let text = try #require(SidebarTmuxStatusLineRenderer(fontSize: 10, defaultColor: .gray).attributedString(for: line))
        #expect(!text.string.contains("\n"))
        let paragraph = try #require(text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(paragraph.lineBreakMode != .byTruncatingMiddle)
        #expect(line.plainText == long + "  end")
    }

    // MARK: - Review F88

    /// A status change refreshes the sidebar row only: the workspace object itself does not
    /// announce a change, so the pane view that observes it is not re-evaluated.
    @Test func statusChangesReachTheSidebarButNotTheWorkspaceView() {
        let workspace = Workspace()
        var workspaceChanges = 0
        let objectChanges = workspace.objectWillChange.sink { workspaceChanges += 1 }
        defer { objectChanges.cancel() }
        var sidebarStates: [RemoteTmuxStatusLine?] = []
        let sidebar = workspace.tmuxStatusLinePublisher.sink { sidebarStates.append($0) }
        defer { sidebar.cancel() }

        workspace.tmuxStatusLine = RemoteTmuxStatusLine(left: TmuxStyledText(parsing: "12:04"))
        workspace.tmuxStatusLine = RemoteTmuxStatusLine(left: TmuxStyledText(parsing: "12:05"))

        #expect(workspaceChanges == 0)
        #expect(sidebarStates.compactMap { $0?.left.plainText } == ["12:04", "12:05"])
    }

    @Test func rowTextKeepsTmuxColoursAndIsNotCutInTheMiddle() throws {
        let line = RemoteTmuxStatusLine(
            left: TmuxStyledText(parsing: "#[fg=#268bd2,bg=#002b36]petit"),
            right: TmuxStyledText(parsing: "12:04")
        )
        let text = try #require(SidebarTmuxStatusLineRenderer(
            fontSize: 10, defaultColor: .gray
        ).attributedString(for: line))
        #expect(text.string == "petit  12:04")
        let foreground = try #require(text.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor)
        #expect(abs(foreground.redComponent - 0x26 / 255.0) < 0.01)
        #expect(text.attribute(.backgroundColor, at: 0, effectiveRange: nil) != nil)
        let paragraph = try #require(text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(paragraph.lineBreakMode != .byTruncatingMiddle)
        #expect(SidebarTmuxStatusLineRenderer(fontSize: 10, defaultColor: .gray).attributedString(for: RemoteTmuxStatusLine()) == nil)
    }

    @Test func paletteColoursFollowTmux() {
        let red = TmuxStyledText.Color.paletteRGB(1)
        #expect(red.0 == 205 && red.1 == 0 && red.2 == 0)
        let cube = TmuxStyledText.Color.paletteRGB(33)
        #expect(cube.0 == 0 && cube.1 == 135 && cube.2 == 255)
        let grey = TmuxStyledText.Color.paletteRGB(244)
        #expect(grey.0 == 128 && grey.1 == 128 && grey.2 == 128)
    }

    // MARK: - Owner decision (b), 2026-12-05: the row wraps to two lines

    /// A line like the owner's: powerline segments on both sides, the host name and the date.
    private func ownersLine() -> RemoteTmuxStatusLine {
        RemoteTmuxStatusLine(
            left: TmuxStyledText(parsing: "#[fg=colour231,bg=colour31] petit #[fg=colour31,bg=colour236]\u{E0B0}#[fg=colour250] ~/src/cmux "),
            right: TmuxStyledText(parsing: "#[fg=colour236]\u{E0B2}#[fg=colour250,bg=colour236] 17:59 \u{E0B3} Sat 2026-12-05 ")
        )
    }

    /// The status view as the row shows it, holding `line`.
    private func statusView(for line: RemoteTmuxStatusLine) throws -> SidebarRowTextView {
        let text = try #require(SidebarTmuxStatusLineRenderer(fontSize: 10, defaultColor: .gray).attributedString(for: line))
        let view = SidebarWorkspaceRowTableCellView.makeTmuxStatusView()
        SidebarWorkspaceRowTableCellView.showTmuxStatus(text, hover: line.plainText, in: view)
        return view
    }

    /// The width the whole line needs on one line.
    private func oneLineWidth(_ view: SidebarRowTextView) -> CGFloat {
        view.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: 10_000, height: 10_000)).width ?? 0
    }

    /// A line that fits keeps the row at one status line.
    @Test func aLineThatFitsStaysOneLine() throws {
        let view = try statusView(for: ownersLine())
        let layout = SidebarWorkspaceRowTableCellView.tmuxStatusLayout(of: view, width: oneLineWidth(view) + 20)
        #expect(layout.lines == 1)
    }

    /// When the sidebar is too narrow for the line, the row wraps to a second line instead of
    /// cutting the middle, and the second line is a whole line's height.
    @Test func aLineTooLongForTheSidebarWrapsToTwoLines() throws {
        let view = try statusView(for: ownersLine())
        let width = (oneLineWidth(view) * 0.7).rounded()
        let layout = SidebarWorkspaceRowTableCellView.tmuxStatusLayout(of: view, width: width)
        #expect(layout.lines == 2, "height \(layout.height), one line \(layout.lineHeight), width \(width)")
        #expect(layout.lineBreakMode != .byTruncatingMiddle)
        #expect(layout.toolTip == ownersLine().plainText)
    }

    /// Two lines at most: a line that needs more is cut at the end of the second line, and the
    /// hover text is still the whole line.
    @Test func aVeryLongLineIsCappedAtTwoLines() throws {
        let long = RemoteTmuxStatusLine(
            left: TmuxStyledText(parsing: String(repeating: "segment ", count: 50)),
            right: TmuxStyledText(parsing: "Sat 2026-12-05")
        )
        let view = try statusView(for: long)
        let layout = SidebarWorkspaceRowTableCellView.tmuxStatusLayout(of: view, width: 180)
        #expect(layout.lines == 2, "height \(layout.height), one line \(layout.lineHeight)")
        #expect(layout.toolTip == long.plainText)
    }

    /// No status line hides the view, and its hover text goes with it.
    @Test func noLineHidesTheViewAndItsHoverText() throws {
        let view = try statusView(for: ownersLine())
        SidebarWorkspaceRowTableCellView.showTmuxStatus(nil, hover: nil, in: view)
        #expect(view.isHidden)
        #expect(view.toolTip == nil)
    }
}
