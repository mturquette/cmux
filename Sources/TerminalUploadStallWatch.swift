import Foundation

/// Decides when a copy has stalled: its progress has not changed for
/// `limit` seconds. A copy that keeps moving, however slowly and however
/// large, never stalls (R7).
///
/// Once the copy has read every file it has open to the end, its read
/// offsets stand still while the data it already read drains to the remote.
/// That quiet period gets the longer `drainLimit`, so a slow link is not
/// mistaken for a stalled one at the end of a file.
struct TerminalUploadStallWatch {
    let limit: TimeInterval
    let drainLimit: TimeInterval
    private var lastProgress: [Int64]?
    private var lastChange: TimeInterval

    /// - Parameters:
    ///   - limit: Seconds without progress after which the copy has stalled.
    ///   - drainLimit: Seconds without progress allowed while every open file
    ///     has been read to its end.
    ///   - start: The time the copy started, on the same clock as later samples.
    init(limit: TimeInterval, drainLimit: TimeInterval, start: TimeInterval) {
        self.limit = limit
        self.drainLimit = max(limit, drainLimit)
        self.lastChange = start
    }

    /// Records one progress sample taken at `now` and returns true when the
    /// copy has made no progress for its limit. A sample that cannot be read
    /// (nil) counts as no progress.
    mutating func hasStalled(progress: TerminalUploadProgress?, at now: TimeInterval) -> Bool {
        if let progress, progress.offsets != lastProgress {
            lastProgress = progress.offsets
            lastChange = now
            return false
        }
        let quietLimit = progress?.everyFileReadToEnd == true ? drainLimit : limit
        return now - lastChange >= quietLimit
    }
}
