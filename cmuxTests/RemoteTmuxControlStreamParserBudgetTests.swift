import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

@Suite struct RemoteTmuxControlStreamParserBudgetTests {
    @Test func pendingLineOverflowEmitsStreamErrorAndResetsParser() {
        var parser = RemoteTmuxControlStreamParser(maxBufferedLineBytes: 8, maxCommandBlockBytes: 1024)

        let overflow = parser.feed(Data("abcdefghi".utf8))
        #expect(overflow == [.streamError("line exceeded 8 bytes")])
        #expect(parser.feed(Data("%exit\r\n".utf8)) == [.exit(reason: nil)])
    }

    @Test func commandBlockOverflowEmitsStreamErrorAndResetsParser() {
        var parser = RemoteTmuxControlStreamParser(maxBufferedLineBytes: 128, maxCommandBlockBytes: 10)

        #expect(parser.feed(Data("%begin 1700000000 7 1\r\n".utf8)).isEmpty)
        let overflow = parser.feed(Data("123456\r\nabcdef\r\n".utf8))
        #expect(overflow == [.streamError("command block exceeded 10 bytes")])
        #expect(parser.feed(Data("%window-add @5\r\n".utf8)) == [.windowAdd(windowId: 5)])
    }

    // MARK: - Review F97 and F105: over-long status-line messages

    private static let statusPrefixes = [
        "%subscription-changed cmux_stl_", "%subscription-changed cmux_str_", "%subscription-changed cmux_sts_",
    ]

    private func statusParser() -> RemoteTmuxControlStreamParser {
        RemoteTmuxControlStreamParser(
            maxBufferedLineBytes: 64, maxCommandBlockBytes: 1024,
            droppableOverlongLinePrefixes: Self.statusPrefixes
        )
    }

    /// Feeds `chunks` one at a time and returns every message except dropped-line notes.
    private func feed(_ parser: inout RemoteTmuxControlStreamParser, _ chunks: [String]) -> [RemoteTmuxControlMessage] {
        chunks.flatMap { parser.feed(Data($0.utf8)) }.filter {
            if case .ignoredNotification = $0 { return false }
            return true
        }
    }

    /// One over-long status line is dropped; the stream stays in sync, so the next ordinary
    /// notification and the next status update both arrive intact. The line is split across
    /// chunks, as a pipe delivers it.
    @Test func anOverlongStatusLineIsDroppedAndTheStreamStaysInSync() {
        var parser = statusParser()
        let huge = String(repeating: "x", count: 300)
        let messages = feed(&parser, [
            "%subscription-changed cmux_str_1 $0 @1 1 - : " + huge.prefix(100),
            String(huge.dropFirst(100)) + "\r\n%window-add @5\r",
            "\n%subscription-changed cmux_str_1 $0 @1 1 - : after\r\n",
        ])
        #expect(messages == [
            .windowAdd(windowId: 5),
            .subscriptionChanged(name: "cmux_str_1", value: "after"),
        ])
    }

    /// F105: a line of nothing but style markup is just as long, and is dropped the same way.
    @Test func anOverlongLineOfPureStyleMarkupIsDropped() {
        var parser = statusParser()
        let markup = String(repeating: "#[fg=red]#[bg=#002b36]", count: 40)
        let messages = feed(&parser, [
            "%subscription-changed cmux_stl_2 $0 @2 2 - : \(markup)\r\n",
            "%subscription-changed cmux_stl_2 $0 @2 2 - : left\r\n",
        ])
        #expect(messages == [.subscriptionChanged(name: "cmux_stl_2", value: "left")])
    }

    /// The dropped line's bytes are never buffered, however long it is.
    @Test func aDroppedLineIsNotBuffered() {
        var parser = statusParser()
        _ = parser.feed(Data("%subscription-changed cmux_sts_3 $0 @3 3 - : ".utf8))
        for _ in 0..<100 { _ = parser.feed(Data(String(repeating: "y", count: 1_000).utf8)) }
        #expect(parser.unterminatedTail.utf8.count <= 64)
        #expect(feed(&parser, ["\r\n%exit\r\n"]) == [.exit(reason: nil)])
    }

    /// Other over-long lines still fail the stream: only the status line's own messages may be
    /// dropped, because only they can be lost without leaving the mirror inconsistent.
    @Test func otherOverlongLinesStillFailTheStream() {
        var parser = statusParser()
        let cwd = parser.feed(Data(("%subscription-changed cmux_cwd_1 $0 @1 1 %1 : " + String(repeating: "z", count: 100)).utf8))
        #expect(cwd == [.streamError("line exceeded 64 bytes")])
        var other = statusParser()
        let output = other.feed(Data(("%output %1 " + String(repeating: "z", count: 100)).utf8))
        #expect(output == [.streamError("line exceeded 64 bytes")])
    }

    /// Inside a command block nothing is dropped: the block's reply would be incomplete.
    @Test func anOverlongStatusLikeLineInsideABlockStillFails() {
        var parser = statusParser()
        #expect(parser.feed(Data("%begin 1700000000 7 1\r\n".utf8)).isEmpty)
        let inside = parser.feed(Data(("%subscription-changed cmux_stl_1 " + String(repeating: "q", count: 100)).utf8))
        #expect(inside == [.streamError("line exceeded 64 bytes")])
    }
}
