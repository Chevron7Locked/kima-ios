import AVFoundation
import Foundation
import os

#if DEBUG
// Same subsystem/category as the engine's KIMA_AUDIO probe so `log show` picks it up together.
private let recoveryLog = Logger(subsystem: "com.chevron7locked.kima", category: "engine")
#endif

// MARK: - Mid-stream recovery (music, audiobooks, podcasts)
// When a stream fails or stalls mid-session (often a paused, backgrounded item whose connection dropped), the
// controller builds the engine's situation, `PlaybackRecovery` answers with one decision, and `carryOut` does it:
// rebuild the item from a fresh stream URL at the position it stopped (queue and lock-screen widget kept), skip,
// or stop. The rebuild is bounded per position: past the budget, music skips or stops and long-form stops with
// its place kept.

extension PlaybackController {

    /// Id of what is loaded: the track, the audiobook or the episode.
    var nowPlayingItemId: String? {
        switch playbackType {
        case .track:                              return currentTrack?.id
        case .audiobook(let session):             return session.bookId
        case .podcastEpisode(_, let episode, _):  return episode.id
        }
    }

    /// The engine and the queue as the recovery module reads them.
    var recoverySituation: PlaybackRecovery.Situation {
        let content: PlaybackRecovery.Situation.Content
        switch playbackType {
        case .track:                    content = .track
        case .podcastEpisode:           content = .episode
        case .audiobook(let session):   content = .book(fileOffset: session.loadedFile?.startOffset ?? 0)
        }
        return PlaybackRecovery.Situation(
            content: content, itemId: nowPlayingItemId, neverReachedReady: !engine.currentLoadReachedReady,
            wasPlaying: engine.wasPlayingBeforeFailure, pendingSeek: engine.pendingSeek,
            currentTime: engine.currentTime, queueCount: queue.count, skipStep: order.step(.skip))
    }

    /// Where a rebuild restarts, in `loadCurrentItem` units: seconds into the track or episode,
    /// seconds into the whole audiobook. A load that failed before playing restarts where it was asked to.
    /// An audiobook's value reads the session's loaded file, which the loaders move before their
    /// async hop: a read deferred past a file change pairs the new file's offset with the old file's time.
    /// The situation also carries fields `resumePoint` ignores (queue count, play order's step); they are
    /// plain reads with no side effect, so the deferred read stays as late as its own inputs.
    var recoveryPoint: Double { recovery.resumePoint(recoverySituation) }

    /// The music playhead moved: where a failed track's rebuild restarts when the engine's time is lost.
    /// Reads the engine's time (a seek has already moved it). Long-form keeps its place in its session.
    func notePlayhead() {
        guard !playbackType.isLongForm else { return }
        recovery.notePlayhead(engine.currentTime)
    }

    // MARK: - Failure entry points

    /// The engine's item failed.
    func handleFailed() {
        cancelSkipDebounce()  // a pending skip must not seek a torn-down/next item
        carryOut(recovery.decide(.itemError, recoverySituation))
    }

    /// The watchdog gave up on a stream that stopped sending audio. It is rebuilt like a drop; after
    /// `PlaybackRecovery.maxAttempts` stalls of one item less than a minute of audio apart, playback stops
    /// with the place kept (web: "playback stalled repeatedly").
    func handleStalled() {
        let decision = recovery.decide(.stall, recoverySituation)
        // The stop for repeated stalls keeps the place and the item, so a pending skip still seeks it.
        if decision != .stop(.stalling) { cancelSkipDebounce() }
        carryOut(decision)
    }

    /// Do what `PlaybackRecovery` decided: the one place a failure changes what plays.
    func carryOut(_ decision: PlaybackRecovery.Decision) {
        switch decision {
        case .retry(let position, let autoplay):
            #if DEBUG
            recoveryLog.error("KIMA_AUDIO rebuild-at-position \(String(format: "%.1f", position), privacy: .public)s attempt=\(self.recovery.attempts, privacy: .public) resume=\(autoplay, privacy: .public)")
            #endif
            // The lock screen keeps the item, shown paused, while it rebuilds.
            nowPlayingHook?()
            // Drop the cached ticket first: a clock-valid ticket the server just rejected would fail the rebuild too.
            streamSource?.dropTicket()
            loadCurrentItem(from: .resumePoint, autoplay: autoplay)
        case .skip(.failedTrack(let index)):
            order.go(to: index)
            loadCurrentTrackAndPublish(autoplay: true)  // currentIndex advanced
        case .skip(.goneTrack):
            skipGoneTrack()
        case .stop(let stop):
            #if DEBUG
            recoveryLog.error("KIMA_AUDIO recovery stop: \(stop.message, privacy: .public)")
            #endif
            // Full stop: keep the queue and the place. Tapping play reloads this item
            // (togglePlayPause/resume treat .error as "rebuild here").
            engine.signalExternalError(stop.message)
            nowPlayingHook?()
        case .askServer:
            askServerIfTrackIsGone()
        }
    }

