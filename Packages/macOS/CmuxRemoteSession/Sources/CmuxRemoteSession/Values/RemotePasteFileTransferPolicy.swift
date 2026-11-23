public import Foundation

/// Owns the private remote directory and cleanup contract for pasted files.
public struct RemotePasteFileTransferPolicy: Equatable, Sendable {
    private static let remoteHomeMarker = "__CMUX_REMOTE_PASTE_HOME__"

    /// The maximum number of bytes retained in one session's paste directory.
    public let maximumByteCount: Int64

    /// The age after which an uploaded paste file is eligible for cleanup.
    public let maximumAge: TimeInterval

    /// The random directory identity for one remote session.
    public let sessionID: UUID

    /// Creates a policy for one remote session.
    public init(
        sessionID: UUID = UUID(),
        maximumByteCount: Int64 = 200 * 1024 * 1024,
        maximumAge: TimeInterval = 24 * 60 * 60
    ) {
        self.sessionID = sessionID
        self.maximumByteCount = max(1, maximumByteCount)
        self.maximumAge = max(60, maximumAge)
    }

    /// Returns the shell path used by SCP for an uploaded file.
    public func remotePath(for fileURL: URL, uuid: UUID = UUID()) -> String {
        "~/" + relativePath(for: fileURL, uuid: uuid)
    }

    /// Returns an absolute remote path for an uploaded file.
    ///
    /// - Parameters:
    ///   - fileURL: The local file whose extension should be preserved.
    ///   - homeDirectory: The absolute home directory reported by the remote
    ///     maintenance script.
    ///   - uuid: The file identity used in the generated name.
    /// - Returns: An absolute path below this policy's private session directory.
    public func remotePath(
        for fileURL: URL,
        homeDirectory: String,
        uuid: UUID = UUID()
    ) -> String {
        let normalizedHome = homeDirectory.hasSuffix("/") && homeDirectory != "/"
            ? String(homeDirectory.dropLast())
            : homeDirectory
        let relativePath = relativePath(for: fileURL, uuid: uuid)
        return normalizedHome == "/" ? "/" + relativePath : normalizedHome + "/" + relativePath
    }

    /// Extracts the absolute home directory emitted by ``maintenanceScript()``.
    ///
    /// Remote login startup files may write unrelated lines to standard output,
    /// so the parser only accepts the tagged line and ignores all other output.
    ///
    /// - Parameter output: Standard output captured from the maintenance SSH command.
    /// - Returns: An absolute home directory, or `nil` when the marker is absent
    ///   or malformed.
    public func remoteHomeDirectory(fromMaintenanceOutput output: String) -> String? {
        let prefix = Self.remoteHomeMarker
        for line in output.split(whereSeparator: \.isNewline).reversed() {
            guard line.hasPrefix(prefix) else { continue }
            let home = String(line.dropFirst(prefix.count))
            guard home.hasPrefix("/"),
                  !home.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else {
                continue
            }
            return home
        }
        return nil
    }

    /// Returns the relative path below this policy's private session directory.
    private func relativePath(for fileURL: URL, uuid: UUID) -> String {
        let suffix = sanitizedExtension(fileURL.pathExtension)
        let extensionSuffix = suffix.isEmpty ? "" : "." + suffix
        let fileName = "cmux-paste-" + uuid.uuidString.lowercased() + extensionSuffix
        return relativeDirectoryPath + "/" + fileName
    }

