import Foundation

/// Fetches a file from the remote of a tmux mirror pane.
///
/// The production fetcher runs one ssh command over the mirror's shared connection
/// (``RemoteTmuxMirrorSSHFileFetcher``); tests use a fake.
protocol RemoteTmuxMirrorFileFetching: Sendable {
    /// The remote user's home folder, for links that start with `~`.
    func homeDirectory(of source: RemoteTmuxMirrorFileSource) async throws -> String

    /// Copies the first candidate that exists into `request.destination`.
    /// - Throws: ``RemoteTmuxMirrorFileOpenRefusal`` naming why the file could not
    ///   be fetched, or `CancellationError`.
    func fetch(_ request: RemoteTmuxMirrorFileFetchRequest) async throws -> RemoteTmuxMirrorFetchedFile
}

/// One fetch: which remote paths to try, in order, and where the copy goes.
struct RemoteTmuxMirrorFileFetchRequest: Sendable {
    let source: RemoteTmuxMirrorFileSource
    /// Absolute remote paths, tried in order; the first that exists is fetched.
    let candidates: [String]
    /// Files larger than this are refused; at most one byte more is ever read.
    let byteLimit: Int64
    /// A local file that does not exist yet.
    let destination: URL
}

/// The remote file a fetch copied.
struct RemoteTmuxMirrorFetchedFile: Equatable, Sendable {
    let remotePath: String
    let byteCount: Int64
}