    // MARK: - Gone tracks (stream 404 — deleted album / file gone)

    /// The stream failed before it ever played: ask the server whether the track still exists
    /// (`KimaAPIClient.streamStatus`). AVPlayerItem's error carries no documented HTTP status, so
    /// the server's own answer is the signal. 404 → a gone track (no rebuilds, no strike); anything
    /// else, or no answer → the item error again, which the module does not ask about twice.
    func askServerIfTrackIsGone() {
        guard let id = currentTrack?.id else { return }
        let client = apiClient
        // Observe (don't mint) the play-intent epoch: a newer intent — user next, a new queue, a
        // tap on play — bumps it, and this answer is dropped as stale.
        let epoch = engine.loadEpoch
        Task { @MainActor [weak self] in
            let status = await client?.streamStatus(trackId: id)
            guard let self, self.engine.isCurrentLoad(epoch), self.currentTrack?.id == id else { return }
            #if DEBUG
            recoveryLog.error("KIMA_AUDIO gone-check track=\(id, privacy: .public) status=\(status.map { "\($0)" } ?? "nil", privacy: .public)")
            #endif
            self.carryOut(self.recovery.decide(status == 404 ? .goneTrack : .itemError, self.recoverySituation))
        }
    }

    /// The current track is gone server-side. Drop it from the queue and play the next one — no
    /// rebuilds, and no strike toward the 3-in-a-row full stop (that rule is for real outages; a
    /// shuffle through deleted albums must not end the session).
    func skipGoneTrack() {
        guard queue.indices.contains(currentIndex) else { return }
        let gone = currentIndex
        #if DEBUG
        recoveryLog.error("KIMA_AUDIO gone-skip track=\(self.queue[gone].id, privacy: .public) remaining=\(self.queue.count - 1, privacy: .public)")
        #endif
        let removal = order.remove([gone])
        playerNotice = "skipped a track that's no longer on your server"
        switch removal {
        case .emptied, .restedAtEnd:
            // Every queued track was gone, or the gone one was last with repeat off: nothing
            // plays. The queue rests on its last real track, unloaded (tapping play reloads it).
            engine.clear()
        case .advanced, .currentKept:
            loadCurrentTrack(autoplay: true)
        }
        nowPlayingHook?()
        syncHook?()
    }

    #if DEBUG
    /// DEBUG: fire a synthetic stream-drop on the engine so `carryOut` rebuilds the item on
    /// demand (wired to the ⚡︎ button in FullPlayerView). Pause a track first, tap it, and watch the
    /// widget survive + resume at position — the deterministic test for the crown-jewel recovery.
    func debugSimulateStreamDrop() { engine.debugSimulateStreamDrop() }

    /// DEBUG: hold the playing stream in buffering so the stall watchdog fires after `stallLimit`
    /// (long-press the ⚡︎ button). Playback should come back at the same spot.
    func debugSimulateStall() { engine.debugSimulateStall() }

    /// DEBUG: an unplayable queue entry — the server has no track with this id, so its stream
    /// (and detail) answer 404. Used by the skip-missing / skip-gone repro hooks.
    static func debugMissingTrack(id: String, title: String) -> Track {
        Track(id: id, title: title, duration: 0)
    }

    /// DEBUG repro for the "unknown artist after auto-skip" bug (`-kima-open skip-missing`). Round 1 plays a bare
    /// track so its detail fill runs; round 2 queues an unplayable id before a fresh bare copy, so the stream 404s
    /// and the skip policy runs. `syncHook` is cut so the bogus id never reaches the server-saved queue.
    func debugPlayMissingThenReal(_ real: Track) async {
        syncHook = nil
        play(tracks: [real], startAt: 0, shuffle: false)
        try? await Task.sleep(for: .seconds(5))           // let round 1's detail fill land
        let missing = Self.debugMissingTrack(id: "kima-debug-missing-track", title: "missing track")
        play(tracks: [missing, real], startAt: 0, shuffle: false)
    }

    /// DEBUG repro for gone-track skipping (`-kima-open skip-gone`, PlayerArtistHydrationUITests).
    /// Three unplayable ids in front of a real track: each must be dropped with a notice and no
    /// rebuilds or strikes, and the real track must play with the queue still alive. `syncHook`
    /// is cut so the bogus ids never land in the account's server-saved queue.
    func debugPlayThreeMissingThenReal(_ real: Track) {
        syncHook = nil
        let missing = (1...3).map {
            Self.debugMissingTrack(id: "kima-debug-missing-track-\($0)", title: "missing track \($0)")
        }
        play(tracks: missing + [real], startAt: 0, shuffle: false)
    }
    #endif
}