    /// Returns a shell script that creates the private directory and removes stale or oversized files.
    public func maintenanceScript() -> String {
        let directory = shellDirectoryExpression
        let ageMinutes = max(1, Int(maximumAge / 60))
        return [
            "set -eu",
            "dir=" + directory,
            "umask 077",
            "mkdir -p \"$dir\"",
            "chmod 700 \"$dir\"",
            "find \"$dir\" -type f -name 'cmux-paste-*' -mmin +" + String(ageMinutes) + " -delete",
            "total=0",
            "for file in \"$dir\"/cmux-paste-*; do",
            "  [ -f \"$file\" ] || continue",
            "  bytes=$(wc -c < \"$file\" 2>/dev/null || printf '0')",
            "  total=$((total + bytes))",
            "done",
            "while [ \"$total\" -gt " + String(maximumByteCount) + " ]; do",
            "  oldest=''",
            "  oldest_mtime=9223372036854775807",
            "  for file in \"$dir\"/cmux-paste-*; do",
            "    [ -f \"$file\" ] || continue",
            "    mtime=$(stat -c %Y \"$file\" 2>/dev/null || stat -f %m \"$file\" 2>/dev/null || printf '0')",
            "    if [ \"$mtime\" -lt \"$oldest_mtime\" ]; then",
            "      oldest=\"$file\"",
            "      oldest_mtime=\"$mtime\"",
            "    fi",
            "  done",
            "  [ -n \"$oldest\" ] || break",
            "  bytes=$(wc -c < \"$oldest\" 2>/dev/null || printf '0')",
            "  rm -f -- \"$oldest\"",
            "  total=$((total - bytes))",
            "done",
            "printf '\(Self.remoteHomeMarker)%s\\n' \"$HOME\"",
        ].joined(separator: "\n")
    }

    /// Returns a shell script that makes an uploaded item private after SCP
    /// creates it: a file gets mode `0600`, and a folder and everything in it
    /// lose group and other access.
    public func finalizeScript(for remotePath: String) -> String {
        guard let fileName = ownedFileName(from: remotePath) else {
            return "false"
        }
        let path = "\"$HOME/" + relativeDirectoryPath + "/" + String(fileName) + "\""
        // BSD chmod treats `--` after the mode as a filename. The generated
        // path is rooted at $HOME, so it cannot be mistaken for an option.
        return "if [ -d \(path) ] && [ ! -L \(path) ]; then chmod -R go-rwx \(path); "
            + "else chmod 600 \(path) && test -f \(path); fi"
    }

    /// Returns a shell script that removes only files owned by this policy.
    public func cleanupScript(for remotePaths: [String]) -> String {
        let fileNames = remotePaths.compactMap { remotePath -> String? in
            ownedFileName(from: remotePath).map(String.init)
        }
        guard fileNames.count == remotePaths.count, !fileNames.isEmpty else {
            return "true"
        }
        let paths = fileNames.map {
            "\"$HOME/" + relativeDirectoryPath + "/" + $0 + "\""
        }.joined(separator: " ")
        // Policy-owned names only, so a folder from a failed upload goes too.
        return "rm -rf -- " + paths
    }

    /// Returns a shell script that removes this session's paste files after relay teardown.
    public func teardownCleanupScript() -> String {
        let directory = shellDirectoryExpression
        return [
            "set -eu",
            "dir=" + directory,
            "if [ -d \"$dir\" ]; then",
            "  find \"$dir\" -type f -name 'cmux-paste-*' -delete",
            "  rmdir \"$dir\" 2>/dev/null || true",
            "fi",
        ].joined(separator: "\n")
    }

    // MARK: One folder per drop (Q-I3)

    /// The absolute folder that holds one drop's items, below this policy's
    /// private session folder.
    public func dropDirectoryPath(dropID: UUID, homeDirectory: String) -> String {
        let normalizedHome = homeDirectory.hasSuffix("/") && homeDirectory != "/"
            ? String(homeDirectory.dropLast())
            : homeDirectory
        let relative = relativeDirectoryPath + "/" + dropID.uuidString.lowercased()
        return normalizedHome == "/" ? "/" + relative : normalizedHome + "/" + relative
    }

    /// The names the dropped items get on the remote, in drop order: each
    /// item's own name, with control characters (a newline, say) replaced by
    /// `_` so the typed path stays one line, and a number added when two items
    /// in one drop share a name.
    public func remoteItemNames(for fileURLs: [URL]) -> [String] {
        var used: Set<String> = []
        return fileURLs.map { fileURL in
            let base = Self.sanitizedItemName(fileURL.lastPathComponent)
            var candidate = base
            var number = 2
            while used.contains(candidate) {
                candidate = Self.numbered(base, number)
                number += 1
            }
            used.insert(candidate)
            return candidate
        }
    }

