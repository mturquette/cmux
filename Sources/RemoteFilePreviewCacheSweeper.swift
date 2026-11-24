import Darwin
import Foundation

/// Keeps the folder of remote file copies within its age and size limits.
///
/// The rule matches the one for files dropped on a remote pane (owner answer Q-L2):
/// a copy older than `maximumAge` is removed, and then the oldest copies go until
/// the folder holds at most `byteLimit` bytes. Copies in `kept` are never removed,
/// and neither is anything that is not a regular file. Emptied folders are removed.
struct RemoteFilePreviewCacheSweeper {
    let directory: URL
    let maximumAge: TimeInterval
    let byteLimit: Int64
    let now: Date
    let fileManager: FileManager

    /// Whether `directory` is safe to write copies into: it does not exist yet, or
    /// it is a real folder (not a symbolic link) owned by this user.
    func folderIsSafe(_ folder: URL) -> Bool {
        var info = stat()
        guard lstat(folder.path, &info) == 0 else { return errno == ENOENT }
        return (info.st_mode & S_IFMT) == S_IFDIR && info.st_uid == getuid()
    }

    func sweep(keeping kept: Set<String>) {
        guard folderIsSafe(directory),
              let walker = fileManager.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey],
                options: []
              ) else { return }
        var copies: [(url: URL, modified: Date, size: Int64)] = []
        for case let url as URL in walker {
            guard let values = try? url.resourceValues(
                forKeys: [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
            ), values.isRegularFile == true else { continue }
            copies.append((url, values.contentModificationDate ?? now, Int64(values.fileSize ?? 0)))
        }
        var remaining: [(url: URL, modified: Date, size: Int64)] = []
        for copy in copies {
            if now.timeIntervalSince(copy.modified) > maximumAge, !kept.contains(copy.url.path) {
                remove(copy.url)
            } else {
                remaining.append(copy)
            }
        }
        var total = remaining.reduce(Int64(0)) { $0 + $1.size }
        for copy in remaining.sorted(by: { $0.modified < $1.modified }) where total > byteLimit {
            guard !kept.contains(copy.url.path) else { continue }
            remove(copy.url)
            total -= copy.size
        }
    }

    private func remove(_ url: URL) {
        // A copy is read-only; its folder is ours, so removing it needs no change.
        try? fileManager.removeItem(at: url)
        let folder = url.deletingLastPathComponent()
        if folder.path != directory.path,
           (try? fileManager.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try? fileManager.removeItem(at: folder)
        }
    }
}
