import Foundation

/// Parsed arguments for `cmux tmux-mirror`.
///
/// `cmux tmux-mirror [--socket-name <n> | --socket-path <p>] [--new-window] [--name <title>]
/// [--focus | --no-focus]`, with `list`, `attach <session>`, `new <session> [--cwd <path>]`
/// (also `start`) and `detach [<session>]` subcommands, following `cmux ssh-tmux`.
struct TmuxMirrorInvocation: Equatable {
    enum Action: Equatable {
        case mirror
        case list
        case attach(session: String)
        /// Create `session` if it does not exist, in `cwd` or the shell's folder, then mirror it,
        /// like `tmux new -A -s <session>`.
        case new(session: String, cwd: String?)
        /// Detach a mirror and keep its session running: `session`, or with nil the mirror
        /// workspace the command was typed in.
        case detach(session: String?)
    }

    let action: Action
    let server: TmuxServerSocketResolver.Request
    let workspaceName: String?
    let focus: Bool?
    let newWindow: Bool

    /// Subcommands that belong to `cmux local-tmux`, which runs a private, persistent server.
    /// Typing one here is a likely mix-up between the two commands, so it gets a pointer.
    static let localTmuxSubcommands: Set<String> = [
        "create", "open", "status", "info", "close", "kill", "delete", "cleanup", "prune",
    ]

    /// The help text. Its first line names `cmux local-tmux`, as `local-tmux`'s names this command.
    static var usage: String {
        String(localized: "cli.tmuxMirror.help", defaultValue: """
            Usage: cmux tmux-mirror [--socket-name <name> | --socket-path <path>] [--new-window] [--name <title>] [--focus | --no-focus]
                   cmux tmux-mirror list [--socket-name <name> | --socket-path <path>]
                   cmux tmux-mirror attach <session> [options]
                   cmux tmux-mirror new <session> [--cwd <path>] [options]   (also: start)
                   cmux tmux-mirror detach [<session>]

            Mirror an existing tmux server on this Mac without SSH (cmux local-tmux runs a private, persistent server).
            Each session becomes a workspace, each window a tab, and each multi-pane window a native split.

            By default it mirrors the server `tmux ls` would show in this shell: the current pane's
            server inside tmux, otherwise the one chosen by TMUX_TMPDIR. When no server is running, it starts one with a session in the current directory.

            new creates the session if it does not exist, in the current directory or --cwd, then mirrors it;
            if it exists, new mirrors it, like tmux new -A. detach closes a mirror and keeps its session running;
            with no session it detaches the mirror workspace it is typed in.

            Flags:
              --socket-name <name>  The server tmux -L <name> would use
              --socket-path <path>  The server tmux -S <path> would use
              --new-window          Open the mirror in a new window
              --name <title>        Workspace title
              --focus, --no-focus   Override the default focus behavior
              --cwd <path>          Folder for the session new creates
            """)
    }

