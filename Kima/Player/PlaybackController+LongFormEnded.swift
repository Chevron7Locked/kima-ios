import Foundation
import UIKit

// MARK: - Long-form ended handling (failures share the music recovery in +Recovery)
// What plays after an episode is `LongFormSession`'s to decide (+Next); the controller carries out what it says.

extension PlaybackController {

    // MARK: - Ended handlers (called from handleEnded() in +Queue.swift)

    /// Called when the current audiobook file finishes.
    func handleAudiobookFileEnded(autoplay: Bool = true) {
        guard let (advanced, session) = updateBook({ $0.advanceFile() }) else { return }
        // No file after the loaded one (or none loaded): the book is finished.
        guard let nextFile = advanced else {
            finishAudiobook(session: session)
            return
        }
        loadBookFile(nextFile, of: session, autoplay: autoplay, seekTo: { nil },
                     afterLoad: { [weak self] in self?.nowPlayingHook?() })
    }

    /// Called when the current podcast episode finishes: the session saves it finished and says what plays next
    /// (see `LongFormSession.episodeEnded`). Without a session (a seeded debug state) it pauses.
    func handlePodcastEpisodeEnded(autoplay: Bool = true) {
        guard case .podcastEpisode = playbackType else { return }
        guard let session = longFormSession else {
            pauseAtPodcastQueueEnd()
            return
        }
        // Keeps the app running in the background while it picks the next episode and starts loading it, since the
        // episode that kept it awake has ended.
        let background = UIApplication.shared.beginBackgroundTask(withName: "next episode")
        let chosen = session.episodeEnded(autoplay: autoplay)
        Task { @MainActor in
            defer { if background != .invalid { UIApplication.shared.endBackgroundTask(background) } }
            await chosen.value
        }
    }

    /// Do what the session asked.
    func carryOut(_ intent: LongFormIntent) {
        switch intent {
        case .playEpisode(let podcastId, let episode, let queue, let autoplay):
            advancePodcastEpisode(podcastId: podcastId, nextEpisode: episode, queue: queue, autoplay: autoplay)
        case .stop:
            pauseAtPodcastQueueEnd()
        }
    }

    /// Pause cleanly at the true end of the episode queue (last-episode state preserved).
    private func pauseAtPodcastQueueEnd() {
        engine.pause()
        nowPlayingHook?()
    }

    /// Shared continuous-play tail: switch playback to `nextEpisode` within `queue`.
    private func advancePodcastEpisode(podcastId: String, nextEpisode: Episode, queue: [Episode], autoplay: Bool) {
        enterLongFormItem(
            .podcastEpisode(podcastId: podcastId, episode: nextEpisode, queue: queue),
            meta: LongFormNowPlayingMeta(
                title: nextEpisode.title,
                artist: longFormNowPlayingMeta?.artist ?? "",
                // No Podcast object in scope here (only podcastId) — prefer the next episode's own
                // art; fall back to the just-finished episode's meta so the cover doesn't blank out
                // when neither episode carries per-episode art (it was resolved from the podcast's
                // cover at playPodcastEpisode(), so this carries that forward correctly).
                coverURL: longFormCoverURL(nextEpisode.imageUrl) ?? longFormNowPlayingMeta?.coverURL
            ),
            resumeAt: nextEpisode.progress?.currentTime ?? 0,
            autoplay: autoplay)
    }
}
