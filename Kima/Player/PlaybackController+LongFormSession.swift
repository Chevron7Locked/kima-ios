import Foundation

// MARK: - Starting a long-form session
// The one setup behind `playAudiobook`, `playPodcastEpisode` and `playPodcastSample`, and the item step the
// next-episode advance shares with it.

extension PlaybackController {

    /// Replace whatever plays with `start`: the previous long-form session, the music queue and any station
    /// end, the item loads at `resumeAt` and starts, and (unless the policy forbids saving) progress saving
    /// begins.
    func beginLongForm(_ start: LongFormStart) {
        cancelSkipDebounce()
        stopLongForm()   // the previous session: its timer, resign observer and client, the station, the budget
        order.clear()
        let session = makeLongFormSession(client: start.client, policy: start.policy)
        longFormSession = session
        engine.claimAudioSession(mode: .spokenAudio)
        enterLongFormItem(start.playbackType, meta: start.meta, resumeAt: start.resumeAt, autoplay: true)
        session.begin()
    }

    /// A session wired to this controller: it reads the player through `longFormReading` and its intents come back
    /// to `carryOut`. Weak, so a session left behind can't keep a controller alive.
    func makeLongFormSession(client: KimaAPIClient, policy: LongFormPolicy) -> LongFormSession {
        LongFormSession(client: client, policy: policy, settings: longFormSettings, after: longFormSaveTail,
                        reading: { [weak self] in self?.longFormReading },
                        onIntent: { [weak self] in self?.carryOut($0) })
    }

    /// What the session reads of the player.
    private var longFormReading: LongFormReading {
        let engineNow = engine.snapshot
        return LongFormReading(playbackType: playbackType, itemId: currentItem?.id, status: engineNow.status,
                        isPlaying: engineNow.isPlaying, isLoadPending: engineNow.isLoadPending,
                        currentTime: engine.currentTime, loadEpoch: engineNow.loadEpoch)
    }

    /// Make `type` the playing item and load it at `resumeAt`: the part of the setup a continuing session (the next
    /// episode of the same show) repeats without starting a session.
    func enterLongFormItem(_ type: LongFormPlaybackType, meta: LongFormNowPlayingMeta, resumeAt: Double,
                           autoplay: Bool) {
        longFormSession?.enteredItem(at: resumeAt)
        playbackType = type
        longFormNowPlayingMeta = meta
        loadCurrentItem(from: .at(resumeAt), autoplay: autoplay)
    }
}