    static func parse(_ commandArgs: [String]) throws -> TmuxMirrorInvocation {
        var action: Action?
        var sessionArgument: String?
        var server = TmuxServerSocketResolver.Request.callerDefault
        var workspaceName: String?
        var focus: Bool?
        var newWindow = false
        var cwd: String?

        func value(after index: Int, for flag: String) throws -> String {
            guard index + 1 < commandArgs.count, !commandArgs[index + 1].hasPrefix("-") else {
                throw CLIError(message: String(
                    format: String(
                        localized: "cli.tmuxMirror.error.flagRequiresValue",
                        defaultValue: "tmux-mirror: %@ requires a value"
                    ),
                    flag
                ))
            }
            return commandArgs[index + 1]
        }

        var index = 0
        while index < commandArgs.count {
            let arg = commandArgs[index]
            switch arg {
            case "--socket-name", "--socket-path":
                guard server == .callerDefault else {
                    throw CLIError(message: String(
                        localized: "cli.tmuxMirror.error.oneServer",
                        defaultValue: "tmux-mirror: pass --socket-name or --socket-path, not both"
                    ))
                }
                let raw = try value(after: index, for: arg)
                server = arg == "--socket-name" ? .socketName(raw) : .socketPath(raw)
                index += 2
            case "--name":
                workspaceName = try value(after: index, for: arg)
                index += 2
            case "--focus":
                focus = true
                index += 1
            case "--no-focus":
                focus = false
                index += 1
            case "--new-window":
                newWindow = true
                index += 1
            case "--cwd":
                cwd = try value(after: index, for: arg)
                index += 2
            case "-h", "--help", "help":
                throw CLIError(message: usage)
            default:
                if arg.hasPrefix("-") {
                    throw CLIError(message: String(
                        format: String(
                            localized: "cli.tmuxMirror.error.unknownFlag",
                            defaultValue: "tmux-mirror: unknown option %@"
                        ),
                        arg
                    ))
                }
                if action == nil, sessionArgument == nil {
                    switch arg.lowercased() {
                    case "list", "ls":
                        action = .list
                    case "attach":
                        action = .attach(session: "")
                    case "new", "start":
                        action = .new(session: "", cwd: nil)
                    case "detach":
                        action = .detach(session: nil)
                    case let name where localTmuxSubcommands.contains(name):
                        throw CLIError(message: String(
                            format: String(
                                localized: "cli.tmuxMirror.error.localTmuxSubcommand",
                                defaultValue: "tmux-mirror: '%@' is a cmux local-tmux command; run cmux local-tmux %@"
                            ),
                            arg, arg
                        ))
                    default:
                        throw CLIError(message: String(
                            format: String(
                                localized: "cli.tmuxMirror.error.unknownSubcommand",
                                defaultValue: "tmux-mirror: unknown subcommand '%@'; use list, attach <session>, new <session> or detach"
                            ),
                            arg
                        ))
                    }
                } else if sessionArgument == nil, action.map(Self.takesSessionArgument) == true {
                    sessionArgument = arg
                } else {
                    throw CLIError(message: String(
                        format: String(
                            localized: "cli.tmuxMirror.error.extraArgument",
                            defaultValue: "tmux-mirror: unexpected argument '%@'"
                        ),
                        arg
                    ))
                }
                index += 1
            }
        }

        if cwd != nil, !Self.isNew(action) {
            throw CLIError(message: String(
                localized: "cli.tmuxMirror.error.cwdNeedsNew",
                defaultValue: "tmux-mirror: --cwd only applies to new <session>"
            ))
        }

        let resolved: Action
        switch action {
        case nil, .mirror:
            resolved = .mirror
        case .list:
            guard workspaceName == nil, !newWindow, focus == nil else {
                throw CLIError(message: String(
                    localized: "cli.tmuxMirror.error.listOptions",
                    defaultValue: "tmux-mirror list only accepts --socket-name or --socket-path"
                ))
            }
            resolved = .list
        case .attach:
            guard let session = sessionArgument?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !session.isEmpty else {
                throw CLIError(message: String(
                    localized: "cli.tmuxMirror.error.attachRequiresSession",
                    defaultValue: "tmux-mirror attach requires a session name"
                ))
            }
            resolved = .attach(session: session)
        case .new:
            let session = try Self.newSessionName(sessionArgument)
            resolved = .new(session: session, cwd: cwd)
        case .detach:
            guard workspaceName == nil, !newWindow, focus == nil else {
                throw CLIError(message: String(
                    localized: "cli.tmuxMirror.error.detachOptions",
                    defaultValue: "tmux-mirror detach only accepts a session and --socket-name or --socket-path"
                ))
            }
            let session = sessionArgument?.trimmingCharacters(in: .whitespacesAndNewlines)
            resolved = .detach(session: session?.isEmpty == false ? session : nil)
        }
        return TmuxMirrorInvocation(
            action: resolved,
            server: server,
            workspaceName: workspaceName,
            focus: focus,
            newWindow: newWindow
        )
    }

    /// Whether `action` takes a session name as its next word.
    private static func takesSessionArgument(_ action: Action) -> Bool {
        switch action {
        case .attach, .new, .detach: return true
        case .mirror, .list: return false
        }
    }

    private static func isNew(_ action: Action?) -> Bool {
        if case .new = action { return true }
        return false
    }

    /// The name `new` creates, refused when tmux would store a different one: tmux turns `.` and
    /// `:` into `_`, so the mirror would then name a session that does not exist.
    private static func newSessionName(_ raw: String?) throws -> String {
        guard let name = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            throw CLIError(message: String(
                localized: "cli.tmuxMirror.error.newRequiresSession",
                defaultValue: "tmux-mirror new requires a session name"
            ))
        }
        // A leading `$` reads as a session id (`$3`) in every tmux target, so tmux could create
        // such a session but never name it again.
        guard !name.contains("."), !name.contains(":"), !name.hasPrefix("$") else {
            throw CLIError(message: String(
                format: String(
                    localized: "cli.tmuxMirror.error.invalidSessionName",
                    defaultValue: "tmux-mirror: tmux session names cannot contain '.' or ':' or start with '$' (got '%@')"
                ),
                name
            ))
        }
        // tmux prints every byte outside printable ASCII as `_` to a client that is not
        // flagged UTF-8, so a session named that way can be created but not found again by the
        // mirror. Refused until the lookup handles it (review F50).
        guard name.unicodeScalars.allSatisfy({ (0x20...0x7e).contains($0.value) }) else {
            throw CLIError(message: String(
                localized: "cli.tmuxMirror.error.nonASCIISessionName",
                defaultValue: "tmux-mirror: new accepts session names in printable ASCII only, for now"
            ))
        }
        return name
    }
}
