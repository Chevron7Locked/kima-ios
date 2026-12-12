import AVFoundation
import UIKit
import os

// MARK: - Long-form playback (audiobooks + podcasts)
// Progress saving (every 15 s while playing, and on pause, background and end) and what plays after an episode are
// `LongFormSession`'s. Failure recovery is the music rebuild-at-position path (+Recovery).

extension PlaybackController {

    // MARK: - Entry points
    // Each says what differs; `beginLongForm` (+LongFormSession) is the setup they share.

    /// Begin playing an audiobook, fetching tracks from the server when not embedded. Resumes from
    /// `audiobook.progress?.currentTime`; `resumeAt` overrides it when the caller already knows the position
    /// (e.g. CarPlay's Continue list), so a fetched `progress` that comes back nil can't restart the book at 0.
    func playAudiobook(_ audiobook: Audiobook, client: KimaAPIClient, resumeAt: Double? = nil) async {
        guard let session = await makeBookSession(audiobook: audiobook, client: client) else { return }
        beginLongForm(LongFormStart(
            playbackType: .audiobook(session),
            meta: LongFormNowPlayingMeta(title: audiobook.title, artist: audiobook.author,
                                         coverURL: longFormCoverURL(audiobook.coverUrl)),
            client: client,
            resumeAt: resumeAt ?? audiobook.progress?.currentTime ?? 0
        ))
    }

    /// Begin playing a podcast episode. `queue` is the full sorted episode list so
    /// auto-advance works at end-of-episode. Resumes from `episode.progress?.currentTime`.
    func playPodcastEpisode(
        _ episode: Episode,
        podcast: Podcast,
        queue episodeQueue: [Episode],
        client: KimaAPIClient
    ) {
        beginLongForm(LongFormStart(
            playbackType: .podcastEpisode(podcastId: podcast.id, episode: episode, queue: episodeQueue),
            meta: LongFormNowPlayingMeta(title: episode.title, artist: podcast.title,
                                         coverURL: longFormCoverURL(episode.imageUrl ?? podcast.coverUrl)),
            client: client,
            resumeAt: episode.progress?.currentTime ?? 0
        ))
    }

    // MARK: - Session teardown (called before switching content or back to music)

    /// Live-refresh the episode queue of an active `.podcastEpisode` session after the detail
    /// VM pages in more episodes. Auto-advance walks the queue snapshot captured at tap time;
    /// without this refresh continuous play silently stops at the first page boundary.
    /// No-op unless an episode of this podcast is currently active.
    func updatePodcastQueue(podcastId: String, episodes: [Episode]) {
        guard case .podcastEpisode(let pid, let current, _) = playbackType, pid == podcastId else { return }
        playbackType = .podcastEpisode(podcastId: pid, episode: current, queue: episodes)
    }

    /// End the long-form session (its timer, resign observer and client) and what hangs off playback: the station
    /// and the recovery budget. Called from `beginLongForm` and `PlaybackController.play(tracks:)`.
    func stopLongForm() {
        // Don't reset playbackType here — caller sets it immediately after.
        if let session = longFormSession {
            session.stop()   // no phantom saves after teardown
            longFormSaveTail = session.saveChain
        }
        longFormSession = nil
        endStation()
        recovery.refillBudget()   // new content starts with a full recovery budget
    }

    // MARK: - Speed control (§4.3)

    /// The speed the engine should run what is loaded at: the saved speed of its kind (music has none).
    var wantedSpeed: Float {
        switch playbackType {
        case .audiobook:      return audiobookSpeed
        case .podcastEpisode: return podcastSpeed
        case .track:          return 1
        }
    }

    /// Tell the engine the wanted speed after a change of the saved one. The engine applies it when it runs the
    /// player: now if it is playing or buffering, at its next play if not (ADR 0003). A load carries it itself.
    func applyWantedSpeed() {
        if engine.speed != wantedSpeed { engine.setSpeed(wantedSpeed) }
    }

    /// Set the playback rate for the current long-form type and persist in UserDefaults.
    /// Applies immediately when the engine is playing or buffering.
    func setLongFormSpeed(_ rate: Float) {
        switch playbackType {
        case .audiobook:
            audiobookSpeed = rate
            UserDefaults.standard.set(rate, forKey: "kima.speed.audiobook")
        case .podcastEpisode:
            podcastSpeed = rate
            UserDefaults.standard.set(rate, forKey: "kima.speed.podcast")
        case .track:
            return
        }
        // The speed is one of the lock screen's inputs (LockScreenFeed): CarPlay's rate button and the lock screen
        // reflect a speed change from the phone or from CarPlay without a push from here.
    }

    // MARK: - Cover art resolution

    /// Resolve a `coverUrl`/`imageUrl` string (relative library path, opaque hash id, or an
    /// absolute URL that `CoverArtURL` proxies) into a ready-to-use cover art URL. Mirrors the
    /// nil/empty guard `CoverArtImage.coverURL` uses so callers can pass an optional straight
    /// through (e.g. `episode.imageUrl ?? podcast.coverUrl`).
    func longFormCoverURL(_ coverId: String?, size: Int = 512) -> URL? {
        guard let coverId, !coverId.isEmpty else { return nil }
        return CoverArtURL.url(base: server, coverId: coverId, size: size)
    }

    // MARK: - File-aware seek (long-form override of engine.seek, called by PlaybackController.seek)

    /// Perform a seek to `seconds` (book-absolute for audiobooks, episode-absolute for podcasts).
    /// For audiobooks, crossing a file boundary triggers a file reload. Does NOT cancel the
    /// skip debounce (callers do that before invoking this).
    func performSeekInternal(to seconds: Double) {
        // Play reporting: a seek breaks the chain of deltas rather than producing
        // one enormous one.
        playMeter.breakChain()
        longFormSession?.seeked()   // seeking in a finished book or episode means listening again
        switch playbackType {
        case .audiobook:
            guard let (target, session) = updateBook({ $0.markLoaded(at: seconds) }) else { return }
            if target.isSameFile {
                movePlayhead(to: target.fileTime)
            } else {
                // Cross-file seek — reload the new file at its time.
                let engineNow = engine.snapshot
                let shouldAutoplay = engineNow.isPlaying || engineNow.status == .buffering
                loadBookFile(target.file, of: session, autoplay: shouldAutoplay, seekTo: { target.fileTime })
            }
        case .podcastEpisode:
            movePlayhead(to: seconds)
        case .track:
            movePlayhead(to: seconds)
            // Every user seek (scrubber or ±30 s) is where a rebuild of a failed track restarts,
            // the top included: the engine's 0 can't tell "skipped to the top" from "never played".
            notePlayhead()
        }
    }
}
