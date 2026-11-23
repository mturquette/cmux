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

    /// Walks the folder depth first without following links. A folder that
    /// cannot be listed, or a file that cannot be read, refuses the drop.
    private func refusal(inFolder root: URL) -> TerminalRemoteDropRefusal? {
        let fileManager = FileManager.default
        let rootPath = root.path
        // Each folder carries its name below the drop, built from path
        // components: listed paths can spell the same folder differently
        // (`/var` and `/private/var`), so they are never compared as prefixes.
        var pending: [(url: URL, name: String)] = [(root, root.lastPathComponent)]
        while let entry = pending.popLast() {
            let folder = entry.url
            let name = entry.name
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
                } else if values?.isDirectory == true {
                    pending.append((child, childName))
                } else if values?.isRegularFile == true,
                          !fileManager.isReadableFile(atPath: child.path) {
                    return .unreadableItem(name: childName)
                }
            }
        }
        return nil
    }

    /// Whether the link at `linkPath` resolves to an existing item strictly
    /// inside the folder at `rootPath`, and, for a folder, one that does not
    /// contain the link itself (which would make the copy recurse forever).
    private func linkStaysInside(_ linkPath: String, rootPath: String) -> Bool {
        let fileManager = FileManager.default
        guard let destination = try? fileManager.destinationOfSymbolicLink(atPath: linkPath) else {
            return false
        }
        let linkDirectory = (linkPath as NSString).deletingLastPathComponent
        let absolute = destination.hasPrefix("/")
            ? destination
            : (linkDirectory as NSString).appendingPathComponent(destination)
        let targetPath = URL(fileURLWithPath: absolute)
            .standardizedFileURL.resolvingSymlinksInPath().path
        guard fileManager.fileExists(atPath: targetPath),
              targetPath.hasPrefix(rootPath + "/") else {
            return false
        }
        let resolvedLinkDirectory = URL(fileURLWithPath: linkDirectory)
            .standardizedFileURL.resolvingSymlinksInPath().path
        return resolvedLinkDirectory != targetPath
            && !resolvedLinkDirectory.hasPrefix(targetPath + "/")
    }

}
