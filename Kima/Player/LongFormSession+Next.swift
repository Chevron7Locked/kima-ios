import Foundation

// MARK: - What plays after a podcast episode
// The next-episode lookup, its deadline and the fallbacks, behind `LongFormSession.episodeEnded`. The session says
// what to do through `LongFormIntent`; the controller does it.

/// What plays after a podcast episode, as the server answered.
enum PodcastNextAnswer: Sendable {
    /// The show's next episode this listener has not finished.
    case next(Episode)
    /// Nothing after it.
    case endOfShow
    /// No answer: offline or an error.
    case unknown

    var isUnknown: Bool {
        if case .unknown = self { return true }
        return false
    }
}

/// One ask of GET /podcasts/:podcastId/episodes/:episodeId/next.
@MainActor
final class PodcastNextLookup {
    let episodeId: String
    let task: Task<PodcastNextAnswer, Never>
    private let askedAt: Date
    /// The answer, once it has come.
    private(set) var answer: PodcastNextAnswer?

    init(podcastId: String, episodeId: String, client: KimaAPIClient, askedAt: Date) {
        self.episodeId = episodeId
        self.askedAt = askedAt
        task = Task {
            guard let answer = try? await client.getNextEpisode(podcastId: podcastId, episodeId: episodeId)
            else { return .unknown }
            guard let next = answer.episode?.asEpisode, next.id != episodeId else { return .endOfShow }
            return .next(next)
        }
        Task { [weak self, task] in
            let answer = await task.value
            self?.answer = answer
        }
    }

    /// The ask failed (offline, an error): worth asking again.
    var failed: Bool {
        if case .unknown? = answer { return true }
        return false
    }

    /// Asked in the last ten minutes. An older answer may be out of date: the listener can finish episodes on
    /// another device meanwhile.
    func isFresh(at now: Date) -> Bool { now.timeIntervalSince(askedAt) < 600 }
}

/// Resumes a continuation with the first answer given; later ones are dropped. Used only on the main actor.
private final class ResumeOnce: @unchecked Sendable {
    private var continuation: CheckedContinuation<PodcastNextAnswer?, Never>?
    init(_ continuation: CheckedContinuation<PodcastNextAnswer?, Never>) { self.continuation = continuation }
    func resume(_ answer: PodcastNextAnswer?) {
        continuation?.resume(returning: answer)
        continuation = nil
    }
}

extension LongFormSession {

    /// The server's answer for what plays after `episodeId`: the one already asked for it, or a new ask. Asked when
    /// an episode becomes ready, so its end (and the next stream's warm-up) has it without a round trip.
    /// A failed or old ask is asked again.
    func nextEpisodeLookup(podcastId: String, episodeId: String) -> Task<PodcastNextAnswer, Never> {
        let now = clock.now()
        if let lookup = nextLookup, lookup.episodeId == episodeId, lookup.isFresh(at: now), !lookup.failed {
            return lookup.task
        }
        let lookup = PodcastNextLookup(podcastId: podcastId, episodeId: episodeId, client: client, askedAt: now)
        nextLookup = lookup
        return lookup.task
    }

    /// The episode playing ended. Saves it finished, after any save already on its way (unless this is a sample,
    /// which marks nothing), then says what plays next: the show's next episode by release date that this listener
    /// has not finished, or nothing at the end of the show. The answer asked when the episode became ready is used
    /// when it is recent; otherwise it asks now. With no answer within `nextDeadline` (offline, an error, a slow
    /// server) it plays an older answer if there is one, else the next row of the list playback started from; a slow
    /// answer that lands soon after moves to the episode it names. After a sample nothing plays.
    /// The task finishes when the intent is given; a late-answer follow outlives it.
    func episodeEnded(autoplay: Bool) -> Task<Void, Never> {
        guard let now = reading(),
              case .podcastEpisode(let podcastId, let episode, let queue) = now.playbackType else { return Task {} }

        if policy.marksFinished {
            finishedItemId = episode.id
            let client = client
            enqueueSave(retrying: true) {
                try await client.saveEpisodeProgress(
                    podcastId: podcastId, episodeId: episode.id,
                    currentTime: episode.duration, duration: episode.duration, isFinished: true)
            }
        }
        guard policy.playsAfter else {
            onIntent(.stop)
            return Task {}
        }

        // The answer asked when the episode became ready, if any; the server's next episode does not depend on this
        // one being saved as finished, so nothing waits on the save.
        let early = nextLookup?.episodeId == episode.id ? nextLookup : nil
        nextLookup = nil
        let item = Item(podcastId: podcastId, episode: episode, queue: queue, epoch: now.loadEpoch, autoplay: autoplay)
        return Task { @MainActor [weak self] in await self?.chooseNext(after: item, early: early) }
    }

    /// The episode that ended, the list playback started from, and the load it ended on.
    private struct Item {
        let podcastId: String
        let episode: Episode
        let queue: [Episode]
        let epoch: Int
        let autoplay: Bool
    }

