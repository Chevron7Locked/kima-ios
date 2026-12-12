import Foundation

/// What to do when the item the player is on fails: one decision from a failure and the engine's state.
///
/// A stall, an item error and a track the server no longer has each come in as a `Failure`, with a
/// `Situation` (a plain snapshot of the engine and the queue). What goes out is one `Decision`:
/// rebuild the item at a position, skip to the next track, stop with a message, or (once per music
/// track, for a load that never played) ask the server whether the track still exists. The decision
/// is carried out by the controller (`PlaybackController.carryOut`), through its one load path.
///
/// The module holds everything the answers depend on across failures: the rebuild budget per
/// position, the strikes of failed music tracks in a row, the stall count, the gone check already
/// made, and the last known music position. It reads no engine, controller or clock, so every
/// decision is a test of a value.
///
/// The ladder, in order: a music load that never played asks the server first; a rebuild is spent
/// from the position's budget (`maxAttempts`); past the budget long-form stops and music skips, until
/// the third strike in a row (or a queue of one, or the end of play order) stops it.
struct PlaybackRecovery {

    /// Rebuilds of one position, stalls of one item and strikes in a row before the answer is a stop.
    static let maxAttempts = 3
    /// Two positions further apart than this (seconds) are not one rebuild cycle.
    static let cycleWidth = 1.0
    /// Stalls of one item further apart than this (seconds of audio) are not one run of stalls.
    static let stallWidth = 60.0

    enum Failure: Equatable {
        /// The item errored, or the engine gave up on it. Playback was lost.
        case itemError
        /// The stall watchdog gave up on a stream that stopped sending audio.
        case stall
        /// The server answered that the track no longer exists.
        case goneTrack
    }

    /// The engine and the queue at the instant of the failure.
    struct Situation: Equatable {
        /// What is loaded, with what the audiobook's position needs: seconds into the book where the
        /// loaded file starts.
        enum Content: Equatable { case track, episode, book(fileOffset: Double) }

        var content: Content
        /// Id of the track, book or episode; nil when nothing is loaded.
        var itemId: String?
        /// The load failed before it ever reached ready.
        var neverReachedReady: Bool
        /// The play intent at the instant the stream died.
        var wasPlaying: Bool
        var pendingSeek: Double?
        var currentTime: Double
        var queueCount: Int
        /// Play order's answer to skipping the current track.
        var skipStep: PlayOrder.Step
    }

    enum Skip: Equatable {
        /// Play `queue[index]` instead of the failed track; the failure counts a strike.
        case failedTrack(to: Int)
        /// Drop the track from the queue and play what takes its place; no strike.
        case goneTrack
    }

    enum Stop: Equatable {
        case stalling
        case unplayable

        var message: String {
            switch self {
            case .stalling:   return "playback keeps stalling. tap play to try again."
            case .unplayable: return "couldn't play this. tap play to try again."
            }
        }
    }

    enum Decision: Equatable {
        /// Rebuild the item at `at` seconds (in `resumePoint` units), playing when it was.
        case retry(at: Double, autoplay: Bool)
        case skip(Skip)
        /// Stop with the queue and place kept; the stop's message is what the player shows.
        case stop(Stop)
        /// Ask the server whether the track exists. Its 404 comes back as `.goneTrack`, anything else
        /// as `.itemError` (the question is not asked twice).
        case askServer
    }

    /// Where the music playhead last was (engine seconds): the place a track restarts when the engine's
    /// own time was lost to the failure. Written only here.
    private(set) var lastKnownPosition = 0.0
    private(set) var attempts = 0
    private(set) var strikes = 0
    private(set) var stallCount = 0
    private var cyclePosition = -1.0
    private var stallAnchor: (item: String?, position: Double)?
    private var goneCheckedId: String?

    // MARK: - Deciding

    /// The answer to `failure`, and the module's own state moved on by it.
    mutating func decide(_ failure: Failure, _ situation: Situation) -> Decision {
        switch failure {
        case .goneTrack:
            return .skip(.goneTrack)
        case .itemError:
            return decideItemError(situation)
        case .stall:
            let position = resumePoint(situation)
            if let anchor = stallAnchor, anchor.item == situation.itemId,
               abs(position - anchor.position) <= Self.stallWidth {
                stallCount += 1
            } else {
                stallCount = 1
            }
            stallAnchor = (situation.itemId, position)
            guard stallCount <= Self.maxAttempts else {
                stallCount = 0
                return .stop(.stalling)
            }
            return decideItemError(situation)
        }
    }

    /// Where a rebuild restarts: a pending seek, else the engine's time, else (music only, when the
    /// engine's time is 0) the last known position. Seconds into the track or episode, or into the
    /// whole audiobook.
    func resumePoint(_ situation: Situation) -> Double {
        let engineTime = situation.pendingSeek ?? situation.currentTime
        switch situation.content {
        case .track:                    return engineTime > 0 ? engineTime : lastKnownPosition
        case .episode:                  return engineTime
        case .book(let fileOffset):     return fileOffset + engineTime
        }
    }

    private mutating func decideItemError(_ situation: Situation) -> Decision {
        if situation.content == .track, situation.neverReachedReady,
           let id = situation.itemId, goneCheckedId != id {
            goneCheckedId = id
            return .askServer
        }
        if situation.itemId != nil {
            let position = resumePoint(situation)
            if spendRebuild(at: position) {
                if situation.content == .track { lastKnownPosition = position }
                return .retry(at: position, autoplay: situation.wasPlaying)
            }
        }
        return decidePastTheBudget(situation)
    }

    /// One rebuild from the position's budget. A position more than `cycleWidth` from the current
    /// cycle's (or no cycle yet) starts a fresh cycle. False when the budget is used up.
    private mutating func spendRebuild(at position: Double) -> Bool {
        if cyclePosition < 0 || abs(position - cyclePosition) > Self.cycleWidth {
            cyclePosition = position
            attempts = 0
        }
        guard attempts < Self.maxAttempts else { return false }
        attempts += 1
        return true
    }

    private mutating func decidePastTheBudget(_ situation: Situation) -> Decision {
        guard situation.content == .track else { return .stop(.unplayable) }
        strikes += 1
        if strikes >= Self.maxAttempts || situation.queueCount <= 1 { return .stop(.unplayable) }
        guard case .go(let index) = situation.skipStep else { return .stop(.unplayable) }
        return .skip(.failedTrack(to: index))
    }

    // MARK: - Events

    /// The playhead moved (a tick, a pause, a seek): where a rebuild restarts when the engine forgets.
    mutating func notePlayhead(_ seconds: Double) { lastKnownPosition = seconds }

    /// A music track starts loading at `start` (nil: its top). A new track is a fresh budget and a
    /// fresh gone check; a rebuild of the same one is not a call here.
    mutating func trackLoading(at start: Double?) {
        lastKnownPosition = start ?? 0
        refillBudget()
        goneCheckedId = nil
    }

    /// New content, or an item that reached ready: a full rebuild budget.
    mutating func refillBudget() {
        attempts = 0
    }

    /// Something played, or new playback started: the strikes in a row start over.
    mutating func clearStrikes() { strikes = 0 }
}
