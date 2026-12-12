import Foundation

// MARK: - The lock screen's change point
// `LockScreenFeed` watches `lockScreenReading` and calls `nowPlayingHook` once per change: this extension holds the
// one call. Nothing else in the player publishes the lock screen; a mutator changes state and the feed notices.

extension PlaybackController {

    /// What the lock screen shows, besides the clock: what is loaded, what is audible, the long-form rate and the
    /// playhead's jumps. Observed as a whole, so a change to any input of these is a change.
    var lockScreenReading: LockScreenFeed.Reading {
        LockScreenFeed.Reading(item: currentItem, display: transportDisplayState, speed: currentSpeed,
                               playheadJumps: playheadJumps)
    }

    /// Start publishing the lock screen from its changes. Called once, by `init`, when `nowPlayingHook` is wired.
    func startLockScreenFeed() {
        lockScreenFeed = LockScreenFeed(
            read: { [weak self] in self?.lockScreenReading ?? .nothing },
            publish: { [weak self] in self?.nowPlayingHook?() })
    }

    /// Returns when a change made before the call has been published (a change is published one main-actor turn
    /// after it). For tests.
    func lockScreenSettled() async {
        await lockScreenFeed?.settled()
    }

    /// Move the engine's playhead and tell the lock screen at once: a jump is not a tick, and the position it
    /// publishes must not wait for the next 5 s push. The one way the controller seeks the engine.
    func movePlayhead(to seconds: Double) {
        engine.seek(to: seconds)
        playheadJumps += 1
    }
}

extension LockScreenFeed.Reading {
    /// The reading of a controller that is gone: it never differs from itself, so nothing is published for it.
    static let nothing = LockScreenFeed.Reading(item: nil, display: .stopped, speed: 1, playheadJumps: 0)
}
