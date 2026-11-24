import Foundation

/// Where a viewer's file came from when it is a copy of a file on a remote host.
struct RemoteFileCopyOrigin {
    let hostName: String
    let remotePath: String
    let fetchedAt: Date
    /// Fetches the file again into the same local copy.
    let refresh: @MainActor () -> Void

    func bannerText(timeZone: TimeZone = .current, locale: Locale = .current) -> String { "" }

    static func editNotice(hostName: String) -> String { "" }
}
