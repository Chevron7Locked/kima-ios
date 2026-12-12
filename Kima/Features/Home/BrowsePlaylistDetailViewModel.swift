import Foundation
import Observation

/// View model for the Deezer browse playlist page: the loaded playlist and the page's one load.
@MainActor
@Observable
final class BrowsePlaylistDetailViewModel {

    private let page = PageLoad<BrowsePlaylistDetail>(noun: "playlist",
                                                      failureMessage: { _ in "couldn't load this playlist" })
    var phase: LoadPhase<BrowsePlaylistDetail> { page.phase }

    /// Loads or reloads the playlist. A reload that fails keeps the playlist on screen and says nothing (no `toast`).
    /// True when the fresh playlist landed.
    @discardableResult
    func load(id: String, using client: KimaAPIClient) async -> Bool {
        await page.load({ try await client.getBrowsePlaylist(id: id) }) == .loaded
    }
}
