import Foundation

/// Why a file drop or file paste onto a remote pane was refused.
///
/// A remote pane's program runs on another machine, so a path on this Mac means
/// nothing to it. When the items cannot be uploaded whole, the drop is refused
/// with one of these reasons, shown through ``TerminalUploadFailureNotification``,
/// and nothing is typed into the pane.
enum TerminalRemoteDropRefusal: Error, Equatable, LocalizedError {
    /// A dropped item is neither a file nor a folder (a pipe, a socket or a
    /// device), or it no longer exists.
    case unsupportedItem(name: String)

    /// An item inside a dropped folder cannot be read, so the folder would
    /// arrive incomplete. `name` is the item's path relative to the drop.
    case unreadableItem(name: String)

    /// A symbolic link inside a dropped folder points outside that folder, or
    /// to nothing. Copying it would follow the link out of the folder.
    /// `name` is the link's path relative to the drop.
    case linkLeavesFolder(name: String)

    var errorDescription: String? {
        switch self {
        case .unsupportedItem(let name):
            return String.localizedStringWithFormat(
                String(
                    localized: "remoteFileDrop.error.unsupportedItem",
                    defaultValue: "Couldn't upload “%@”. Only files and folders can be uploaded to a remote pane, and this item is neither, or it no longer exists."
                ),
                name
            )
        case .unreadableItem(let name):
            return String.localizedStringWithFormat(
                String(
                    localized: "remoteFileDrop.error.unreadableItem",
                    defaultValue: "Couldn't upload the folder because “%@” can't be read. Check its permissions, then try again."
                ),
                name
            )
        case .linkLeavesFolder(let name):
            return String.localizedStringWithFormat(
                String(
                    localized: "remoteFileDrop.error.linkLeavesFolder",
                    defaultValue: "Couldn't upload the folder because “%@” is a symbolic link to something outside the folder, or to nothing."
                ),
                name
            )
        }
    }
}
