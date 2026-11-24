import CmuxTerminalCore
import Foundation

/// Opens a file named by a link in an ssh or et tmux mirror pane.
@MainActor
final class RemoteTmuxMirrorFileOpener {
    /// What presenting a fetched copy produced.
    enum Presentation {
        case markdown(MarkdownPanel)
        case other
        case failed
    }

    init(
        fetcher: any RemoteTmuxMirrorFileFetching,
        cacheDirectory: URL,
        defaults: UserDefaults,
        byteLimit: Int64 = RemoteTmuxMirrorFileOpenRefusal.byteLimit,
        cacheByteLimit: Int64 = 200 * 1024 * 1024,
        cacheMaximumAge: TimeInterval = 24 * 3600,
        now: @escaping () -> Date = Date.init,
        sourceLookup: @escaping @MainActor (Workspace, UUID) -> RemoteTmuxMirrorFileSource? = { workspace, surfaceID in
            workspace.remoteTmuxMirrorFileSource(surfaceID: surfaceID)
        },
        directoryLookup: @escaping @MainActor (Workspace, UUID) -> String? = { workspace, surfaceID in
            workspace.remoteTmuxMirrorPaneDirectory(surfaceID: surfaceID)
        },
        present: @escaping @MainActor (Workspace, UUID, String) -> Presentation = RemoteTmuxMirrorFileOpener.presentInCmux,
        report: @escaping @MainActor (Error, UUID) -> Void,
        requiresSelectedWorkspace: Bool = true
    ) {}

    @discardableResult
    func open(workspace: Workspace, surfaceID: UUID, tokens: [String]) -> Bool { false }

    func waitUntilIdle() async {}

    static func presentInCmux(workspace: Workspace, surfaceID: UUID, path: String) -> Presentation { .failed }
}
