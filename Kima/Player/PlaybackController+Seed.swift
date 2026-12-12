#if DEBUG
import Foundation

/// Placing a queue with nothing loaded: no engine, no server, no sync. For the DEBUG launch hooks and for tests,
/// which are outside `PlaybackController*.swift` and so may not change the play order themselves (they used to
/// assign `order` directly). Each call is one play order edit; none loads, publishes or saves.
extension PlaybackController {

    /// A queue with the cursor on `startAt` (clamped); `shuffle` sets shuffle on or off, nil leaves it as it is.
    func seedQueue(_ tracks: [Track], startAt: Int = 0, shuffle: Bool? = nil) {
        order.replace(with: tracks, startAt: startAt, shuffle: shuffle)
    }

    /// The cursor on `queue[index]`; under shuffle it follows into the shuffle order.
    func seedCursor(at index: Int) {
        order.go(to: index)
    }

    /// Repeat mode set without the transport's side effects. `restartSpent` uses up repeat-one's first-Next restart,
    /// as a listener's first Next would, so the next Next advances.
    func seedRepeat(_ mode: RepeatMode, restartSpent: Bool = false) {
        order.setRepeat(mode)
        if restartSpent { order.advance(.next) }
    }
}
#endif
