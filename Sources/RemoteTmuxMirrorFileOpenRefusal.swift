import Foundation

/// Why a file link clicked in an ssh or et tmux mirror pane was not opened.
///
/// The link names a file on the mirror's host, so it is fetched over the mirror's
/// connection. When that cannot be done, the click opens nothing, not even a file of
/// the same name on this Mac, and one of these reasons is shown in a notification.
enum RemoteTmuxMirrorFileOpenRefusal: Error, Equatable, LocalizedError {
    /// The mirror is connecting, reconnecting or has ended.
    case mirrorNotConnected(host: String)
    /// The link does not name a file on the mirror's host: a relative path in a pane
    /// whose directory tmux has not reported, or a `file://` URL for another host.
    case noRemotePath(host: String, link: String)
    case notFound(host: String, path: String)
    /// A folder, a pipe, a socket or a device.
    case notRegularFile(host: String, path: String)
    case unreadable(host: String, path: String)
    /// Larger than the limit for opening remote files. `byteCount` is the size the
    /// remote reported, or the bytes received when the file grew while it was read.
    case tooLarge(host: String, path: String, byteCount: Int64)
    /// The file holds a NUL byte near its start, so it is not text.
    case notText(host: String, path: String)
    /// No data arrived for the stall limit.
    case stalled(host: String, path: String)
    /// ssh failed; `detail` is its error output, cleaned for display.
    case failed(host: String, path: String, detail: String)
    /// The local folder for copies is a symbolic link or belongs to another user.
    case cacheUnavailable(path: String)

    static let byteLimit: Int64 = 5_000_000

    /// ``byteLimit`` as the person reads it in a message.
    static var limitDescription: String {
        ByteCountFormatter.string(fromByteCount: byteLimit, countStyle: .file)
    }

    var errorDescription: String? {
        switch self {
        case .mirrorNotConnected(let host):
            return String.localizedStringWithFormat(
                String(
                    localized: "remoteLink.error.mirrorNotConnected",
                    defaultValue: "The connection to %@ is down or reconnecting, so the file was not opened. Try again once it is back."
                ),
                host
            )
        case .noRemotePath(let host, let link):
            return String.localizedStringWithFormat(
                String(
                    localized: "remoteLink.error.noRemotePath",
                    defaultValue: "Couldn't tell which file on %1$@ “%2$@” names. Use a full path, or try again once the pane's folder is known."
                ),
                host, link
            )
        case .notFound(let host, let path):
            return String.localizedStringWithFormat(
                String(localized: "remoteLink.error.notFound", defaultValue: "“%2$@” does not exist on %1$@."),
                host, path
            )
        case .notRegularFile(let host, let path):
            return String.localizedStringWithFormat(
                String(
                    localized: "remoteLink.error.notRegularFile",
                    defaultValue: "“%2$@” on %1$@ is not a regular file, so it can't be opened."
                ),
                host, path
            )
        case .unreadable(let host, let path):
            return String.localizedStringWithFormat(
                String(
                    localized: "remoteLink.error.unreadable",
                    defaultValue: "“%2$@” on %1$@ can't be read. Check its permissions."
                ),
                host, path
            )
        case .tooLarge(let host, let path, let byteCount):
            return String.localizedStringWithFormat(
                String(
                    localized: "remoteLink.error.tooLarge",
                    defaultValue: "“%2$@” on %1$@ is %3$@, over the %4$@ limit for opening remote files."
                ),
                host, path,
                ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file),
                Self.limitDescription
            )
        case .notText(let host, let path):
            return String.localizedStringWithFormat(
                String(localized: "remoteLink.error.notText", defaultValue: "“%2$@” on %1$@ is not a text file."),
                host, path
            )
        case .stalled(let host, let path):
            return String.localizedStringWithFormat(
                String(
                    localized: "remoteLink.error.stalled",
                    defaultValue: "Opening “%2$@” from %1$@ stopped because no data arrived for 30 seconds."
                ),
                host, path
            )
        case .failed(let host, let path, let detail):
            return String.localizedStringWithFormat(
                String(
                    localized: "remoteLink.error.failed",
                    defaultValue: "Couldn't open “%2$@” from %1$@: %3$@"
                ),
                host, path, detail
            )
        case .cacheUnavailable(let path):
            return String.localizedStringWithFormat(
                String(
                    localized: "remoteLink.error.cacheUnavailable",
                    defaultValue: "Couldn't store the copy because the folder %@ is a symbolic link or belongs to another user."
                ),
                path
            )
        }
    }
}
