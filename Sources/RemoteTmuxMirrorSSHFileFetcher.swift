import Foundation

/// Fetches a remote file over a tmux mirror's shared ssh connection.
struct RemoteTmuxMirrorSSHFileFetcher: RemoteTmuxMirrorFileFetching {
    let sshExecutable: String
    let stallLimit: TimeInterval
    let stepTimeout: TimeInterval

    init(sshExecutable: String = "/usr/bin/ssh", stallLimit: TimeInterval = 30, stepTimeout: TimeInterval = 30) {
        self.sshExecutable = sshExecutable
        self.stallLimit = stallLimit
        self.stepTimeout = stepTimeout
    }

    func homeDirectory(of source: RemoteTmuxMirrorFileSource) async throws -> String {
        throw RemoteTmuxMirrorFileOpenRefusal.failed(host: source.hostName, path: "~", detail: "")
    }

    func fetch(_ request: RemoteTmuxMirrorFileFetchRequest) async throws -> RemoteTmuxMirrorFetchedFile {
        throw RemoteTmuxMirrorFileOpenRefusal.failed(
            host: request.source.hostName, path: request.candidates.first ?? "", detail: ""
        )
    }
}
