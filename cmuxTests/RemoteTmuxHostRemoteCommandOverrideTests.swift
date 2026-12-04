import CmuxFoundation
import Foundation
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

/// Every ssh-tmux invocation supplies its own remote command (`true` for
/// interactive auth, `tmux -CC …` for the mirror, one-shot discovery
/// commands), so a host ssh_config `RemoteCommand` would abort them all with
/// OpenSSH's "Cannot execute command-line and remote command." (exit 255,
/// https://github.com/manaflow-ai/cmux/issues/7246) — the shared control
/// args must clear it with `-o RemoteCommand=none`.
@Suite struct RemoteTmuxHostRemoteCommandOverrideTests {
    @Test(arguments: [true, false])
    func controlArgsOverrideHostConfiguredRemoteCommand(batchMode: Bool) {
        let host = RemoteTmuxHost(destination: "user@host")
        let args = host.sshControlArguments(controlPersistSeconds: 180, batchMode: batchMode)
        #expect(consecutive(args, "-o", "RemoteCommand=none"))
    }

    @Test func controlModeArgumentsOverrideHostRemoteCommandAndKeepForcedTTY() {
        let host = RemoteTmuxHost(destination: "user@host")
        let args = host.controlModeArguments(sessionName: "work", mode: .attach)
        #expect(consecutive(args, "-o", "RemoteCommand=none"))
        // The remote `tmux attach` still needs its forced PTY.
        #expect(args.first == "-tt")
    }

    @Test func interactiveAuthInvocationOverridesHostConfiguredRemoteCommand() {
        let host = RemoteTmuxHost(destination: "user@host")
        #expect(consecutive(host.interactiveAuthInvocation(), "-o", "RemoteCommand=none"))
    }

    // MARK: - BACKLOG 6: the user's ssh keepalive settings

    /// R6: a host whose configuration was not read, or set no interval, gets today's options.
    @Test func anUnprobedHostKeepsTodaysKeepaliveOptions() {
        let args = RemoteTmuxHost(destination: "user@host").sshControlArguments(controlPersistSeconds: 180, batchMode: true)
        #expect(consecutive(args, "-o", "ServerAliveInterval=20"))
        #expect(consecutive(args, "-o", "ServerAliveCountMax=3"))
    }

    /// R5 and R9: a host whose configuration sets an interval gets no keepalive options from any
    /// argument builder, so the user's values apply to the shared connection.
    @Test func aHostWithConfiguredKeepalivesGetsNoKeepaliveOptions() {
        var host = RemoteTmuxHost(destination: "user@host", port: 2222, identityFile: "/k")
        host.keepaliveArguments = []
        for args in [
            host.sshControlArguments(controlPersistSeconds: 180, batchMode: true),
            host.controlModeArguments(sessionName: "work", mode: .attach),
            host.interactiveAuthInvocation(),
        ] {
            #expect(!args.contains { $0.hasPrefix("ServerAlive") }, "\(args)")
        }
    }

    /// The probe result is a cache, not part of the host's identity.
    @Test func theKeepaliveResultDoesNotChangeTheHostsIdentity() {
        let plain = RemoteTmuxHost(destination: "user@host")
        var probed = plain
        probed.keepaliveArguments = []
        #expect(plain == probed)
        #expect(plain.connectionHash == probed.connectionHash)
    }

    /// R8: the probe reads the configuration with the same port, identity file and destination.
    @Test func theProbeUsesTheSamePortIdentityAndDestination() {
        let host = RemoteTmuxHost(destination: "owner@petit", port: 2222, identityFile: "/Users/o/.ssh/id")
        #expect(host.keepaliveProbeArguments == ["-G", "-p", "2222", "-i", "/Users/o/.ssh/id", "--", "owner@petit"])
        #expect(RemoteTmuxHost(destination: "petit").keepaliveProbeArguments == ["-G", "--", "petit"])
    }

    /// True when `a` is immediately followed by `b` in `args` — i.e. an ssh
    /// `-o KEY=VALUE` pair is adjacent, as ssh requires.
    private func consecutive(_ args: [String], _ a: String, _ b: String) -> Bool {
        for i in args.indices.dropLast() where args[i] == a && args[i + 1] == b {
            return true
        }
        return false
    }
}
