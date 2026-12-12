import Foundation
@testable import Kima

extension PlaybackController {
    /// The track id the engine's current stream URL is for (nil: nothing loaded).
    var loadedTrackId: String? {
        let parts = scriptedEngine.loadedURL?.pathComponents ?? []
        guard let at = parts.firstIndex(of: "tracks"), parts.indices.contains(at + 1) else { return nil }
        return parts[at + 1]
    }
}
