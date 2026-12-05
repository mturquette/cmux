import Foundation

extension CMUXCLI {
    /// Runs `cmux markdown …` through the pane-option request when the command runs in a pane
    /// of a tmux mirror (BACKLOG 9a step 3, Q-V1). Returns false, having done nothing, when the
    /// regular socket path should handle it: outside tmux, an explicit `--workspace` or
    /// `--window`, arguments that path rejects with its own message, or a tmux session no cmux
    /// mirror has attached to.
    func runTmuxMirrorMarkdownIfInMirrorPane(
        commandArgs: [String],
        jsonOutput: Bool,
        environment: [String: String]
    ) throws -> Bool {
        guard let pane = TmuxMirrorPane(environment: environment),
              let request = TmuxMirrorMarkdownRequest.parse(commandArgs),
              let tmuxPath = LocalTmuxExecutableResolver().resolve(environmentPath: environment["PATH"])
        else { return false }
        let runner = LocalTmuxProcessRunner(executablePath: tmuxPath, environment: environment)
        let client = TmuxMirrorPaneRequestClient(
            pane: pane,
            tmux: { arguments in
                guard let result = try? runner.run(arguments: ["-S", pane.socketPath] + arguments) else { return (1, "") }
                return (result.status, result.stdout)
            },
            waitFor: { channel, timeout in
                Self.waitForTmuxChannel(
                    tmuxPath: tmuxPath, socketPath: pane.socketPath, channel: channel,
                    environment: runner.environment, timeout: timeout
                )
            },
            makeID: { UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased() }
        )
        guard client.isMirrored() else { return false }
        for option in request.ignoredOptions {
            let notice = String(
                format: String(
                    localized: "cli.markdown.mirrorPane.optionIgnored",
                    defaultValue: "cmux: %@ is ignored in a tmux mirror pane; the file opens beside the window tabs."
                ),
                option
            )
            FileHandle.standardError.write(Data((notice + "\n").utf8))
        }
        let absolutePath = resolvePath(request.path)
        switch client.send(request, absolutePath: absolutePath) {
        case let .answered(true, message):
            if jsonOutput {
                print(jsonString(["ok": true, "message": message, "path": absolutePath]))
            } else {
                print("OK \(message)")
            }
        case let .answered(false, message):
            throw CLIError(message: message)
        case .noAnswer:
            // The 10 is `TmuxMirrorPaneRequestClient.replyTimeout`; the text names it as a fixed
            // value, so the catalog needs no plural forms.
            throw CLIError(message: String(
                localized: "cli.markdown.mirrorPane.noAnswer",
                defaultValue: "No cmux app is mirroring this pane (no answer within 10 seconds)."
            ))
        case .tooLong:
            throw CLIError(message: String(
                localized: "cli.markdown.mirrorPane.pathTooLong",
                defaultValue: "The path is too long for a request from a tmux mirror pane."
            ))
        }
        return true
    }

    /// Runs `tmux wait-for <channel>` and waits for it to exit, at most `timeout` seconds. tmux
    /// remembers a signal sent before the wait starts, so the order of the two does not matter.
    private static func waitForTmuxChannel(
        tmuxPath: String,
        socketPath: String,
        channel: String,
        environment: [String: String],
        timeout: TimeInterval
    ) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tmuxPath)
        process.arguments = ["-S", socketPath, "wait-for", channel]
        process.environment = environment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }
        do { try process.run() } catch { return false }
        if exited.wait(timeout: .now() + timeout) == .success {
            return process.terminationStatus == 0
        }
        process.terminate()
        exited.wait()
        return false
    }
}
