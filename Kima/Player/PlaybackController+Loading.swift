import AVFoundation
import Foundation

extension PlaybackController {

    // MARK: - Queue loading

    /// Primary play entry point: sets the queue and begins playback at `startAt` (default 0).
    /// `shuffle` overrides `isShuffle`; nil leaves it unchanged.
    func play(tracks: [Track], startAt startIndex: Int = 0, shuffle: Bool? = nil) {
        guard !tracks.isEmpty else { return }
        notePlayRequest()
        cancelSkipDebounce()  // a pending skip must not seek the new item
        stopLongForm()        // cancel any running long-form session + progress timer
        playbackType = .track // reset to music mode
        longFormNowPlayingMeta = nil
        queueOrigin = nil; vibeSimilarities = [:]  // a new queue ends any vibe queue (stopLongForm ends any station)
        // Restore music audio session mode (spokenAudio was set for long-form).
        engine.claimAudioSession(mode: .default)
        recovery.clearStrikes()         // fresh playback → no failed tracks in a row

        order.replace(with: tracks, startAt: startIndex, shuffle: shuffle)

        loadCurrentTrack(autoplay: true)
        nowPlayingHook?()
        syncHook?()        // new queue, index, shuffle all changed
    }

    // MARK: - URL building + item loading

    /// The current index moved to a track that now loads: load it, show it on the lock screen, save the queue's place.
    func loadCurrentTrackAndPublish(autoplay: Bool) {
        loadCurrentTrack(autoplay: autoplay)
        nowPlayingHook?()
        syncHook?()
    }

    /// Load `queue[currentIndex]` into the engine (internal so +Queue.swift can call it after queue mutations).
    /// Mints (or reuses) a stream ticket in a Task, then loads unless a newer load claimed the player meanwhile.
    func loadCurrentTrack(autoplay: Bool, seekTo: Double? = nil) {
        guard !queue.isEmpty, queue.indices.contains(currentIndex) else { return }
        order.rearmRepeatOne()  // a new track re-arms the restart-once gate
        // A new track is a fresh recovery budget and gone check, and the position it loads at is where a
        // recoverable failure rebuilds it (a brand-new track loads with seekTo == nil → the top).
        recovery.trackLoading(at: seekTo)
        let track = queue[currentIndex]
        hydrateCurrentTrackCoverIfNeeded()  // radio/shuffle/vibe tracks arrive without album metadata
        loadTrack(track, autoplay: autoplay, seekTo: { seekTo })
        refillStationIfAtTail()
    }

    /// Stream `track` into the engine; `seekTo` is read when the load is issued (see `loadStream`).
    func loadTrack(_ track: Track, autoplay: Bool, seekTo: @escaping @MainActor () -> Double?) {
        loadStream(autoplay: autoplay, seekTo: seekTo) { source in
            await source.playableURL(trackId: track.id)
        }
    }

    // MARK: - Loading what is current

    /// Where `loadCurrentItem` starts the item.
    enum LoadStart {
        /// A place fixed at the call: seconds into the track or episode, into the whole audiobook.
        case at(Double)
        /// The recovery module's resume point, read when the load is issued, so a skip made while the
        /// ticket is fetched is where the rebuild starts.
        case resumePoint
    }

    /// The one load of the current track, audiobook or episode, in place: the queue, the session and the
    /// lock screen stay. Not a new item: it leaves the recovery budget, strikes and gone check alone
    /// (`loadCurrentTrack` is the load of a track that just became current). An audiobook's file is chosen
    /// at the call (see `loadBookPosition`).
    func loadCurrentItem(from start: LoadStart, autoplay: Bool) {
        let position: @MainActor () -> Double = {
            switch start {
            case .at(let seconds): return seconds
            case .resumePoint:     return self.recoveryPoint
            }
        }
        switch playbackType {
        case .track:
            guard queue.indices.contains(currentIndex) else { return }
            loadTrack(queue[currentIndex], autoplay: autoplay, seekTo: position)
        case .audiobook:
            loadBookPosition(bookTime: position, autoplay: autoplay)
        case .podcastEpisode(let podcastId, let episode, _):
            loadPodcastEpisode(podcastId: podcastId, episode: episode, seekTo: position, autoplay: autoplay)
        }
    }
}
