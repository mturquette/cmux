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
        var focus = false
        var fontSize: Double?
        var ignored: [String] = []
        var positional: [String] = []
        var index = 0
        while index < args.count {
            let arg = args[index]
            switch arg {
            case "--workspace", "--window":
                return nil
            case "--surface", "--direction":
                guard index + 1 < args.count else { return nil }
                ignored.append(arg)
                index += 2
                continue
            case "--focus":
                guard index + 1 < args.count, let value = parseBool(args[index + 1]) else { return nil }
                focus = value
                index += 2
                continue
            case "--font-size":
                guard index + 1 < args.count else { return nil }
                let raw = args[index + 1].trimmingCharacters(in: .whitespacesAndNewlines)
                guard let size = Double(raw), size >= 8, size <= 96 else { return nil }
                fontSize = (size * 100).rounded() / 100
                index += 2
                continue
            default:
                if arg.hasPrefix("-") { return nil }
                positional.append(arg)
                index += 1
            }
        }
        if positional.first?.lowercased() == "open" { positional.removeFirst() }
        guard positional.count == 1, let path = positional.first, !path.isEmpty else { return nil }
        return TmuxMirrorMarkdownRequest(path: path, focus: focus, fontSize: fontSize, ignoredOptions: ignored)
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
        guard let tmux = environment["TMUX"], let pane = environment["TMUX_PANE"],
              pane.count >= 2, pane.hasPrefix("%"), pane.dropFirst().allSatisfy({ ("0"..."9").contains($0) })
        else { return nil }
        // The socket path itself may contain commas; the last two fields are the pid and session.
        var fields = tmux.split(separator: ",", omittingEmptySubsequences: false)
        guard fields.count >= 3 else { return nil }
        fields.removeLast(2)
        let socket = fields.joined(separator: ",")
        guard socket.hasPrefix("/") else { return nil }
        socketPath = socket
        paneID = pane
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
        let result = tmux(["show-environment", "-t", pane.paneID, Self.mirrorMarker])
        return result.status == 0
            && result.output.trimmingCharacters(in: .whitespacesAndNewlines) == "\(Self.mirrorMarker)=1"
    }

    /// How long each attempt waits for the reply; they add up to ``replyTimeout``. The app
    /// ignores the first value it sees in a pane it has just started watching (it may have been
    /// left before the attach), so a command run at once in a new pane can go unseen; the next
    /// attempt, with a new id, is a change the app takes.
    static let attemptWaits: [TimeInterval] = [2, 3, 5]

    /// Leaves the request, waits for the reply, and clears both options whatever happens (R8).
    func send(_ request: TmuxMirrorMarkdownRequest, absolutePath: String) -> Outcome {
        guard Self.requestValue(
            id: String(repeating: "x", count: 32), pane: pane.paneID, path: absolutePath,
            focus: request.focus, fontSize: request.fontSize
        ) != nil else { return .tooLong }
        defer {
            // Separate calls: tmux may refuse to unset an option that is not set.
            _ = tmux(["set-option", "-pu", "-t", pane.paneID, "@cmux_request"])
            _ = tmux(["set-option", "-pu", "-t", pane.paneID, "@cmux_reply"])
        }
        // A reply left by an earlier command must not be read as this one's.
        _ = tmux(["set-option", "-pu", "-t", pane.paneID, "@cmux_reply"])
        for wait in Self.attemptWaits {
            let id = makeID()
            guard let value = Self.requestValue(
                id: id, pane: pane.paneID, path: absolutePath, focus: request.focus, fontSize: request.fontSize
            ) else { return .tooLong }
            guard tmux(["set-option", "-p", "-t", pane.paneID, "@cmux_request", value]).status == 0 else {
                return .noAnswer
            }
            guard waitFor("cmux-req-\(id)", wait) else { continue }
            let reply = tmux(["show-options", "-pqv", "-t", pane.paneID, "@cmux_reply"])
            guard reply.status == 0, let parsed = Self.parseReply(reply.output, id: id) else { return .noAnswer }
            return .answered(ok: parsed.ok, message: parsed.message)
        }
        return .noAnswer
    }

    /// The request as the one-line JSON value the app reads, or nil when it is over 4 KB.
    static func requestValue(id: String, pane: String, path: String, focus: Bool, fontSize: Double?) -> String? {
        var object: [String: Any] = ["id": id, "pane": pane, "verb": "markdown.open", "path": path, "focus": focus]
        if let fontSize { object["font_size"] = fontSize }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
              data.count <= maximumRequestBytes,
              let text = String(data: data, encoding: .utf8)
        else { return nil }
        return text
    }

    /// The reply's `ok` and `message` when it answers request `id`.
    static func parseReply(_ value: String, id: String) -> (ok: Bool, message: String)? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let object = try? JSONSerialization.jsonObject(with: Data(trimmed.utf8)) as? [String: Any],
              object["id"] as? String == id,
              let ok = object["ok"] as? Bool,
              let message = object["message"] as? String
        else { return nil }
        return (ok, message)
    }
}
