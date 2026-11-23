import Darwin
import Foundation

/// One sample of a copy process's progress.
struct TerminalUploadProgress: Equatable, Sendable {
    /// Each open regular file's descriptor number and read offset, in
    /// descriptor order.
    let offsets: [Int64]
    /// Whether every regular file the process has open is read to its end
    /// (false when it has none open). The copy is then waiting for data it
    /// already read to reach the remote.
    let everyFileReadToEnd: Bool
}

/// Reads how far a copy process has got through the files it has open.
///
/// scp reads each local file in its own process, so the read offsets of its
/// open regular files advance while bytes leave this Mac and stand still
/// while the link is stalled. Each file's size says when it has been read
/// to its end, which is when the copy waits for its last data to drain.
struct TerminalUploadProgressProbe: Sendable {
    let processIdentifier: pid_t

    init(processIdentifier: pid_t) {
        self.processIdentifier = processIdentifier
    }

    /// The read offsets of the process's open files, or nil when the process
    /// cannot be inspected (it has exited, for example).
    func progress() -> TerminalUploadProgress? {
        var descriptors = [proc_fdinfo](repeating: proc_fdinfo(), count: 256)
        let byteCount = descriptors.withUnsafeMutableBufferPointer { buffer in
            proc_pidinfo(
                processIdentifier,
                PROC_PIDLISTFDS,
                0,
                buffer.baseAddress,
                Int32(buffer.count * MemoryLayout<proc_fdinfo>.size)
            )
        }
        guard byteCount > 0 else { return nil }
        let count = min(descriptors.count, Int(byteCount) / MemoryLayout<proc_fdinfo>.size)
        var offsets: [Int64] = []
        var everyFileReadToEnd = true
        for descriptor in descriptors.prefix(count) where descriptor.proc_fdtype == PROX_FDTYPE_VNODE {
            var info = vnode_fdinfo()
            let size = proc_pidfdinfo(
                processIdentifier,
                descriptor.proc_fd,
                PROC_PIDFDVNODEINFO,
                &info,
                Int32(MemoryLayout<vnode_fdinfo>.size)
            )
            guard size == Int32(MemoryLayout<vnode_fdinfo>.size),
                  (UInt32(info.pvi.vi_stat.vst_mode) & UInt32(S_IFMT)) == UInt32(S_IFREG) else { continue }
            offsets.append(Int64(descriptor.proc_fd))
            offsets.append(info.pfi.fi_offset)
            if info.pfi.fi_offset < info.pvi.vi_stat.vst_size {
                everyFileReadToEnd = false
            }
        }
        // With no file open, scp is between files or still connecting, not
        // draining, so the strict stall limit applies.
        return TerminalUploadProgress(
            offsets: offsets,
            everyFileReadToEnd: everyFileReadToEnd && !offsets.isEmpty
        )
    }
}
