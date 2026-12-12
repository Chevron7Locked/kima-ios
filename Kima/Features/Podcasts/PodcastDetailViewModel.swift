import Foundation
import Observation

// MARK: - PodcastDetailViewModel

@MainActor
@Observable
final class PodcastDetailViewModel {
    let id: String

    /// Loading, failure and the loaded content (subscribed or preview): the page-load module owns the phase.
    private let page: PageLoad<PodcastDetailContent>
    var phase: LoadPhase<PodcastDetailContent> { page.phase }
    /// The subscribed show once loaded; nil while loading, failed or in preview.
    var subscribedPodcast: Podcast? {
        if case .subscribed(let podcast)? = page.value { return podcast }
        return nil
    }
    /// "more like this": shows on the charts of this show's categories.
    private(set) var similar: [DiscoveryPodcast] = []
    private(set) var isSubscribing = false

    // MARK: - Paging state (GET /podcasts/:id returns the first page, 50 newest-first)

    /// Accumulated episodes, newest-first (server page order). Grows via loadNextPage().
    private(set) var allEpisodes: [Episode] = []
    /// The podcast id paging/progress calls use. == id for subscribed detail; switches to the
    /// resolved Kima id after subscribe-from-preview (iTunes id → Kima id redirect).
    private(set) var activeId: String
    /// Server-side total (detail.episodeTotal / page.total). Nil until first response.
    private(set) var episodeTotal: Int?
    /// True when all server episodes are accumulated (episodes >= total).
    private(set) var reachedEnd = false
    private var isLoadingPage = false

    /// Oldest-first accumulator, paged with the server's `order=oldest` so "oldest" starts at the
    /// first episode. Used while that sort is shown and the newest-first list is incomplete.
    private(set) var oldestEpisodes: [Episode] = []
    private var oldestReachedEnd = false
    private(set) var isLoadingOldestPage = false

    /// The episode list's sort, remembered per podcast.
    var episodeSort: PodcastEpisodeSort {
        didSet { UserDefaults.standard.set(episodeSort.rawValue, forKey: Self.sortKey(id)) }
    }

    init(id: String) {
        self.id = id
        self.activeId = id
        let raw = UserDefaults.standard.string(forKey: Self.sortKey(id))
        self.episodeSort = raw.flatMap(PodcastEpisodeSort.init(rawValue:)) ?? .newest
        let seeded: Podcast? = {
        #if DEBUG
            // UI-test hook (DebugPodcastSeed, "-kima-fake-podcast"): the seeded detail page renders from
            // local fixture JSON, no server call — the launch args point the client at a refused port, so
            // a page that fetched would hang or error. The page starts loaded as .subscribed, so the view's
            // loadIfNeeded (which loads only while loading or failed) skips the fetch and draws hero, action
            // bar, continue stack and episode list straight from the seed.
            if DebugPodcastSeed.isActive, id == DebugPodcastSeed.seedId,
               let seedData = DebugPodcastSeed.podcastJson.data(using: .utf8) {
                return try? JSONDecoder().decode(Podcast.self, from: seedData)
            }
        #endif
            return nil
        }()
        // The noun is web's: "couldn't refresh this podcast" (features/podcast/hooks/usePodcastActions.ts:111).
        page = PageLoad(noun: "this podcast",
                        failureMessage: { _ in "couldn't load podcast. check your connection." },
                        loaded: seeded.map { .subscribed($0) })
        if let seeded { seed(from: seeded) }
    }

    private static func sortKey(_ id: String) -> String { "kima.podcast.sort.\(id)" }

    // MARK: - Load (dual-mode)

