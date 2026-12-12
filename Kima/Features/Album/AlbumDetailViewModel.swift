import Foundation
import Observation

@MainActor
@Observable
final class AlbumDetailViewModel {

    /// The album page's content: the album with the track caches built once from it.
    ///
    /// `AlbumTrackListView` reads `combinedTracks`, `discSections` and the owned play queue on every body re-render.
    /// Building them with the album, in the fetch step, pays the cost once per load, not once per frame.
    struct AlbumPage: Sendable {
        let album: Album
        let sections: [DiscSection]
        let ownedQueue: [Track]

        init(_ album: Album) {
            self.album = album
            sections = AlbumDetailViewModel.discSections(from: AlbumDetailViewModel.combinedTracks(album: album))
            ownedQueue = album.tracksInOrder
        }
    }

    private let page = PageLoad<AlbumPage>(noun: "album")

    var phase: LoadPhase<AlbumPage> { page.phase }
    var cachedSections: [DiscSection] { page.value?.sections ?? [] }
    var cachedOwnedQueue: [Track] { page.value?.ownedQueue ?? [] }

    /// Clip player for missing/unowned tracks (separate from the main queue).
    let preview = ClipPreviewPlayer()

    // MARK: - Load (with discovery fallback)

    /// Loads the album from the library; an album that is not there falls back to the discovery album by
    /// release-group id. A reload (a revisit, a reload after an edit) keeps the album on screen until the fresh one
    /// lands, and a failed one says nothing.
    func load(id: String, using client: KimaAPIClient) async {
        await fetch(id: id, using: client, toast: nil)
    }

    /// Pull-to-refresh: the same load, and a failure with the album shown toasts "couldn't refresh album".
    func refresh(id: String, using client: KimaAPIClient, toast: ToastCenter) async {
        await fetch(id: id, using: client, toast: toast)
    }

    private func fetch(id: String, using client: KimaAPIClient, toast: ToastCenter?) async {
        await page.load(
            { AlbumPage(try await client.getAlbum(id: id)) },
            fallbacks: [{ _ in { AlbumPage(try await client.getAlbumDiscovery(rgMbid: id)) } }],
            toast: toast)
    }

    // MARK: - Ownership

    static func isOwned(_ album: Album) -> Bool { album.owned ?? false }

    // MARK: - Combined track list

    /// Merges owned tracks and missing tracks interleaved by disc/track number.
    /// Numbered missing tracks are merged in-order with owned; unnumbered appended at end.
    /// Missing tracks are returned as synthetic Track values (`isMissing = true`, `duration = 0`).
    nonisolated static func combinedTracks(album: Album) -> [Track] {
        let owned = album.tracksInOrder

        let allMissing = (album.missingTracks ?? [])
            .enumerated()
            .map { i, m -> Track in
                Track(
                    id: "missing-\(m.trackNumber.map(String.init) ?? "x")-\(i)-\(m.title)",
                    title: m.title,
                    duration: 0,
                    trackNo: m.trackNumber,
                    trackNumber: m.trackNumber,
                    isMissing: true,
                    previewUrl: m.previewUrl
                )
            }

        let numbered = allMissing
            .filter { ($0.trackNumber ?? $0.trackNo) != nil }
            .sorted(by: Track.albumOrder)
        let unnumbered = allMissing.filter { ($0.trackNumber ?? $0.trackNo) == nil }

        // Merge-sort: for each owned track, flush any numbered missing tracks that sort before it
        var merged: [Track] = []
        var mi = 0
        for t in owned {
            while mi < numbered.count, Track.albumOrder(numbered[mi], t) {
                merged.append(numbered[mi])
                mi += 1
            }
            merged.append(t)
        }
        while mi < numbered.count { merged.append(numbered[mi]); mi += 1 }
        return merged + unnumbered
    }

    // MARK: - Disc grouping (operates on the combined track list, already sorted)

    struct DiscSection: Identifiable {
        let id: Int            // 1-based disc number
        let subtitle: String?  // from discSubtitle of the first track that carries one
        let tracks: [Track]
    }

    nonisolated static func discSections(from tracks: [Track]) -> [DiscSection] {
        var byDisc: [Int: [Track]] = [:]
        for t in tracks { byDisc[t.discNumber ?? 1, default: []].append(t) }
        return byDisc.keys.sorted().compactMap { disc in
            guard let dt = byDisc[disc] else { return nil }
            return DiscSection(
                id: disc,
                subtitle: dt.first(where: { $0.discSubtitle != nil })?.discSubtitle,
                tracks: dt  // already in merge-sort order from combinedTracks
            )
        }
    }

    // MARK: - Add to Playlist

    /// Present the app-wide Add-to-Playlist picker for this album's already-loaded owned tracks,
    /// avoiding a refetch (the detail response includes `tracks`). The picker POSTs each track to
    /// the chosen (or newly-created) playlist.
    func addToPlaylist(_ album: Album, using picker: PlaylistPickerModel) {
        picker.present(.tracks(album.tracksInOrder))
    }

    // MARK: - Download

    /// POST /api/downloads — queue a Lidarr acquisition for an unowned album.
    ///
    /// Requires the album to have a release-group MBID (rgMbid) or mbid.
    /// On success/duplicate: shows an "Added to queue" toast (mirrors useDownloadActions).
    func downloadAlbum(_ album: Album, client: KimaAPIClient, toast: ToastCenter) async {
        await AlbumDownloadAction.run(album: album, artistName: album.artist?.name ?? "", client: client, toast: toast)
    }
}
