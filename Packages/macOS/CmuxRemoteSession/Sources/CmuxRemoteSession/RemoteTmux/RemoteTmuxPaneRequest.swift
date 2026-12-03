import Foundation

/// A request a command in a tmux mirror pane leaves for cmux in the pane option
/// `@cmux_request` (BACKLOG 9a, MDOPEN-PLAN.md). tmux tags the value with the pane it was
/// set on, so cmux knows which pane asked without trusting the shell's environment.
///
/// The value is one JSON object, at most ``maximumBytes`` long:
/// `{"id":"<1-64 of A-Z a-z 0-9 -_>","verb":"markdown.open","path":"/absolute/path",
/// "focus":false,"font_size":14}`. `focus` and `font_size` are optional. Anything else, a
/// relative path, or a path with a NUL or a line break is not a request.
public struct RemoteTmuxPaneRequest: Equatable, Sendable {
    /// What the request asks for.
    public enum Verb: String, Sendable {
        /// Open a file in cmux's viewer, beside the pane's window tabs.
        case markdownOpen = "markdown.open"
    }

    /// The largest request value read, in bytes; larger values are ignored.
    public static let maximumBytes = 4_096

    /// The id the command waits on; the reply carries it back.
    public let id: String
    /// What to do.
    public let verb: Verb
    /// An absolute path on the host of the tmux server.
    public let path: String
    /// Whether the new tab takes focus.
    public let focus: Bool
    /// The viewer's font size, if the command gave one.
    public let fontSize: Double?

    /// A request with the given fields, used as is.
    public init(id: String, verb: Verb, path: String, focus: Bool = false, fontSize: Double? = nil) {
        self.id = id
        self.verb = verb
        self.path = path
        self.focus = focus
        self.fontSize = fontSize
    }

    /// Reads a pane option value; `nil` when it is not a valid request.
    public init?(optionValue: String) {
        return nil // RED STUB: nothing is read yet (BACKLOG 9a).
    }
}

/// cmux's answer to a ``RemoteTmuxPaneRequest``, left in the pane option `@cmux_reply`.
public struct RemoteTmuxPaneReply: Equatable, Sendable {
    /// The request's id.
    public let id: String
    /// Whether cmux did what was asked (or, for a remote file, started fetching it).
    public let ok: Bool
    /// One line for the command to print.
    public let message: String

    /// A reply with the given fields.
    public init(id: String, ok: Bool, message: String) {
        self.id = id
        self.ok = ok
        self.message = message
    }

    /// The reply as the one-line JSON object the command reads: `{"id":…,"ok":…,"message":…}`.
    public var optionValue: String {
        "" // RED STUB: nothing is written yet (BACKLOG 9a).
    }

    /// The `tmux wait-for` channel the command waits on for request `id`.
    public static func waitChannel(id: String) -> String {
        "cmux-req-\(id)"
    }
}