    /// Try subscribed first (GET /podcasts/:id). Falls back to preview on any error.
    /// If the preview reports `isSubscribed`, transparently redirects to the subscribed view.
    func load(client: KimaAPIClient) async {
        // What the fetch steps found, for the landing below. Local to this call, so a superseded load's answer
        // cannot reach a newer load's; the steps return values and write no page state (see `PageLoad`).
        var landed: Landing?
        let outcome = await page.load({ [self] in
            let podcast = try await client.getPodcast(id: id)
            landed = .subscribed(podcast, id: id)
            return .subscribed(podcast)
        }, fallbacks: [{ [self] _ in { [self] in
            // A preview that redirects to the followed show lands subscribed, like a direct load.
            let (content, step) = try await previewContent(itunesId: id, client: client)
            landed = step
            return content
        } }])
        // Only the load that lands seeds the lists and starts the similar shows; a superseded one answers
        // `.superseded` and a failed one `.failed`. A subscribed page, direct or by redirect, then pages the
        // oldest-first list; a preview does not.
        guard outcome == .loaded, let landed else { return }
        switch landed {
        case .subscribed(let podcast, let podcastId):
            land(podcast, id: podcastId, client: client)
            await sortChanged(client: client)
        case .preview(let similarFor):
            if let similarFor { fetchPreviewSimilar(itunesId: similarFor, client: client) }
        }
    }

    /// What a load's fetch found, to write once the load lands: a subscribed show under its Kima id, or a preview
    /// (with the iTunes id whose similar shows to fetch; nil for a preview shown because its redirect failed).
    private enum Landing {
        case subscribed(Podcast, id: String)
        case preview(similarFor: String?)
    }

    /// The write half of a subscribed load, run right after the page shows it (no suspension in between, so the
    /// view never draws the page without its lists): the paging id, the seeded lists and the similar shows.
    private func land(_ podcast: Podcast, id: String, client: KimaAPIClient) {
        activeId = id
        seed(from: podcast)
        fetchSimilar(podcastId: id, client: client)
    }

    /// First load, or a retry after an error. A re-appearing screen keeps what it shows.
    func loadIfNeeded(client: KimaAPIClient) async {
        switch page.phase {
        case .loading, .failed: await load(client: client)
        case .loaded: return
        }
    }

    /// Seeds the accumulator from the detail response's first page (newest-first). loadNextPage()
    /// appends later pages at the tail.
    private func seed(from podcast: Podcast) {
        allEpisodes = podcast.episodes
        episodeTotal = podcast.episodeTotal ?? podcast.episodes.count
        reachedEnd = allEpisodes.count >= (podcast.episodeTotal ?? podcast.episodes.count)
        oldestEpisodes = []
        oldestReachedEnd = false
    }

    // MARK: - Paging

    /// Loads the next page in the shown sort (offset = accumulated count) and appends. Safe to call
    /// from .onAppear of the last visible row; serialized by isLoadingPage, stops at reachedEnd.
    func loadNextPage(client: KimaAPIClient) async {
        if usesOldestPages { return await loadNextOldestPage(client: client) }
        guard !reachedEnd, !isLoadingPage, subscribedPodcast != nil else { return }
        isLoadingPage = true
        defer { isLoadingPage = false }
        do {
            let page = try await client.getPodcastEpisodesPage(id: activeId, limit: 200, offset: allEpisodes.count)
            // Append-only, dedup by id: an episode published between page fetches shifts offsets
            // and yields a duplicate (server doc: "the reader sees a duplicate"); drop re-sends.
            let seen = Set(allEpisodes.map(\.id))
            let fresh = page.episodes.filter { !seen.contains($0.id) }
            allEpisodes.append(contentsOf: fresh)
            episodeTotal = page.total
            reachedEnd = allEpisodes.count >= page.total || page.episodes.isEmpty
        } catch {
            // Non-fatal: the list keeps what it has; the Load More button retries.
        }
    }

    /// Called by the view when an episode nears the end of the list is about to appear.
    func loadMoreIfNeeded(client: KimaAPIClient, currentEpisode: Episode) async {
        guard canLoadMore else { return }
        // Trigger on the 45th of 50 (and equivalent fractions) so a continuous-play session
        // never hits the end of the accumulated queue cold.
        let shown = usesOldestPages ? oldestEpisodes : allEpisodes
        let idx = shown.firstIndex(where: { $0.id == currentEpisode.id }) ?? 0
        if idx >= max(shown.count - 5, 0) {
            await loadNextPage(client: client)
        }
    }

