import CmuxRemoteSession
import Foundation
import Testing

/// The `@cmux_request` and `@cmux_reply` pane-option formats (BACKLOG 9a, MDOPEN-PLAN.md
/// steps 1 and 2; A3, A4).
@Suite struct RemoteTmuxPaneRequestTests {
    @Test func aMarkdownOpenRequestIsRead() {
        let request = RemoteTmuxPaneRequest(optionValue: #"{"id":"a1-B_2","pane":"%7","verb":"markdown.open","path":"/home/me/notes.md"}"#)
        #expect(request == RemoteTmuxPaneRequest(id: "a1-B_2", verb: .markdownOpen, path: "/home/me/notes.md", pane: "%7"))
    }

    @Test func focusAndFontSizeAreRead() {
        let request = RemoteTmuxPaneRequest(
            optionValue: #"{"id":"x","pane":"%1","verb":"markdown.open","path":"/a.md","focus":true,"font_size":15}"#
        )
        #expect(request?.focus == true)
        #expect(request?.fontSize == 15)
    }

    /// Paths are data: spaces, quotes, shell syntax and non-ASCII text are kept as written.
    @Test func hostilePathsAreKeptAsData() {
        for path in ["/a b/c d.md", "/it's \"q\".md", "/$(rm -rf ~).md", "/`id`;ls.md", "/-rf.md", "/café/文.md"] {
            let json = String(data: try! JSONSerialization.data(withJSONObject: ["id": "p", "pane": "%3", "verb": "markdown.open", "path": path]), encoding: .utf8)!
            #expect(RemoteTmuxPaneRequest(optionValue: json)?.path == path, "\(path)")
        }
    }

    @Test func invalidRequestsAreIgnored() {
        let rejected = [
            "",
            "not json",
            "[1,2]",
            #"{"verb":"markdown.open","path":"/a.md"}"#, // no id
            #"{"id":"","verb":"markdown.open","path":"/a.md"}"#,
            #"{"id":"has space","verb":"markdown.open","path":"/a.md"}"#,
            #"{"id":"\#(String(repeating: "a", count: 65))","verb":"markdown.open","path":"/a.md"}"#,
            #"{"id":"x","verb":"run","path":"/a.md"}"#,
            #"{"id":"x","verb":"markdown.open"}"#,
            #"{"id":"x","verb":"markdown.open","path":"relative.md"}"#,
            #"{"id":"x","verb":"markdown.open","path":""}"#,
            #"{"id":"x","verb":"markdown.open","path":"/a\nb.md"}"#,
            #"{"id":"x","verb":"markdown.open","path":"/a\u0000b.md"}"#,
            #"{"id":"x","verb":"markdown.open","path":7}"#,
            #"{"id":"x","verb":"markdown.open","path":"/a.md","font_size":"big"}"#,
        ]
        for value in rejected {
            #expect(RemoteTmuxPaneRequest(optionValue: value) == nil, "\(value)")
        }
    }

    @Test func oversizedValuesAreIgnored() {
        let path = "/" + String(repeating: "a", count: RemoteTmuxPaneRequest.maximumBytes)
        let value = #"{"id":"x","pane":"%1","verb":"markdown.open","path":"\#(path)"}"#
        #expect(RemoteTmuxPaneRequest(optionValue: value) == nil)
    }

    /// Review F108: a request names the pane it comes from (`%` and digits), so a value set
    /// for a window, a session or globally, which tmux reports in every pane, is taken once.
    @Test func aRequestMustNameItsPane() {
        let rejected = [
            #"{"id":"x","verb":"markdown.open","path":"/a.md"}"#,
            #"{"id":"x","pane":"","verb":"markdown.open","path":"/a.md"}"#,
            #"{"id":"x","pane":"7","verb":"markdown.open","path":"/a.md"}"#,
            #"{"id":"x","pane":"%","verb":"markdown.open","path":"/a.md"}"#,
            #"{"id":"x","pane":"%7 ","verb":"markdown.open","path":"/a.md"}"#,
            #"{"id":"x","pane":"%x","verb":"markdown.open","path":"/a.md"}"#,
            #"{"id":"x","pane":7,"verb":"markdown.open","path":"/a.md"}"#,
        ]
        for value in rejected {
            #expect(RemoteTmuxPaneRequest(optionValue: value) == nil, "\(value)")
        }
        #expect(RemoteTmuxPaneRequest(optionValue: #"{"id":"x","pane":"%12","verb":"markdown.open","path":"/a.md"}"#)?.pane == "%12")
    }

    @Test func theReplyIsOneLineOfJSON() throws {
        let reply = RemoteTmuxPaneReply(id: "a1", ok: false, message: "No such file: /it's\nhere.md")
        let value = reply.optionValue
        #expect(!value.contains("\n"))
        let object = try #require(try JSONSerialization.jsonObject(with: Data(value.utf8)) as? [String: Any])
        #expect(object["id"] as? String == "a1")
        #expect(object["ok"] as? Bool == false)
        #expect(object["message"] as? String == "No such file: /it's\nhere.md")
    }

    @Test func theWaitChannelNamesTheRequest() {
        #expect(RemoteTmuxPaneReply.waitChannel(id: "a1") == "cmux-req-a1")
    }
}
