import Foundation

/// `cmux markdown open <path>` typed in a pane of a tmux mirror (BACKLOG 9a, MDOPEN-PLAN.md
/// step 3, Q-V1).
///
/// In a mirror pane the shell's `CMUX_WORKSPACE_ID` and socket can belong to another cmux, or to
/// none, so the command does not use them. It leaves the request in its own pane's tmux option
/// `@cmux_request`, which the app showing the pane subscribes to, and waits on a `tmux wait-for`
/// channel for the reply in `@cmux_reply`. tmux, not the environment, says which pane asked.
struct TmuxMirrorMarkdownRequest: Equatable {
    /// The path as typed; the caller makes it absolute against the current folder.
    var path: String
    /// Whether the new tab takes focus (`--focus`; off by default, Q-V4).
    var focus: Bool
    /// The viewer's font size (`--font-size`).
    var fontSize: Double?
    /// Options a mirror pane does not honour (`--surface`, `--direction`): the tab always opens
    /// beside the pane's window tabs. The command prints a one-line notice for each.
    var ignoredOptions: [String]

    /// The request in the arguments after `markdown`, or nil when the socket path handles them:
    /// an explicit `--workspace` or `--window` (R6), a help flag, or arguments that path rejects
    /// with its own usage message.
    static func parse(_ args: [String]) -> TmuxMirrorMarkdownRequest? {
        nil // Placeholder until step 3 is implemented.
    }

    private static func parseBool(_ raw: String) -> Bool? {
        switch raw.lowercased() {
        case "1", "true", "yes", "on": return true
        case "0", "false", "no", "off": return false
        default: return nil
        }
    }
}

/// The tmux pane a command runs in, read from `TMUX` (`<socket>,<pid>,<session>`) and
/// `TMUX_PANE` (`%7`).
struct TmuxMirrorPane: Equatable {
    /// The tmux server's socket.
    let socketPath: String
    /// The pane id, `%` and digits.
    let paneID: String

    init?(environment: [String: String]) {
        nil // Placeholder until step 3 is implemented.
    }
}

/// Sends one ``TmuxMirrorMarkdownRequest`` through the pane's options and waits for the app's
/// reply. tmux is reached only through the injected closures, so the protocol is testable.
struct TmuxMirrorPaneRequestClient {
    /// How a request ended.
    enum Outcome: Equatable {
        /// The app answered; `ok` false carries its error.
        case answered(ok: Bool, message: String)
        /// Nothing answered within ``replyTimeout``: no app mirrors this pane.
        case noAnswer
        /// The request would be over the 4 KB the app reads.
        case tooLong
    }

    /// The longest the command waits for an app to take the request (R5).
    static let replyTimeout: TimeInterval = 10
    /// The largest request value the app reads (`RemoteTmuxPaneRequest.maximumBytes`).
    static let maximumRequestBytes = 4_096
    /// The session-environment marker every mirror attach sets.
    static let mirrorMarker = "CMUX_REMOTE_TMUX_MIRROR"

    /// The pane the command runs in.
    let pane: TmuxMirrorPane
    /// Runs `tmux -S <socket> <arguments>`; returns its exit status and standard output.
    let tmux: (_ arguments: [String]) -> (status: Int32, output: String)
    /// Waits on a `tmux wait-for` channel; false when `timeout` passed first.
    let waitFor: (_ channel: String, _ timeout: TimeInterval) -> Bool
    /// A fresh request id (1 to 64 of `A-Z a-z 0-9 - _`).
    let makeID: () -> String

    /// Whether a cmux mirror attached to this pane's session (the marker in its environment).
    func isMirrored() -> Bool {
        false // Placeholder until step 3 is implemented.
    }

    /// Leaves the request, waits for the reply, and clears both options whatever happens (R8).
    func send(_ request: TmuxMirrorMarkdownRequest, absolutePath: String) -> Outcome {
        .noAnswer // Placeholder until step 3 is implemented.
    }

    /// The request as the one-line JSON value the app reads, or nil when it is over 4 KB.
    static func requestValue(id: String, pane: String, path: String, focus: Bool, fontSize: Double?) -> String? {
        nil // Placeholder until step 3 is implemented.
    }

    /// The reply's `ok` and `message` when it answers request `id`.
    static func parseReply(_ value: String, id: String) -> (ok: Bool, message: String)? {
        nil // Placeholder until step 3 is implemented.
    }
}
