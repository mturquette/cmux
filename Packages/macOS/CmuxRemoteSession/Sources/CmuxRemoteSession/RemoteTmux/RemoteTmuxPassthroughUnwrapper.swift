public import Foundation

/// Unwraps tmux passthrough envelopes in a mirrored pane's output stream.
///
/// A program inside tmux that wants the outer terminal to see an escape
/// sequence (Claude Code's OSC 777 notification is the common case) wraps it
/// as `ESC P tmux; <sequence with every ESC doubled> ESC \`. A normal tmux
/// client is a terminal, so tmux unwraps the envelope for it when
/// `allow-passthrough` is on. A control-mode client gets the pane's raw pty
/// bytes in `%output` instead, envelope included, whatever that option says.
/// The mirror is that outer terminal, so it unwraps the envelope here, before
/// the OSC notification filter and the Ghostty surface see the stream.
///
/// Stateful across calls: a `%output` chunk can split the envelope at any
/// byte, including between the two ESCs of a doubled pair. The only bytes
/// ever held back are a pending ESC and the at most six bytes of an
/// unfinished `ESC P tmux;` introducer; the wrapped sequence itself streams
/// through as it arrives. Any other DCS passes through byte-identical.
public struct RemoteTmuxPassthroughUnwrapper {
    private enum State {
        case text        // normal passthrough
        case esc         // saw ESC, holding it until we know if it's `ESC P`
        case introducer  // matching `ESC P tmux;`; bytes held in `held`
        case inner       // inside an envelope; streaming the wrapped sequence
        case innerEsc    // in an envelope, saw ESC: doubled ESC or the `ESC \` end
    }

    /// `P tmux;` after the ESC that starts the envelope.
    private static let introducer = Array("Ptmux;".utf8)

    private var state: State = .text
    /// Original bytes of an unfinished introducer, replayed verbatim if it
    /// turns out to be some other DCS.
    private var held: [UInt8] = []

    /// Creates an unwrapper with no buffered escape-sequence state.
    public init() {}

    /// Returns `data` with every tmux passthrough envelope replaced by the
    /// sequence it carries.
    public mutating func unwrap(_ data: Data) -> Data {
        // Hot path: not mid-sequence and no ESC in the chunk — nothing to do.
        if state == .text, !data.contains(0x1b) { return data }
        var out = [UInt8]()
        out.reserveCapacity(data.count)
        for byte in data { consume(byte, into: &out) }
        return Data(out)
    }

    private mutating func consume(_ byte: UInt8, into out: inout [UInt8]) {
        switch state {
        case .text:
            if byte == 0x1b {
                held = [0x1b]
                state = .esc
            } else {
                out.append(byte)
            }
        case .esc, .introducer:
            held.append(byte)
            let matched = held.count - 1
            if byte == Self.introducer[matched - 1] {
                if matched == Self.introducer.count {
                    held.removeAll(keepingCapacity: true)
                    state = .inner
                } else {
                    state = .introducer
                }
            } else {
                // Some other sequence: replay what was held, then let the
                // diverging byte start over in text (it may be a new ESC).
                held.removeLast()
                out.append(contentsOf: held)
                held.removeAll(keepingCapacity: true)
                state = .text
                consume(byte, into: &out)
            }
        case .inner:
            if byte == 0x1b {
                state = .innerEsc
            } else {
                out.append(byte)
            }
        case .innerEsc:
            if byte == 0x1b {
                out.append(0x1b)            // a doubled ESC is one wrapped ESC
                state = .inner
            } else if byte == 0x5c {
                state = .text               // `ESC \` ends the envelope
            } else {
                // tmux doubles every inner ESC, so a lone one is malformed:
                // end the envelope and pass the bytes on as they are.
                out.append(0x1b)
                state = .text
                consume(byte, into: &out)
            }
        }
    }
}
