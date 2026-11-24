import Foundation

/// Where a viewer's file came from when it is a copy of a file on a remote host.
///
/// A viewer showing such a copy is read-only, shows ``bannerText(timeZone:locale:)``
/// above the document, and its Refresh button calls ``refresh`` (owner answers Q-L3
/// and Q-L5).
struct RemoteFileCopyOrigin {
    /// The remote as the person knows it, such as `petit`.
    let hostName: String
    let remotePath: String
    let fetchedAt: Date
    /// Fetches the file again into the same local copy.
    let refresh: @MainActor () -> Void

    /// "Copy of petit:/path, fetched 10:42".
    func bannerText(timeZone: TimeZone = .current, locale: Locale = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return String.localizedStringWithFormat(
            String(localized: "markdown.remoteCopy.banner", defaultValue: "Copy of %1$@:%2$@, fetched %3$@"),
            hostName, remotePath, formatter.string(from: fetchedAt)
        )
    }

    /// What the viewer says when someone tries to edit the copy.
    static func editNotice(hostName: String) -> String {
        String.localizedStringWithFormat(
            String(
                localized: "markdown.remoteCopy.editNotice",
                defaultValue: "This is a copy of a file on %@. Edit it there."
            ),
            hostName
        )
    }
}
