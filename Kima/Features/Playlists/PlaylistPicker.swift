import Foundation
import Observation

// MARK: - Add-to-Playlist source

/// What the user asked to add to a playlist; `PlaylistPickerModel` resolves it to track IDs when the sheet appears.
/// `.tracks` are used directly; `.album` and `.artist` are fetched by id (every owned album's tracks for an artist).
/// `Identifiable` drives `.sheet(item:)` from `AppShellView`; `Equatable` comes from the stable `id`,
/// so `Track` itself need not be `Equatable`.
enum PlaylistAddSource: Equatable, Identifiable, Sendable {
    case tracks([Track])
    case album(id: String)
    case artist(id: String)

    var id: String {
        switch self {
        case .tracks(let tracks): return "tracks:" + tracks.map(\.id).joined(separator: ",")
        case .album(let id):      return "album:\(id)"
        case .artist(let id):     return "artist:\(id)"
        }
    }

    static func == (lhs: PlaylistAddSource, rhs: PlaylistAddSource) -> Bool {
        lhs.id == rhs.id
    }
}

// MARK: - PlaylistPickerModel

/// App-wide Add-to-Playlist flow, held on `AppEnvironment` as `env.playlistPicker` so any surface can call
/// `present(.tracks([track]))` without passing closures down the view tree. `AppShellView` observes `source`
/// and hosts the sheet; setting `source` to `nil` tears it down.
///
/// The model owns the whole flow behind the sheet: loading the playlist list, resolving `source` to track
/// ids (`KimaAPIClient.resolveTracks(for:)`, shared with every add-to-queue surface), sending the ids to
/// `POST /playlists/:id/items/batch` in order, create-then-add, the summary toast and the double-tap guard.
/// `PlaylistPickerSheet` renders this state and forwards taps. Presenting a different source starts a new
/// flow: a load still running for the old one writes nothing into it, and an add still running for it
/// finishes (its tracks and summary were fixed when it began) but does not close the new sheet. `isAdding`
/// is not reset by a new flow, so only one add runs at a time.
///
/// Observation: the flow state is stored properties of one `@Observable`, so a write re-fires every reader.
/// The readers are `PlaylistPickerSheet` (all of it) and `AppShellView`'s sheet binding (`source` only);
/// every other surface only calls `present`, so the re-fires are harmless.
@MainActor
@Observable
final class PlaylistPickerModel {
    /// Non-nil while the picker should be presented. Drives the app-level sheet.
    var source: PlaylistAddSource? {
        didSet { if oldValue != source { generation += 1 } }
    }

    /// Track ids resolved from `source`, in order. Filled by `load()`.
    private(set) var trackIds: [String] = []
    /// Albums of an artist source whose tracks couldn't be loaded (said in the add toast).
    private(set) var failedAlbums = 0
    private(set) var isResolving = true
    private(set) var resolveFailed = false

    private(set) var playlists: [PlaylistSummary] = []
    private(set) var isLoadingPlaylists = true
    private(set) var loadFailed = false

    /// True while an add or create is in flight; a second tap meanwhile does nothing.
    private(set) var isAdding = false

    /// The server's per-request cap on `POST /playlists/:id/items/batch`.
    private static let batchSize = 500

    private let client: KimaAPIClient
    /// Bumped each time `source` changes: work started for an earlier value compares it and drops its result.
    @ObservationIgnored private var generation = 0

    init(client: KimaAPIClient) {
        self.client = client
    }

    // MARK: Presenting

    /// Present the picker for the given source (replaces any in-flight selection). The same source
    /// again leaves the open flow as it is.
    func present(_ source: PlaylistAddSource) {
        guard self.source != source else { return }
        self.source = source
        trackIds = []
        failedAlbums = 0
        isResolving = true
        resolveFailed = false
        playlists = []
        isLoadingPlaylists = true
        loadFailed = false
    }

    /// Dismiss the picker and clear the pending selection.
    func dismiss() {
        source = nil
    }

    // MARK: Labels

    /// True while taps on the playlist list and "new playlist" do nothing.
    var isBusy: Bool { isResolving || isAdding }

    var countLabel: String {
        let n = trackIds.count
        return "\(n) \(n == 1 ? "track" : "tracks")"
    }

    /// The line over the playlist list.
    var statusLabel: String {
        if isResolving { return "preparing tracks…" }
        if resolveFailed { return "couldn't load tracks to add" }
        if trackIds.isEmpty { return "no tracks to add" }
        return "\(countLabel) selected"
    }

    // MARK: Load

