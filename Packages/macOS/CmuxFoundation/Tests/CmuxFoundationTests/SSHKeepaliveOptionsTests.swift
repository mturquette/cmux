import CmuxFoundation
import Testing

/// Respecting the user's ssh keepalive settings (BACKLOG 6; TRANSPORT-PLAN T2, T3, A2, A3).
@Suite struct SSHKeepaliveOptionsTests {
    private let today = ["-o", "ServerAliveInterval=20", "-o", "ServerAliveCountMax=3"]

    private func output(interval: String, count: String = "3") -> String {
        """
        user owner
        hostname petit.local
        port 22
        serveraliveinterval \(interval)
        serveralivecountmax \(count)
        controlmaster false
        """
    }

    /// R5: an interval the user set means cmux passes neither option.
    @Test func aConfiguredIntervalMeansNoKeepaliveOptions() {
        #expect(SSHKeepaliveOptions.userConfiguresInterval(sshConfigOutput: output(interval: "5", count: "2")))
        #expect(SSHKeepaliveOptions.arguments(sshConfigOutput: output(interval: "5", count: "2")) == [])
    }

    /// R6 and A3: an interval of 0 (unset, or set to 0) gets today's options.
    @Test func noIntervalKeepsTodaysOptions() {
        #expect(!SSHKeepaliveOptions.userConfiguresInterval(sshConfigOutput: output(interval: "0")))
        #expect(SSHKeepaliveOptions.arguments(sshConfigOutput: output(interval: "0")) == today)
    }

    /// R7 and A2: no output, empty output, garbage, or no interval line get today's options.
    @Test func unreadableConfigurationKeepsTodaysOptions() {
        for value: String? in [nil, "", "garbage\nmore garbage", "user owner\nport 22", "serveraliveinterval\n", "serveraliveinterval abc"] {
            #expect(SSHKeepaliveOptions.arguments(sshConfigOutput: value) == today, "\(String(describing: value))")
        }
    }

    /// Keys in any case, extra spaces and tabs, and CR line endings still parse.
    @Test func spellingVariationsParse() {
        for text in ["ServerAliveInterval 15", "SERVERALIVEINTERVAL   15", "serveraliveinterval\t15", "port 22\r\nserveraliveinterval 15\r\n"] {
            #expect(SSHKeepaliveOptions.userConfiguresInterval(sshConfigOutput: text), "\(text)")
        }
    }
}
