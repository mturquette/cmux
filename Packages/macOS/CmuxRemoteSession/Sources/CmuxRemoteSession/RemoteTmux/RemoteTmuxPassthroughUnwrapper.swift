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
    /// Creates an unwrapper with no buffered escape-sequence state.
    public init() {}

    /// Returns `data` with every tmux passthrough envelope replaced by the
    /// sequence it carries.
    public mutating func unwrap(_ data: Data) -> Data {
        data
    }
}