    private func chooseNext(after item: Item, early: PodcastNextLookup?) async {
        var answer: PodcastNextAnswer?
        // An ask still on its way when the deadline passes; its answer can still arrive.
        var pending: Task<PodcastNextAnswer, Never>?
        if let early, early.isFresh(at: clock.now()), !early.failed {
            answer = await race(early.task)
            if answer == nil { pending = early.task }   // too slow: no second wait
        }
        if pending == nil, answer == nil || answer?.isUnknown == true {
            let lookup = PodcastNextLookup(podcastId: item.podcastId, episodeId: item.episode.id, client: client,
                                           askedAt: clock.now())
            answer = await race(lookup.task)
            if answer == nil { pending = lookup.task }
            // No answer now: an older one, if it was an answer, beats the list.
            if answer == nil || answer?.isUnknown == true, let old = early?.answer, !old.isUnknown { answer = old }
        }
        // The user may have started something else while the answer loaded.
        guard isStillPlaying(item.episode.id, of: item.podcastId, epoch: item.epoch) else { return }
        switch answer ?? .unknown {
        case .unknown:
            // Offline, an error, or too slow: the next row of the list playback started from.
            await advanceFromQueue(item)
            if let pending { followLateAnswer(pending, item) }
        case .endOfShow:
            onIntent(.stop)
        case .next(let next):
            play(next, after: item)
        }
    }

    private func play(_ next: Episode, after item: Item, within queue: [Episode]? = nil) {
        let list = queue ?? item.queue
        let rest = list.contains { $0.id == next.id } ? list : list + [next]
        onIntent(.playEpisode(podcastId: item.podcastId, episode: next, queue: rest, autoplay: item.autoplay))
    }

    /// `lookup`'s answer, or nil when the deadline passes first.
    private func race(_ lookup: Task<PodcastNextAnswer, Never>) async -> PodcastNextAnswer? {
        await withCheckedContinuation { continuation in
            let once = ResumeOnce(continuation)
            let (clock, deadline) = (clock, nextDeadline)
            let timer = Task { @MainActor in
                do { try await clock.sleep(deadline) } catch { return }
                once.resume(nil)
            }
            Task { @MainActor in
                once.resume(await lookup.value)
                timer.cancel()
            }
        }
    }

    /// After a too-slow answer sent playback to the list's next row: when the answer lands within 20 seconds and
    /// names another episode, and that row is still loading or just started (same load, nothing else chosen), play
    /// the server's choice instead.
    private func followLateAnswer(_ lookup: Task<PodcastNextAnswer, Never>, _ item: Item) {
        guard let started = reading(), case .podcastEpisode(_, let fallback, let queue) = started.playbackType else { return }
        let startedAt = clock.now()
        Task { @MainActor [weak self] in
            guard case .next(let next) = await lookup.value, let self, next.id != fallback.id,
                  self.clock.now().timeIntervalSince(startedAt) < 20,
                  let now = self.reading(), now.loadEpoch == started.loadEpoch,
                  case .podcastEpisode(let pid, let current, _) = now.playbackType,
                  pid == item.podcastId, current.id == fallback.id else { return }
            self.play(next, after: item, within: queue)
        }
    }

    /// The finished episode is still the one in the player and the listener has not started it again (a seek
    /// clears `finishedItemId`).
    private func isStillPlaying(_ episodeId: String, of podcastId: String, epoch: Int) -> Bool {
        guard finishedItemId == episodeId, let now = reading(), now.loadEpoch == epoch,
              case .podcastEpisode(let pid, let current, _) = now.playbackType else { return false }
        return pid == podcastId && current.id == episodeId
    }

    /// The offline fallback: the next row of the list playback started from. When that list runs out and it runs
    /// newest-first (ISO-8601 strings compare lexicographically), fetch the next server page before pausing.
    private func advanceFromQueue(_ item: Item) async {
        let (queue, episode) = (item.queue, item.episode)
        if let idx = queue.firstIndex(where: { $0.id == episode.id }), queue.indices.contains(idx + 1) {
            play(queue[idx + 1], after: item)
            return
        }
        var page: EpisodePage?
        if queue.count >= 2, queue[0].publishedAt >= queue[1].publishedAt {
            page = try? await client.getPodcastEpisodesPage(id: item.podcastId, limit: 200, offset: queue.count)
        }
        guard isStillPlaying(episode.id, of: item.podcastId, epoch: item.epoch) else { return }
        let known = Set(queue.map(\.id))
        let grown = queue + (page?.episodes ?? []).filter { !known.contains($0.id) }
        guard let idx = grown.firstIndex(where: { $0.id == episode.id }), grown.indices.contains(idx + 1) else {
            onIntent(.stop)
            return
        }
        play(grown[idx + 1], after: item, within: grown)
    }
}
