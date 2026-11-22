import CmuxRemoteSession
import Foundation
import Testing

/// Tests the tmux passthrough unwrapper used on mirrored `%output`. Claude Code
/// inside tmux sends its OSC 777 notification as
/// `ESC P tmux; ESC ESC ] 777;notify;… BEL ESC \`, and a control-mode client
/// receives that envelope raw. The unwrapper must hand on the inner sequence
/// exactly, survive a chunk split at any byte, and leave every other byte,
/// including other DCS sequences, untouched.
@Suite struct RemoteTmuxPassthroughUnwrapperTests {
    private let ESC = "\u{1b}"
    private let BEL = "\u{07}"
    private var ST: String { "\(ESC)\\" }

    private func bytes(_ s: String) -> Data { Data(s.utf8) }

    /// tmux's passthrough encoding: double every ESC and wrap.
    private func wrapped(_ inner: String) -> String {
        "\(ESC)Ptmux;" + inner.replacingOccurrences(of: ESC, with: ESC + ESC) + ST
    }

    private func unwrap(_ chunks: [Data]) -> Data {
        var unwrapper = RemoteTmuxPassthroughUnwrapper()
        var out = Data()
        for chunk in chunks { out.append(unwrapper.unwrap(chunk)) }
        return out
    }

    private func unwrap(_ s: String) -> Data { unwrap([bytes(s)]) }

    /// Every way of cutting `input` into two chunks, plus one byte per chunk.
    private func splits(_ input: String) -> [[Data]] {
        let all = Array(input.utf8)
        var result: [[Data]] = (0...all.count).map { cut in
            [Data(all[..<cut]), Data(all[cut...])]
        }
        result.append(all.map { Data([$0]) })
        return result
    }

    // MARK: - Envelopes

    @Test func unwrapsABelTerminatedNotification() {
        let inner = "\(ESC)]777;notify;Claude Code;Claude is waiting for your input\(BEL)"
        #expect(unwrap("a" + wrapped(inner) + "b") == bytes("a" + inner + "b"))
    }

    @Test func unwrapsAnStTerminatedNotification() {
        let inner = "\(ESC)]777;notify;Claude Code;done\(ST)"
        #expect(unwrap(wrapped(inner)) == bytes(inner))
    }

    @Test func unwrapsBackToBackEnvelopes() {
        let first = "\(ESC)]9;one\(BEL)"
        let second = "\(ESC)]0;title\(ST)"
        #expect(unwrap(wrapped(first) + wrapped(second)) == bytes(first + second))
    }

    @Test func unwrapsTheSameAtEverySplitPoint() {
        let inner = "\(ESC)]777;notify;T;B\(ST)"
        let input = "x" + wrapped(inner) + "y"
        for chunks in splits(input) {
            #expect(unwrap(chunks) == bytes("x" + inner + "y"))
        }
    }

    @Test func streamsAnUnterminatedEnvelopeWithoutHoldingItBack() {
        var unwrapper = RemoteTmuxPassthroughUnwrapper()
        let out = unwrapper.unwrap(bytes("\(ESC)Ptmux;\(ESC)\(ESC)]0;still typing"))
        #expect(out == bytes("\(ESC)]0;still typing"))
    }

    // MARK: - Everything else passes through

    @Test func leavesPlainTextAndOtherEscapesUntouched() {
        let input = "ls\r\n\(ESC)[31mred\(ESC)[0m \(ESC)]8;;https://x\(ST)link\(ESC)]8;;\(ST)\(ESC)\(ESC)[A"
        for chunks in splits(input) {
            #expect(unwrap(chunks) == bytes(input))
        }
    }

    @Test func leavesOtherDcsSequencesUntouched() {
        let input = "\(ESC)P1$r0m\(ST) \(ESC)Pq#0;2;0;0;0\(ST) \(ESC)Ptmu\(ESC)\(ESC)x\(ST) \(ESC)Ptmux\(ST)"
        for chunks in splits(input) {
            #expect(unwrap(chunks) == bytes(input))
        }
    }

    // MARK: - With the notification filter

    @Test func aWrappedNotificationReachesTheFilterOnceAtEverySplitPoint() {
        let input = "ok " + wrapped("\(ESC)]777;notify;Claude Code;Claude is waiting for your input\(BEL)") + "$ "
        for chunks in splits(input) {
            var unwrapper = RemoteTmuxPassthroughUnwrapper()
            var filter = RemoteTmuxNotificationOSCFilter()
            var out = Data()
            var hits: [(String, String)] = []
            for chunk in chunks {
                out.append(filter.filter(unwrapper.unwrap(chunk)) { hits.append(($0, $1)) })
            }
            #expect(out == bytes("ok $ "))
            #expect(hits.count == 1)
            #expect(hits.first?.0 == "Claude Code")
            #expect(hits.first?.1 == "Claude is waiting for your input")
        }
    }
}