    /// Oldest-first pages are needed only while the newest-first list is incomplete.
    private var usesOldestPages: Bool { episodeSort == .oldest && !reachedEnd }

    /// Called when the sort changes (and after a load): the first oldest-first page is fetched
    /// from the server instead of reversing the newest pages loaded so far.
    func sortChanged(client: KimaAPIClient) async {
        guard usesOldestPages, oldestEpisodes.isEmpty else { return }
        await loadNextOldestPage(client: client)
    }

    private func loadNextOldestPage(client: KimaAPIClient) async {
        guard !oldestReachedEnd, !isLoadingOldestPage, subscribedPodcast != nil else { return }
        isLoadingOldestPage = true
        defer { isLoadingOldestPage = false }
        do {
            let page = try await client.getPodcastEpisodesPage(
                id: activeId, limit: 200, offset: oldestEpisodes.count, oldestFirst: true)
            let seen = Set(oldestEpisodes.map(\.id))
            oldestEpisodes.append(contentsOf: page.episodes.filter { !seen.contains($0.id) })
            // A server without `order` support answers newest-first; sorting keeps the list oldest-first.
            oldestEpisodes.sort { ($0.publishedAt, $0.id) < ($1.publishedAt, $1.id) }
            episodeTotal = page.total
            oldestReachedEnd = oldestEpisodes.count >= page.total || page.episodes.isEmpty
        } catch {
            // Non-fatal: the list keeps what it has; the Load More button retries.
        }
    }

    /// The preview step: a show already followed under a Kima id redirects to its subscribed detail (a failed
    /// redirect shows the preview with the subscribe button). A failed preview fetch fails the page. Returns the
    /// content and what to write once it lands; it writes no page state.
    private func previewContent(itunesId: String, client: KimaAPIClient) async throws
        -> (PodcastDetailContent, Landing) {
        let preview = try await client.getPodcastPreview(itunesId: itunesId)
        guard preview.isSubscribed, let pid = preview.subscribedPodcastId else {
            return (.preview(preview), .preview(similarFor: itunesId))
        }
        // Transparent redirect: podcast was already subscribed under a Kima ID.
        do {
            let podcast = try await client.getPodcast(id: pid)
            return (.subscribed(podcast), .subscribed(podcast, id: pid))
        } catch {
            // Redirect failed; show preview with subscribe CTA.
            return (.preview(preview), .preview(similarFor: nil))
        }
    }

    private func fetchPreviewSimilar(itunesId: String, client: KimaAPIClient) {
        Task { [weak self] in
            guard let self else { return }
            do { similar = try await client.getPreviewSimilarPodcasts(itunesId: itunesId) } catch {}
        }
    }

    private func fetchSimilar(podcastId: String, client: KimaAPIClient) {
        Task { [weak self] in
            guard let self else { return }
            do { similar = try await client.getSimilarPodcasts(id: podcastId) } catch {}
        }
    }

    // MARK: - Pull-to-refresh

    /// GET /api/podcasts/:id/refresh (the server checks the feed for new episodes), then re-fetches detail and
    /// re-seeds the paging accumulators. `seed` resets allEpisodes, episodeTotal, reachedEnd and the oldest-first
    /// pages together, so accumulated pages are REPLACED — never appended to a stale list. A failed refresh keeps
    /// the page as it is and toasts "couldn't refresh this podcast" (web's copy). Preview mode is a no-op. The lists
    /// are replaced only by the refresh that lands: a load or refresh that superseded this one keeps its own.
    func refresh(client: KimaAPIClient, toast: ToastCenter) async {
        guard subscribedPodcast != nil else { return }
        let podcastId = activeId
        var refreshed: Podcast?
        let outcome = await page.load({
            _ = try await client.refreshPodcast(id: podcastId)
            let updated = try await client.getPodcast(id: podcastId)
            refreshed = updated
            return .subscribed(updated)
        }, toast: toast)
        guard outcome == .loaded, let refreshed else { return }
        seed(from: refreshed)
        await sortChanged(client: client)
    }

    // MARK: - Unsubscribe

