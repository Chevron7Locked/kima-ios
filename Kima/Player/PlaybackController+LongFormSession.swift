import Foundation

// MARK: - Starting a long-form session
// The one setup behind `playAudiobook`, `playPodcastEpisode` and `playPodcastSample`, and the item step the
// next-episode advance shares with it.

extension PlaybackController {

    /// Replace whatever plays with `session`: the previous long-form session, the music queue and any station
    /// end, the item loads at `resumeAt` and starts, and (unless the policy forbids saving) progress saving
    /// begins.
    func beginLongForm(_ session: LongFormSession) {
        cancelSkipDebounce()
        stopLongForm()   // the previous session: progress timer, resign observer, client, policy, station, budget
        order.clear()
        longFormAPIClient = session.client
        longFormPolicy = session.policy
        engine.claimAudioSession(mode: .spokenAudio)
        enterLongFormItem(session.playbackType, meta: session.meta, resumeAt: session.resumeAt, autoplay: true)
        if session.policy.savesProgress {
            startProgressTimer()
            startResignObserver()
        }
    }

    /// Make `type` the playing item and load it at `resumeAt`: the part of the setup a continuing session (the next
    /// episode of the same show) repeats without starting a session.
    func enterLongFormItem(_ type: LongFormPlaybackType, meta: LongFormNowPlayingMeta, resumeAt: Double,
                           autoplay: Bool) {
        lastSavedProgressTime = resumeAt
        playbackType = type
        longFormNowPlayingMeta = meta
        rebuildLongFormStream(at: { resumeAt }, autoplay: autoplay)
        nowPlayingHook?()
    }
}
