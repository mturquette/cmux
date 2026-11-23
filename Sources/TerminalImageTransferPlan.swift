import Foundation

enum TerminalImageTransferPlan: Equatable {
    case insertText(String)
    case insertTextSegments([String], interSegmentDelay: TimeInterval)
    case uploadFiles([URL], TerminalRemoteUploadTarget)
    case pasteCloudImages([URL])
    case reject
    /// The files cannot reach a remote pane, for the reason given. Nothing is
    /// typed; the reason is reported the way a failed upload is.
    case refuse(TerminalRemoteDropRefusal)
}