    /// DELETE /api/podcasts/:id/unsubscribe.
    /// Throws on failure so the caller (view) can show a toast.
    func unsubscribe(client: KimaAPIClient) async throws {
        try await client.unsubscribePodcast(id: activeId)
    }

    // MARK: - Subscribe from preview

    /// POST /api/podcasts/subscribe with feedUrl + optional itunesId.
    /// Shows the subscribed detail in place of the preview on success.
    /// Returns the new Kima podcast ID for optional nav use.
    func subscribe(feedUrl: String, itunesId: String?, client: KimaAPIClient) async throws -> String? {
        isSubscribing = true
        defer { isSubscribing = false }
        let result = try await client.subscribePodcast(feedUrl: feedUrl, itunesId: itunesId)
        if let podcastId = result.podcast?.id {
            activeId = podcastId
            let podcast = try await client.getPodcast(id: podcastId)
            seed(from: podcast)
            // Replaces the preview on screen. A page that is not loaded has nothing to replace; subscribe is only
            // reachable from the loaded preview.
            page.edit { $0 = .subscribed(podcast) }
            fetchSimilar(podcastId: podcastId, client: client)
            await sortChanged(client: client)
            return podcastId
        }
        return nil
    }

    // MARK: - Episode actions

    /// Optimistically marks the episode complete, then POSTs progress; reverts on failure.
    /// Rollback splices only the touched episode back — restoring a whole pre-action
    /// snapshot would discard pages the paging accumulator loaded during the await.
    func markEpisodeComplete(episode: Episode, client: KimaAPIClient) async {
        let optimisticProgress = EpisodeProgress(currentTime: episode.duration, progress: 100.0, isFinished: true)
        await applyProgress(optimisticProgress, to: episode) { podcast in
            _ = try await client.saveEpisodeProgress(
                podcastId: podcast.id, episodeId: episode.id,
                currentTime: episode.duration, duration: episode.duration, isFinished: true
            )
        }
    }

    /// Optimistically clears progress, then DELETEs it server-side; reverts on failure.
    /// Rollback splices only the touched episode (see markEpisodeComplete's note).
    func deleteEpisodeProgress(episode: Episode, client: KimaAPIClient) async {
        await applyProgress(nil, to: episode) { podcast in
            try await client.deleteEpisodeProgress(podcastId: podcast.id, episodeId: episode.id)
        }
    }

    /// Shows `progress` on the episode at once, runs `save`, and puts the episode back if `save` throws.
    private func applyProgress(_ progress: EpisodeProgress?, to episode: Episode,
                               save: (Podcast) async throws -> Void) async {
        guard let podcast = subscribedPodcast else { return }
        let previous = (allEpisodes + oldestEpisodes).first { $0.id == episode.id }
        replaceEpisode(id: episode.id) { $0.withProgress(progress) }
        editSubscribed { $0.updatingEpisode(id: episode.id) { $0.withProgress(progress) } }
        do {
            try await save(podcast)
        } catch {
            if let previous {
                replaceEpisode(id: previous.id) { _ in previous }
                editSubscribed { $0.updatingEpisode(id: episode.id) { _ in previous } }
            }
        }
    }

    /// Changes the subscribed show in place; does nothing while the page shows anything else.
    private func editSubscribed(_ change: (Podcast) -> Podcast) {
        page.edit { content in
            if case .subscribed(let podcast) = content { content = .subscribed(change(podcast)) }
        }
    }

    /// Applies an episode change to both accumulators.
    private func replaceEpisode(id: String, _ change: (Episode) -> Episode) {
        allEpisodes = allEpisodes.map { $0.id == id ? change($0) : $0 }
        oldestEpisodes = oldestEpisodes.map { $0.id == id ? change($0) : $0 }
    }

    /// True once every episode of the shown sort is loaded.
    var allLoaded: Bool { usesOldestPages ? oldestReachedEnd : reachedEnd }

    /// "Load more" visibility: true while server episodes remain un-accumulated.
    var canLoadMore: Bool { !allLoaded && subscribedPodcast != nil }

}
