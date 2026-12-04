import Foundation

/// The keepalive options cmux passes to ssh for its tmux mirrors (BACKLOG 6).
///
/// cmux used to pass `ServerAliveInterval=20` and `ServerAliveCountMax=3` on every ssh command
/// line, which overrides whatever the user's `~/.ssh/config` says for the host. It now passes
/// them only when the user's configuration sets no interval.
///
/// `ssh -G <host>` prints the settings ssh would use, defaults included, so it cannot tell an
/// unset interval from one set to its default of 0. The rule is therefore: an interval other
/// than 0 means the user configured keepalives, and cmux passes neither option (the user's
/// count, or ssh's default count, then applies). An interval of 0, or no readable output, gets
/// cmux's defaults, exactly as before. A user who sets the interval to 0 on purpose gets cmux's
/// defaults too.
public enum SSHKeepaliveOptions {
    /// The interval cmux uses when the user sets none, in seconds.
    public static let defaultInterval = 20
    /// The count cmux uses when the user sets no interval.
    public static let defaultCount = 3

    /// cmux's own options, as an argv fragment.
    public static var defaultArguments: [String] {
        ["-o", "ServerAliveInterval=\(defaultInterval)", "-o", "ServerAliveCountMax=\(defaultCount)"]
    }

    /// Whether `ssh -G` output shows a keepalive interval the user configured (anything but 0).
    public static func userConfiguresInterval(sshConfigOutput: String) -> Bool {
        false // RED STUB: the output is not read yet (BACKLOG 6).
    }

    /// The keepalive options to pass: none when the user configured an interval, cmux's
    /// defaults otherwise, and cmux's defaults when the configuration could not be read (`nil`).
    public static func arguments(sshConfigOutput: String?) -> [String] {
        defaultArguments // RED STUB: always cmux's defaults (BACKLOG 6).
    }
}
