import Foundation

// MARK: - Navigation, shuffle/repeat toggles, and end/fail handling
//
// Where the cursor goes is `order`'s answer (PlayOrder.swift); each path here acts on it: load, publish, sync.
// Queue-mutation logic (enqueue, remove/move/clear) lives in PlaybackController+QueueEditing.swift.

extension PlaybackController {

    // MARK: - Previous

    /// If `currentTime > 3 s` restart current; else go to the previous track (shuffle-aware).
    /// At the beginning of a non-repeating queue, restart the first track.
    func previous() {
        guard !queue.isEmpty else { return }
        cancelSkipDebounce()  // a pending skip must not seek the new item
        cancelStationResume()

        // Restart current if more than 3 s in.
        if engine.currentTime > 3 {
            restartCurrent()
            nowPlayingHook?()
            return
        }

        switch order.advance(.previous) {
        case .go:
            loadCurrentTrack(autoplay: engine.isPlaying)
            nowPlayingHook?()
            syncHook?()        // currentIndex changed
        case .again, .stop:
            // At the beginning — restart current.
            restartCurrent()
        }
    }

    // MARK: - Next

    /// Advance to the next track. On `repeatMode == .one` the FIRST manual Next restarts the
    /// current track; only a SECOND advances. After the restart-once is
    /// consumed, `repeat-one` behaves like `repeat-all` for skip purposes (the natural-end loop
    /// is handled separately in `handleEnded`).
    func next() {
        guard !queue.isEmpty else { return }
        cancelSkipDebounce()  // a pending skip must not seek the new item
        cancelStationResume()

        switch order.advance(.next) {
        case .again:  // repeat-one: the first manual Next restarts; the second advances
            restartCurrent()
            nowPlayingHook?()
        case .go:
            loadCurrentTrack(autoplay: true)
            nowPlayingHook?()
            syncHook?()        // currentIndex advanced
        case .stop:
            break  // end of non-repeating queue on manual skip; stay at current track.
        }
    }

    // MARK: - Transport capabilities (for enabling the transport buttons)

    /// Whether a manual `next()` would do anything from the current track, so views can grey out Next
    /// at the end of the queue. Same answer `next()` acts on: any repeat mode makes the press do something;
    /// with repeat off there must be a track after the current one in play order.
    var canGoNext: Bool {
        order.step(.next) != .stop
    }

    /// Whether a manual `previous()` would do anything from the current track. Views use it to
    /// grey out Previous at the start of the queue. Mirrors `previous()`'s rules: more than 3 s
    /// into a track, Previous restarts it; otherwise there must be a track before the current
    /// one in play order (repeat-all wraps to the last).
    var canGoPrevious: Bool {
        guard !queue.isEmpty else { return false }
        return engine.currentTime > 3 || order.step(.previous) != .again
    }

    // MARK: - Shuffle

    /// On, the current track leads a fresh shuffle of the rest; off, the cursor stays on it.
    func toggleShuffle() {
        guard !queuePlaysInOrder else { return }  // a vibe queue or an in-order station
        order.setShuffle(!isShuffle)
        nowPlayingHook?()
        syncHook?()        // isShuffle changed
    }

    // MARK: - Repeat

    func cycleRepeat() {
        order.cycleRepeat()  // re-arms the restart-once gate
        nowPlayingHook?()
    }

    // MARK: - Queue jump (for QueueSheet)

    /// Jump directly to `queue[index]`, ignoring the 3-second restart rule of `previous()`. Autoplays.
    /// Out-of-bounds `index` is ignored.
    func jumpTo(index: Int) {
        guard case .go = order.step(.jump(to: index)) else { return }
        cancelSkipDebounce()
        cancelStationResume()
        order.advance(.jump(to: index))
        loadCurrentTrack(autoplay: true)
        nowPlayingHook?()
        syncHook?()        // currentIndex changed
    }

    // MARK: - onEnded handler — TRACK path + long-form branches

    func handleEnded() {
        cancelSkipDebounce()  // a pending skip must not seek the next item
        // Play reporting: flush the finished track's listen before advancing
        // (engine.onEnded flush; the meter auto-resets on the next track's first tick).
        flushPlayMeter()

        // Sleep timer "end of track/episode/chapter": pause instead of advancing.
        // Checked BEFORE repeat-one and long-form auto-advance so neither defeats it.
        if consumeSleepAfterCurrentItem() { return }

        // Long-form types handle their own ended logic.
        if case .audiobook = playbackType {
            handleAudiobookFileEnded()
            return
        }
        if case .podcastEpisode = playbackType {
            handlePodcastEpisodeEnded()
            return
        }

        guard !queue.isEmpty else { return }

        switch order.advance(.ended) {
        case .again:
            // Natural end with repeat-one: loop without reloading the stream.
            engine.seek(to: 0)
            engine.play()
            nowPlayingHook?()
        case .go:
            loadCurrentTrack(autoplay: true)
            nowPlayingHook?()
            syncHook?()        // currentIndex advanced on natural end
        case .stop:
            // End of queue, repeat off: rest on the last track at 0:00, paused. An item parked
            // at its end ignores play() (AVPlayer), so never leave it there. A station still
            // playing fetches more and resumes at the first new song.
            engine.pause()
            seek(to: 0)
            refillStation(resumeIfEnded: true)
        }
    }

    // MARK: - Music failure policy (the recovery ladder is in +Recovery)

    /// The music error policy: count the error, then either skip to the
    /// next track or stop with an error (the queue and place are kept). Runs only after
    /// `attemptRecovery()` is exhausted or impossible.
    func applyMusicFailurePolicy() {
        consecutiveErrorCount += 1
        if consecutiveErrorCount >= 3 || queue.count <= 1 {
            // Full stop: keep the queue and the place. Tapping play reloads this track
            // (togglePlayPause/resume treat .error as "rebuild here").
            engine.signalExternalError("couldn't play this. tap play to try again.")
            nowPlayingHook?()
        } else {
            // Skip to next track, whatever the repeat mode.
            if case .go = order.advance(.skip) {
                loadCurrentTrack(autoplay: true)
            } else {
                engine.signalExternalError("couldn't play this. tap play to try again.")
            }
            nowPlayingHook?()
            syncHook?()        // currentIndex advanced
        }
    }

    // MARK: - Acting on play order's answer

    /// Play the current track again from the start, playing if paused.
    func restartCurrent() {
        engine.seek(to: 0)
        if !engine.isPlaying { engine.play() }
    }

    /// The queue index natural end would play next, with no side effects: the stream advance prefetch warms
    /// while the current track plays. Nil when nothing follows, or repeat-one loops the current track.
    var queueIndexAfterEnd: Int? {
        guard case .go(let index) = order.step(.ended) else { return nil }
        return index
    }
}