    /// Loads the playlist list, then resolves the source (which may fan out for an artist).
    /// The list comes first so it shows as soon as it can.
    func load() async {
        guard let source else { return }
        let startedAt = generation
        await fetchPlaylists(startedAt)
        guard startedAt == generation else { return }

        let resolved = await client.resolveTracks(for: source)
        guard startedAt == generation else { return }
        if let resolved {
            failedAlbums = resolved.failedAlbums
            trackIds = resolved.tracks.map(\.id)
            resolveFailed = false
        } else {
            resolveFailed = true
        }
        isResolving = false
    }

    /// Fetches the playlist list again (the retry on the loading and error states).
    func reloadPlaylists() async {
        isLoadingPlaylists = true
        await fetchPlaylists(generation)
    }

    private func fetchPlaylists(_ startedAt: Int) async {
        let fetched = try? await client.getPlaylists()
        guard startedAt == generation else { return }
        if let fetched {
            playlists = fetched
            loadFailed = false
        } else {
            loadFailed = true
        }
        isLoadingPlaylists = false
    }

    // MARK: Add

    /// Adds the tracks to `playlist`, then toasts the summary and closes the sheet. A failure toasts
    /// and keeps the sheet open to retry or pick another playlist.
    func add(to playlist: PlaylistSummary, toast: ToastCenter) async {
        await run(failure: "couldn't add to \(playlist.name)", toast: toast) { (playlist.id, playlist.name) }
    }

    /// Creates a playlist named `name` (trimmed) and adds the tracks to it. A failure of either step says
    /// "couldn't create playlist" and keeps the sheet open; a playlist already created stays on the server.
    func createAndAdd(named name: String, toast: ToastCenter) async {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            toast.show("playlist name can't be empty", style: .error)
            return
        }
        await run(failure: "couldn't create playlist", toast: toast) {
            let created = try await self.client.createPlaylist(name: name)
            return (created.id, created.name)
        }
    }

    /// The add both entry points share: the double-tap guard, the batches, the summary and the close.
    /// The ids and the failed-album count are read before the first await, so a flow that replaces this
    /// one meanwhile cannot change what is sent or said. `present` leaves `isAdding` alone, so the guard
    /// holds until this add ends and the end below can clear it without clobbering a newer add.
    private func run(
        failure: String,
        toast: ToastCenter,
        playlist: () async throws -> (id: String, name: String)
    ) async {
        guard !isAdding else { return }
        guard !trackIds.isEmpty else {
            toast.show("no tracks to add", style: .error)
            return
        }
        let ids = trackIds
        let failedAlbums = failedAlbums
        let startedAt = generation
        isAdding = true
        do {
            let target = try await playlist()
            let totals = try await batchAdd(ids, to: target.id)
            isAdding = false
            let message = Self.summaryMessage(totals, name: target.name, failedAlbums: failedAlbums)
            toast.show(message, style: totals.added > 0 ? .success : .info)
            if startedAt == generation { dismiss() }
        } catch {
            isAdding = false
            toast.show(failure, style: .error)
        }
    }

    /// Sends `ids` in chunks of 500, in order, so a large album or artist keeps its order across
    /// chunk boundaries (order is only guaranteed within one request). A chunk that throws stops the
    /// loop; the chunks before it were sent and stay added.
    private func batchAdd(_ ids: [String], to playlistId: String) async throws -> BatchTotals {
        var totals = BatchTotals()
        for chunk in ids.chunked(into: Self.batchSize) {
            let result = try await client.addTracksToPlaylist(playlistId: playlistId, trackIds: chunk)
            totals.added += result.added
            totals.skippedExisting += result.skippedExisting
            totals.skippedInvalid += result.skippedInvalid
        }
        return totals
    }

    // MARK: Summary

    /// The three counts the batch endpoint answers with, summed over the chunks.
    private struct BatchTotals {
        var added = 0
        var skippedExisting = 0
        var skippedInvalid = 0
    }

    /// The post-add toast from the batch counts, e.g. "added 12 tracks to Chill" or
    /// "added 12 tracks to Chill (1 already there)", with the albums that failed to load appended.
    private static func summaryMessage(_ totals: BatchTotals, name: String, failedAlbums: Int) -> String {
        let noun = totals.added == 1 ? "track" : "tracks"
        var message = "added \(totals.added) \(noun) to \(name)"
        var skipped: [String] = []
        if totals.skippedExisting > 0 { skipped.append("\(totals.skippedExisting) already there") }
        if totals.skippedInvalid > 0 { skipped.append("\(totals.skippedInvalid) invalid") }
        if !skipped.isEmpty { message += " (\(skipped.joined(separator: ", ")))" }
        if failedAlbums > 0 { message += ". \(couldntLoadAlbumsText(failedAlbums))" }
        return message
    }
}