    /// Returns a shell script that prepares the private session folder and
    /// creates one drop's folder in it.
    ///
    /// It refuses, with a reason on standard error, when the paste folder or
    /// the session folder is a symbolic link or belongs to another user, so
    /// nothing is ever written through them. Drops and older paste files past
    /// the age limit are removed. The size cap is applied when a drop is
    /// finalized, so the drop just uploaded is never the one removed.
    public func maintenanceScript(creatingDrop dropID: UUID) -> String {
        let ageMinutes = max(1, Int(maximumAge / 60))
        return [
            "set -eu",
            "umask 077",
            "base=\"$HOME/.cache/cmux/paste\"",
            "dir=" + shellDirectoryExpression,
            "mkdir -p \"$HOME/.cache/cmux\"",
            "for p in \"$base\" \"$dir\"; do",
            "  if [ -L \"$p\" ]; then",
            "    printf 'cmux: %s is a symbolic link, so nothing was written through it\\n' \"$p\" >&2; exit 1",
            "  fi",
            "  if [ -e \"$p\" ] && [ ! -O \"$p\" ]; then",
            "    printf 'cmux: %s belongs to another user, so nothing was written in it\\n' \"$p\" >&2; exit 1",
            "  fi",
            "  [ -d \"$p\" ] || mkdir \"$p\"",
            "done",
            "chmod 700 \"$dir\"",
            "find \"$dir\" -mindepth 1 -maxdepth 1 -mmin +" + String(ageMinutes) + " -exec rm -rf {} +",
            // A drop still marked as uploading, whose marker and contents have
            // not changed for an hour, was left by a copy that failed and whose
            // own cleanup never reached this host. A copy still running keeps
            // writing into its drop, and one that stops is stopped by cmux
            // within minutes, so neither is mistaken for it.
            "for marker in \"$dir\"/.*.uploading; do",
            "  [ -f \"$marker\" ] || continue",
            "  [ -n \"$(find \"$marker\" -mmin -" + String(Self.abandonedDropMinutes) + " 2>/dev/null)\" ] && continue",
            "  name=${marker##*/.}",
            "  drop=\"$dir/${name%.uploading}\"",
            "  [ -n \"$(find \"$drop\" -mmin -" + String(Self.abandonedDropMinutes) + " 2>/dev/null | head -n 1)\" ] && continue",
            "  rm -rf -- \"$drop\" \"$marker\"",
            "done",
            "mkdir -m 700 -- \"$dir/" + dropID.uuidString.lowercased() + "\"",
            // Marks the drop as uploading until it is finalized, so another
            // drop's size cap never removes it. The marker sits beside the
            // drop, so it can never collide with a dropped item's name.
            ": > " + dropMarkerShellPath(dropID),
            "printf '\(Self.remoteHomeMarker)%s\\n' \"$HOME\"",
        ].joined(separator: "\n")
    }

    /// Returns a shell script that makes a finished drop's folder and every
    /// item in it private, then applies the size cap: while the session folder
    /// is over ``maximumByteCount``, the oldest other drop is removed. The
    /// finished drop itself is never removed, even when it alone is over the cap.
    public func finalizeScript(forDrop dropID: UUID) -> String {
        let capKilobytes = (maximumByteCount + 1023) / 1024
        return [
            "set -eu",
            "dir=" + shellDirectoryExpression,
            "drop=" + dropShellPath(dropID),
            "chmod -R go-rwx \"$drop\"",
            "test -d \"$drop\"",
            "rm -f -- " + dropMarkerShellPath(dropID),
            // The drop's age now counts from when it finished, when its path
            // is typed, so the cap keeps it for the next few minutes.
            "touch \"$drop\"",
            "total=$(du -sk \"$dir\" | cut -f1)",
            "while [ \"$total\" -gt " + String(capKilobytes) + " ]; do",
            "  oldest=''",
            "  oldest_mtime=0",
            "  for entry in \"$dir\"/*; do",
            "    [ -e \"$entry\" ] || [ -L \"$entry\" ] || continue",
            "    [ \"$entry\" = \"$drop\" ] && continue",
            "    [ -e \"$dir/.$(basename \"$entry\").uploading\" ] && continue",
            "    [ -n \"$(find \"$entry\" -maxdepth 0 -mmin -" + String(Self.recentDropMinutes) + ")\" ] && continue",
            "    mtime=$(stat -c %Y \"$entry\" 2>/dev/null || stat -f %m \"$entry\" 2>/dev/null || printf '0')",
            "    if [ -z \"$oldest\" ] || [ \"$mtime\" -lt \"$oldest_mtime\" ]; then",
            "      oldest=\"$entry\"",
            "      oldest_mtime=\"$mtime\"",
            "    fi",
            "  done",
            "  [ -n \"$oldest\" ] || break",
            "  rm -rf -- \"$oldest\"",
            "  total=$(du -sk \"$dir\" | cut -f1)",
            "done",
        ].joined(separator: "\n")
    }

