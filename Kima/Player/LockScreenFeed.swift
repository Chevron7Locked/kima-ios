import Foundation
import Observation

// MARK: - LockScreenFeed
// The one change point of the lock screen: it publishes when what is loaded, what is audible, the speed or the
// playhead changes, and at no other time. The controller's mutators say nothing to it; they change the state, and
// the feed sees the change (Observation).
//
// Observation tells the feed in the middle of a write, before the new value is in place, and a change of one
// thing is often several writes (a new episode is its type, its metadata and its queue). So a change only
// schedules one main-actor turn; that turn reads everything as it then stands, publishes when the reading differs
// from the one last published, and watches again. One change of state, however many writes it took, is one
// publish, and a write that moves nothing the lock screen shows (an engine status change inside the same
// display state) publishes nothing. The 1 Hz position tick is not a change of state: it stays the lock screen's
// own throttled refresh.

@MainActor
final class LockScreenFeed {

    /// What the lock screen is a function of, besides the clock: compared reading to reading.
    struct Reading: Equatable {
        let item: CurrentItem?
        let display: PlaybackController.TransportDisplayState
        /// The long-form speed (the published rate); 1 for music.
        let speed: Float
        /// How many times the playhead has jumped (a seek, a restart): the position is pushed at once, not at the
        /// next 5 s tick.
        let playheadJumps: Int
    }

    private let read: () -> Reading
    private let publish: () -> Void
    private var published: Reading
    /// The turn that will read and publish; nil while nothing is scheduled.
    private var pending: Task<Void, Never>?

    /// `read` is called on the main actor, inside observation tracking; `publish` pushes the lock screen once.
    init(read: @escaping () -> Reading, publish: @escaping () -> Void) {
        self.read = read
        self.publish = publish
        self.published = read()
        watch()
    }

    /// Returns when the scheduled turn, if any, has published. For tests: a change is published one turn after it.
    func settled() async {
        await pending?.value
    }

    private func watch() {
        withObservationTracking {
            _ = read()
        } onChange: { [weak self] in
            // Called in the writer's turn (every writer is the main actor), before the value lands.
            MainActor.assumeIsolated { self?.schedule() }
        }
    }

    private func schedule() {
        guard pending == nil else { return }
        pending = Task { @MainActor [weak self] in
            guard let self else { return }
            self.pending = nil
            let now = self.read()
            if now != self.published {
                self.published = now
                self.publish()
            }
            self.watch()
        }
    }
}
