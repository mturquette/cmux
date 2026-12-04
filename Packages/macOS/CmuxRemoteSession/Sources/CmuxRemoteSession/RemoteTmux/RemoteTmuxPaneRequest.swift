import Foundation

/// A request a command in a tmux mirror pane leaves for cmux in the pane option
/// `@cmux_request` (BACKLOG 9a, MDOPEN-PLAN.md). tmux tags the value with the pane it was
/// set on, so cmux knows which pane asked without trusting the shell's environment.
///
/// The value is one JSON object, at most ``maximumBytes`` long:
/// `{"id":"<1-64 of A-Z a-z 0-9 -_>","pane":"%7","verb":"markdown.open","path":"/absolute/path",
/// "focus":false,"font_size":14}`. `pane` is the tmux pane the command runs in (`$TMUX_PANE`);
/// tmux reports a window-, session- or global-level value in every pane, so cmux takes a
/// request only in the pane it names (review F108). `focus` and `font_size` are optional. A
/// missing or malformed `pane`, a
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
    /// The pane the command runs in, as tmux names it (`%7`).
    public let pane: String
    /// Whether the new tab takes focus.
    public let focus: Bool
    /// The viewer's font size, if the command gave one.
    public let fontSize: Double?

    /// A request with the given fields, used as is.
    public init(id: String, verb: Verb, path: String, pane: String = "", focus: Bool = false, fontSize: Double? = nil) {
        self.id = id
        self.verb = verb
        self.path = path
        self.pane = pane
        self.focus = focus
        self.fontSize = fontSize
    }

    /// Reads a pane option value; `nil` when it is not a valid request.
    public init?(optionValue: String) {
        guard !optionValue.isEmpty, optionValue.utf8.count <= Self.maximumBytes,
              let object = try? JSONSerialization.jsonObject(with: Data(optionValue.utf8)) as? [String: Any],
              let id = object["id"] as? String, Self.isValidID(id),
              let verbName = object["verb"] as? String, let verb = Verb(rawValue: verbName),
              let path = object["path"] as? String, Self.isValidPath(path)
        else { return nil }
        var focus = false
        if let value = object["focus"] {
            guard let flag = value as? Bool else { return nil }
            focus = flag
        }
        var fontSize: Double?
        if let value = object["font_size"] {
            // JSONSerialization gives numbers as NSNumber; a Bool is also an NSNumber, so it is
            // excluded explicitly.
            guard let number = value as? NSNumber, !(value is Bool) else { return nil }
            fontSize = number.doubleValue
        }
        guard let pane = object["pane"] as? String, Self.isValidPane(pane) else { return nil }
        self.init(id: id, verb: verb, path: path, pane: pane, focus: focus, fontSize: fontSize)
    }

    /// 1 to 64 characters from `A-Z a-z 0-9 - _`, so the id is safe in a tmux channel name.
    static func isValidID(_ id: String) -> Bool {
        (1...64).contains(id.count) && id.unicodeScalars.allSatisfy { scalar in
            ("a"..."z").contains(scalar) || ("A"..."Z").contains(scalar) || ("0"..."9").contains(scalar)
                || scalar == "-" || scalar == "_"
        }
    }

    /// A tmux pane id: `%` followed by digits.
    static func isValidPane(_ pane: String) -> Bool {
        pane.count >= 2 && pane.hasPrefix("%") && pane.dropFirst().allSatisfy { ("0"..."9").contains($0) }
    }

    /// An absolute path with no NUL and no line break.
    static func isValidPath(_ path: String) -> Bool {
        path.hasPrefix("/") && !path.unicodeScalars.contains { $0 == "\0" || $0 == "\n" || $0 == "\r" }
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
        let object: [String: Any] = ["id": id, "ok": ok, "message": message]
        // JSONSerialization escapes line breaks inside strings, so the value is one line.
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8)
        else { return #"{"id":"","ok":false,"message":""}"# }
        return text
    }

    /// The `tmux wait-for` channel the command waits on for request `id`.
    public static func waitChannel(id: String) -> String {
        "cmux-req-\(id)"
    }
}