    /// Returns a shell script that removes whole drops, such as one whose
    /// upload failed or was cancelled part way.
    public func cleanupScript(forDrops dropIDs: [UUID]) -> String {
        guard !dropIDs.isEmpty else { return "true" }
        return "rm -rf -- " + dropIDs.map(dropShellPath).joined(separator: " ")
            + " " + dropIDs.map(dropMarkerShellPath).joined(separator: " ")
    }

    private func dropShellPath(_ dropID: UUID) -> String {
        "\"$HOME/" + relativeDirectoryPath + "/" + dropID.uuidString.lowercased() + "\""
    }

    /// The marker that says a drop is still uploading.
    private func dropMarkerShellPath(_ dropID: UUID) -> String {
        "\"$HOME/" + relativeDirectoryPath + "/." + dropID.uuidString.lowercased() + ".uploading\""
    }

    /// Drops that finished this recently are never removed by the size cap,
    /// since their paths may just have been typed.
    static let recentDropMinutes = 5

    /// A drop still marked as uploading, with nothing in it changed for this
    /// long, is treated as abandoned by a failed copy.
    static let abandonedDropMinutes = 60

    private static func sanitizedItemName(_ name: String) -> String {
        var result = ""
        for scalar in name.unicodeScalars {
            if scalar.value < 0x20 || scalar.value == 0x7f || scalar == "/" {
                result.unicodeScalars.append("_")
            } else {
                result.unicodeScalars.append(scalar)
            }
        }
        if result.isEmpty || result == "." || result == ".." { return "item" }
        return result
    }

    private static func numbered(_ name: String, _ number: Int) -> String {
        let ns = name as NSString
        let ext = ns.pathExtension
        guard !ext.isEmpty, ns.deletingPathExtension.isEmpty == false else {
            return "\(name) \(number)"
        }
        return "\(ns.deletingPathExtension) \(number).\(ext)"
    }

    private var relativeDirectoryPath: String {
        ".cache/cmux/paste/" + sessionID.uuidString.lowercased()
    }

    private var shellDirectoryExpression: String {
        "\"$HOME/" + relativeDirectoryPath + "\""
    }

    private func ownedFileName(from remotePath: String) -> Substring? {
        let directorySuffix = "/" + relativeDirectoryPath + "/"
        guard remotePath.hasPrefix("/") || remotePath.hasPrefix("~/"),
              let range = remotePath.range(of: directorySuffix, options: .backwards) else {
            return nil
        }
        let fileName = remotePath[range.upperBound...]
        guard !fileName.isEmpty,
              !fileName.contains("/"),
              fileName.hasPrefix("cmux-paste-") else {
            return nil
        }
        return fileName
    }

    private func sanitizedExtension(_ value: String) -> String {
        let lowered = value.lowercased()
        let scalars = lowered.unicodeScalars.prefix(16)
        var result = ""
        for scalar in scalars where
            (scalar.value >= 48 && scalar.value <= 57) ||
            (scalar.value >= 97 && scalar.value <= 122) {
            result.unicodeScalars.append(scalar)
        }
        return result
    }
}
