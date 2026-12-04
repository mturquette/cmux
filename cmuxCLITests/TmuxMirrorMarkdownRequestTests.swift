import Foundation
import Testing

// TmuxMirrorMarkdownRequest.swift compiles into this target, so it needs no app import.

/// `cmux markdown open` in a tmux mirror pane (BACKLOG 9a step 3, Q-V1).
@Suite struct TmuxMirrorMarkdownRequestTests {
    // MARK: Arguments

    @Test func openAndShorthandBothParse() {
        #expect(TmuxMirrorMarkdownRequest.parse(["open", "notes.md"])
            == TmuxMirrorMarkdownRequest(path: "notes.md", focus: false, fontSize: nil, ignoredOptions: []))
        #expect(TmuxMirrorMarkdownRequest.parse(["notes.md"])?.path == "notes.md")
    }

    @Test func focusAndFontSizeAreCarried() {
        let request = TmuxMirrorMarkdownRequest.parse(["open", "a.md", "--focus", "true", "--font-size", "15.555"])
        #expect(request?.focus == true)
        #expect(request?.fontSize == 15.56)
    }

    @Test func explicitRoutingStaysOnTheSocket() {
        #expect(TmuxMirrorMarkdownRequest.parse(["open", "a.md", "--workspace", "workspace:2"]) == nil)
        #expect(TmuxMirrorMarkdownRequest.parse(["open", "a.md", "--window", "window:1"]) == nil)
    }

    @Test func surfaceAndDirectionAreIgnoredWithANotice() {
        let request = TmuxMirrorMarkdownRequest.parse(["open", "a.md", "--surface", "surface:3", "--direction", "down"])
        #expect(request?.path == "a.md")
        #expect(request?.ignoredOptions == ["--surface", "--direction"])
    }

    @Test(arguments: [
        [String](), ["open"], ["open", "a.md", "b.md"], ["--help"], ["open", "a.md", "--bogus"],
        ["open", "a.md", "--focus", "maybe"], ["open", "a.md", "--font-size", "200"],
    ])
    func malformedArgumentsGoToTheSocketPathForItsUsageMessage(_ args: [String]) {
        #expect(TmuxMirrorMarkdownRequest.parse(args) == nil)
    }

    // MARK: The pane

    @Test func paneComesFromTMUXAndTMUXPANE() {
        let pane = TmuxMirrorPane(environment: ["TMUX": "/tmp/a,b/s,123,0", "TMUX_PANE": "%7"])
        #expect(pane?.socketPath == "/tmp/a,b/s")
        #expect(pane?.paneID == "%7")
        #expect(TmuxMirrorPane(environment: ["TMUX_PANE": "%7"]) == nil)
        #expect(TmuxMirrorPane(environment: ["TMUX": "/tmp/s,1,0", "TMUX_PANE": "7"]) == nil)
        #expect(TmuxMirrorPane(environment: ["TMUX": "/tmp/s,1,0"]) == nil)
    }

    // MARK: The exchange

    /// A tmux that records every call and answers like a server with a mirror attached.
    private final class FakeTmux {
        var calls: [[String]] = []
        var marker = "CMUX_REMOTE_TMUX_MIRROR=1"
        var reply: String?
        var answers = true
        /// Per-attempt answers; when empty, `answers` applies.
        var answerQueue: [Bool] = []

        func run(_ args: [String]) -> (status: Int32, output: String) {
            calls.append(args)
            switch args.first {
            case "show-environment":
                return marker.isEmpty ? (1, "") : (0, marker + "\n")
            case "show-options":
                return (0, (reply ?? "") + "\n")
            default:
                return (0, "")
            }
        }

        var requestValue: [String: Any]? {
            guard let set = calls.first(where: { $0.first == "set-option" && $0.contains("@cmux_request") && !$0.contains("-pu") }),
                  let value = set.last
            else { return nil }
            return try? JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any]
        }
    }

    private func client(_ fake: FakeTmux, waited: @escaping (String, TimeInterval) -> Void = { _, _ in }) -> TmuxMirrorPaneRequestClient {
        TmuxMirrorPaneRequestClient(
            pane: TmuxMirrorPane(environment: ["TMUX": "/tmp/s,1,0", "TMUX_PANE": "%7"])!,
            tmux: { fake.run($0) },
            waitFor: { channel, timeout in
                waited(channel, timeout)
                return fake.answerQueue.isEmpty ? fake.answers : fake.answerQueue.removeFirst()
            },
            makeID: { "abc123" }
        )
    }

    @Test func mirroredOnlyWithTheSessionMarker() {
        let fake = FakeTmux()
        #expect(client(fake).isMirrored())
        #expect(fake.calls.last == ["show-environment", "-t", "%7", "CMUX_REMOTE_TMUX_MIRROR"])
        fake.marker = ""
        #expect(!client(fake).isMirrored())
    }

    @Test func requestNamesItsPaneIdPathAndOptions() throws {
        let fake = FakeTmux()
        fake.reply = #"{"id":"abc123","message":"Opened /w/a b.md","ok":true}"#
        var channel = ""
        var limit: TimeInterval = 0
        let outcome = client(fake, waited: { channel = $0; limit = $1 }).send(
            TmuxMirrorMarkdownRequest(path: "a b.md", focus: true, fontSize: 14, ignoredOptions: []),
            absolutePath: "/w/a b.md"
        )
        #expect(outcome == .answered(ok: true, message: "Opened /w/a b.md"))
        let value = try #require(fake.requestValue)
        #expect(value["id"] as? String == "abc123")
        #expect(value["pane"] as? String == "%7")
        #expect(value["verb"] as? String == "markdown.open")
        #expect(value["path"] as? String == "/w/a b.md")
        #expect(value["focus"] as? Bool == true)
        #expect(value["font_size"] as? Double == 14)
        #expect(channel == "cmux-req-abc123")
        #expect(limit == 2)
    }

    @Test func errorRepliesAreReported() {
        let fake = FakeTmux()
        fake.reply = #"{"id":"abc123","message":"No such file: /w/x.md","ok":false}"#
        let outcome = client(fake).send(
            TmuxMirrorMarkdownRequest(path: "x.md", focus: false, fontSize: nil, ignoredOptions: []), absolutePath: "/w/x.md"
        )
        #expect(outcome == .answered(ok: false, message: "No such file: /w/x.md"))
    }

    @Test func noAnswerWhenNothingSignalsOrTheReplyIsAnotherRequests() {
        let fake = FakeTmux()
        fake.answers = false
        let request = TmuxMirrorMarkdownRequest(path: "a.md", focus: false, fontSize: nil, ignoredOptions: [])
        #expect(client(fake).send(request, absolutePath: "/w/a.md") == .noAnswer)
        fake.answers = true
        fake.reply = #"{"id":"other","message":"Opened /w/a.md","ok":true}"#
        #expect(client(fake).send(request, absolutePath: "/w/a.md") == .noAnswer)
    }

    /// A command run at once in a new pane can set its request before the app watches the pane;
    /// the app takes that first value as one left before the attach. The next attempt carries a
    /// new id, which the app does take, and the attempts together wait 10 seconds.
    @Test func anUnseenRequestIsSentAgainWithANewId() {
        let fake = FakeTmux()
        fake.answerQueue = [false, true]
        fake.reply = #"{"id":"id2","message":"Opened /w/a.md","ok":true}"#
        var ids = ["id1", "id2", "id3"]
        var waits: [TimeInterval] = []
        let client = TmuxMirrorPaneRequestClient(
            pane: TmuxMirrorPane(environment: ["TMUX": "/tmp/s,1,0", "TMUX_PANE": "%7"])!,
            tmux: { fake.run($0) },
            waitFor: { _, timeout in
                waits.append(timeout)
                return fake.answerQueue.isEmpty ? false : fake.answerQueue.removeFirst()
            },
            makeID: { ids.removeFirst() }
        )
        let request = TmuxMirrorMarkdownRequest(path: "a.md", focus: false, fontSize: nil, ignoredOptions: [])
        #expect(client.send(request, absolutePath: "/w/a.md") == .answered(ok: true, message: "Opened /w/a.md"))
        let sentIDs = fake.calls
            .filter { $0.first == "set-option" && $0.contains("@cmux_request") && !$0.contains("-pu") }
            .compactMap { try? JSONSerialization.jsonObject(with: Data(($0.last ?? "").utf8)) as? [String: Any] }
            .compactMap { $0["id"] as? String }
        #expect(sentIDs == ["id1", "id2"])

        let silent = FakeTmux()
        silent.answers = false
        waits = []
        ids = ["a", "b", "c"]
        let silentClient = TmuxMirrorPaneRequestClient(
            pane: TmuxMirrorPane(environment: ["TMUX": "/tmp/s,1,0", "TMUX_PANE": "%7"])!,
            tmux: { silent.run($0) },
            waitFor: { _, timeout in waits.append(timeout); return false },
            makeID: { ids.removeFirst() }
        )
        #expect(silentClient.send(request, absolutePath: "/w/a.md") == .noAnswer)
        #expect(waits.reduce(0, +) == 10)
        #expect(waits.count == 3)
    }

    @Test func bothOptionsAreClearedWhateverHappens() {
        for answers in [true, false] {
            let fake = FakeTmux()
            fake.answers = answers
            fake.reply = #"{"id":"abc123","message":"Opened /w/a.md","ok":true}"#
            _ = client(fake).send(
                TmuxMirrorMarkdownRequest(path: "a.md", focus: false, fontSize: nil, ignoredOptions: []), absolutePath: "/w/a.md"
            )
            #expect(Array(fake.calls.suffix(2)) == [
                ["set-option", "-pu", "-t", "%7", "@cmux_request"],
                ["set-option", "-pu", "-t", "%7", "@cmux_reply"],
            ])
        }
    }

    @Test func aRequestOver4KBIsNotSent() {
        let fake = FakeTmux()
        let outcome = client(fake).send(
            TmuxMirrorMarkdownRequest(path: "x", focus: false, fontSize: nil, ignoredOptions: []),
            absolutePath: "/" + String(repeating: "a", count: 4_100)
        )
        #expect(outcome == .tooLong)
        #expect(fake.requestValue == nil)
    }

    @Test func hostilePathsTravelAsData() throws {
        let path = "/w/$(touch pwned); `id` \"q\" café\n.md"
        let value = try #require(TmuxMirrorPaneRequestClient.requestValue(
            id: "abc123", pane: "%7", path: path, focus: false, fontSize: nil
        ))
        #expect(!value.contains("\n"))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any])
        #expect(object["path"] as? String == path)
    }
}
