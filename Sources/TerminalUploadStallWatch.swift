import Foundation

/// Decides when a copy has stalled: its progress has not changed for
/// `limit` seconds. A copy that keeps moving, however slowly and however
/// large, never stalls (R7).
struct TerminalUploadStallWatch {
    let limit: TimeInterval
    private var lastProgress: [Int64]?
    private var lastChange: TimeInterval

    /// - Parameters:
    ///   - limit: Seconds without progress after which the copy has stalled.
    ///   - start: The time the copy started, on the same clock as later samples.
    init(limit: TimeInterval, start: TimeInterval) {
        self.limit = limit
        self.lastChange = start
    }

    /// Records one progress sample taken at `now` and returns true when the
    /// copy has made no progress for `limit` seconds. A sample that cannot be
    /// read (nil) counts as no progress.
    mutating func hasStalled(progress: [Int64]?, at now: TimeInterval) -> Bool {
        if let progress, progress != lastProgress {
            lastProgress = progress
            lastChange = now
            return false
        }
        return now - lastChange >= limit
    }
}
