import Foundation

/// The POSIX shell script that sends one remote file over a mirror's connection.
///
/// ssh runs only `exec sh -s` through the remote login shell, and this script
/// reaches `sh` on standard input. The login shell (fish, zsh, bash or csh) never
/// sees a path, so no path needs quoting for it; `sh` gets each path single-quoted.
///
/// The script tries each candidate in order. The first that exists decides the
/// outcome: a regular, readable file no larger than the limit is written to
/// standard output, and anything else exits with a status naming why. It never
/// opens a pipe or a device (the regular-file check comes first), and it reads at
/// most the limit plus one byte, so a file that grows while it is read is caught.
struct RemoteTmuxMirrorFileFetchScript {
    /// Exit statuses the script uses. ssh itself exits with 255.
    enum Status: Int32 {
        case sent = 0
        case notFound = 3
        case notRegularFile = 4
        case unreadable = 5
        case tooLarge = 6
    }

    /// The prefix of the standard-error line naming the candidate found (its index).
    static let indexMarker = "cmux-remote-file-index "
    /// The prefix of the standard-error line giving its size in bytes.
    static let sizeMarker = "cmux-remote-file-size "

    /// The remote command ssh runs through the login shell.
    static let remoteCommand = "exec sh -s"

    /// The script that prints the remote user's home folder.
    static let homeText = "printf '%s' \"$HOME\"\n"

    let candidates: [String]
    let byteLimit: Int64

    var text: String {
        let words = candidates.map(Self.singleQuoted).joined(separator: " ")
        return """
            LC_ALL=C; export LC_ALL
            limit=\(byteLimit)
            i=0
            for p in \(words); do
              if [ -e "$p" ]; then
                printf '\(Self.indexMarker)%s\\n' "$i" >&2
                [ -f "$p" ] || exit \(Status.notRegularFile.rawValue)
                [ -r "$p" ] || exit \(Status.unreadable.rawValue)
                size=$(wc -c < "$p") || exit \(Status.unreadable.rawValue)
                size=$((size + 0))
                printf '\(Self.sizeMarker)%s\\n' "$size" >&2
                [ "$size" -le "$limit" ] || exit \(Status.tooLarge.rawValue)
                exec head -c $((limit + 1)) < "$p"
              fi
              i=$((i + 1))
            done
            exit \(Status.notFound.rawValue)

            """
    }

    /// What the script reported on standard error: the index of the candidate it
    /// found and that file's size, each when it got that far.
    static func report(fromStandardError text: String) -> (index: Int?, size: Int64?) {
        var index: Int?
        var size: Int64?
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix(indexMarker) {
                index = Int(line.dropFirst(indexMarker.count))
            } else if line.hasPrefix(sizeMarker) {
                size = Int64(line.dropFirst(sizeMarker.count))
            }
        }
        return (index, size)
    }

    /// Standard error without the script's own lines, for an ssh error message.
    static func diagnostic(fromStandardError text: String) -> String {
        text.split(whereSeparator: \.isNewline)
            .filter { !$0.hasPrefix(indexMarker) && !$0.hasPrefix(sizeMarker) }
            .joined(separator: " ")
    }

    /// POSIX single quoting: everything inside is literal, and a quote is closed,
    /// escaped and reopened.
    static func singleQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
