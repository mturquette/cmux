import Foundation

enum TerminalImageTransferTarget: Equatable {
    case local
    case remote(TerminalRemoteUploadTarget)
    /// A managed target never falls back to a local path, including offline mirrors.
    case cloud
    /// A remote pane whose remote cannot be reached now, such as a tmux mirror
    /// that is reconnecting. Files are refused with this reason, never typed.
    case remoteUnavailable(TerminalRemoteDropRefusal)
}
