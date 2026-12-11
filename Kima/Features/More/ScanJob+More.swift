import Foundation

extension ScanJob {
    /// The line under "sync library". An unreachable scan reads as the resting line: the row stops
    /// saying it is syncing, as web's button rests, while the job keeps asking.
    var syncRowDescription: String {
        switch state {
        case .idle, .unreachable: return "scan your music folder for new files"
        case .starting, .waitingToStart: return "starting the scan…"
        case .running(let progress):
            return progress > 0 ? "scanning — \(Int(min(progress, 100)))%" : "scanning…"
        case .completed: return "scan finished. new music is analysed in the background"
        case .failed: return "the library scan failed"
        case .startFailed: return "couldn't start the library scan"
        }
    }
}
