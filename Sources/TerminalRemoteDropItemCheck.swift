import Foundation

/// Decides whether dropped items can be uploaded whole to a remote pane.
///
/// Two checks, split by cost. ``topLevelRefusal(for:)`` looks only at the
/// dropped items themselves and is cheap enough for the main actor, where the
/// drop is planned. ``folderRefusal(for:)`` walks every dropped folder and runs
/// with the upload, off the main actor, before anything reaches the remote.
struct TerminalRemoteDropItemCheck: Sendable {
    private var walkKeys: [URLResourceKey] { [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey] }

    init() {}

    /// The refusal for a drop whose items include one that is neither a file
    /// nor a folder, or that no longer exists; nil when every item is a file or
    /// a folder. A dropped symbolic link is judged by what it points to, as
    /// scp copies the target of a link named on its command line.
    func topLevelRefusal(for fileURLs: [URL]) -> TerminalRemoteDropRefusal? {
        for fileURL in fileURLs {
            let normalized = fileURL.standardizedFileURL
            let name = normalized.lastPathComponent
            guard normalized.isFileURL else { return .unsupportedItem(name: name) }
            let resolved = normalized.resolvingSymlinksInPath()
            guard let values = try? resolved.resourceValues(
                forKeys: [.isRegularFileKey, .isDirectoryKey]
            ), values.isRegularFile == true || values.isDirectory == true else {
                return .unsupportedItem(name: name)
            }
        }
        return nil
    }

    /// The refusal for a drop with a folder that cannot arrive whole: an item
    /// inside it cannot be read, or a symbolic link inside it points outside
    /// the folder or to nothing. Nil when every folder can be copied as it is.
    ///
    /// Links that stay inside the folder are accepted. Pipes, sockets and
    /// devices inside a folder are left for the copy to skip, as scp does.
    /// Dropped files are not checked here; scp reports its own errors for them.
    func folderRefusal(for fileURLs: [URL]) -> TerminalRemoteDropRefusal? {
        for fileURL in fileURLs {
            let root = fileURL.standardizedFileURL.resolvingSymlinksInPath()
            guard (try? root.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true else {
                continue
            }
            if let refusal = refusal(inFolder: root) { return refusal }
        }
        return nil
    }

    /// Walks the folder depth first. A folder that cannot be listed, or a file
    /// that cannot be read, refuses the drop. A link to a folder inside the
    /// drop is followed, as scp follows it, and a link that leads back to a
    /// folder already on the path being walked refuses the drop (a loop).
    private func refusal(inFolder root: URL) -> TerminalRemoteDropRefusal? {
        let fileManager = FileManager.default
        let rootPath = realPath(of: root)
        // Each folder carries its name below the drop, built from path
        // components: listed paths can spell the same folder differently
        // (`/var` and `/private/var`), so they are never compared as prefixes.
        // Each folder also carries the real paths of the folders above it.
        var pending: [(url: URL, name: String, above: Set<String>)] = [(root, root.lastPathComponent, [])]
        while let entry = pending.popLast() {
            let folder = entry.url
            let name = entry.name
            let path = entry.above.union([realPath(of: folder)])
            guard fileManager.isReadableFile(atPath: folder.path),
                  fileManager.isExecutableFile(atPath: folder.path),
                  let children = try? fileManager.contentsOfDirectory(
                      at: folder,
                      includingPropertiesForKeys: walkKeys,
                      options: []
                  ) else {
                return .unreadableItem(name: name)
            }
            for child in children {
                let values = try? child.resourceValues(forKeys: Set(walkKeys))
                let childName = name + "/" + child.lastPathComponent
                if values?.isSymbolicLink == true {
                    guard linkStaysInside(child.path, rootPath: rootPath) else {
                        return .linkLeavesFolder(name: childName)
                    }
                    let target = realPath(of: child)
                    var isFolder: ObjCBool = false
                    if fileManager.fileExists(atPath: target, isDirectory: &isFolder), isFolder.boolValue {
                        guard !path.contains(target) else { return .linkLoop(name: childName) }
                        // Walk the folder itself: listing through the link
                        // does not follow it.
                        pending.append((URL(fileURLWithPath: target, isDirectory: true), childName, path))
                    }
                } else if values?.isDirectory == true {
                    pending.append((child, childName, path))
                } else if values?.isRegularFile == true,
                          !fileManager.isReadableFile(atPath: child.path) {
                    return .unreadableItem(name: childName)
                }
            }
        }
        return nil
    }

    /// The path of `url` with every link resolved, spelled the same way for
    /// every route to the same folder.
    private func realPath(of url: URL) -> String {
        resolvedPath(url.path) ?? url.standardizedFileURL.path
    }

    /// `path` resolved by realpath(3): every link, `.` and `..` in the order
    /// the file system follows them, or nil when it leads to nothing.
    private func resolvedPath(_ path: String) -> String? {
        guard let resolved = realpath(path, nil) else { return nil }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Whether the link at `linkPath` resolves to an existing item strictly
    /// inside the folder at `rootPath`, and, for a folder, one that does not
    /// contain the link itself (which would make the copy recurse forever).
    private func linkStaysInside(_ linkPath: String, rootPath: String) -> Bool {
        guard let targetPath = resolvedPath(linkPath),
              targetPath.hasPrefix(rootPath + "/"),
              let linkDirectory = resolvedPath((linkPath as NSString).deletingLastPathComponent) else {
            return false
        }
        return linkDirectory != targetPath && !linkDirectory.hasPrefix(targetPath + "/")
    }

}
