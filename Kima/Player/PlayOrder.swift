import Foundation

/// The music queue's tracks together with the order they play in: the cursor on the current track, shuffle and
/// repeat (GLOSSARY: play order). It is the one owner of that state, so an edit or a shuffle toggle cannot leave
/// the queue and the shuffle order out of step.
///
/// It answers one question: what plays after a move. The answer (`Step`) is a track, the current track again, or
/// nothing. Loading, publishing and the sleep and failure rules stay with `PlaybackController`, which acts on the
/// answer. Pure value type: no engine, no clock; shuffle draws from the generator handed to `init`.
struct PlayOrder {

    /// A way playback can move.
    enum Move: Equatable {
        /// The listener's Next. Under repeat-one the first press restarts the track and only the next advances.
        case next
        /// Move past the current track whatever the repeat mode (a track that failed to play).
        case skip
        /// The listener's Previous, once it is known to be a real move back (not the restart-after-3-s rule).
        case previous
        /// The track played to its end.
        case ended
        /// Go straight to `queue[index]`.
        case jump(to: Int)
    }

    /// What plays after a move.
    enum Step: Equatable {
        /// Play `queue[index]`.
        case go(to: Int)
        /// Play the current track again from the start.
        case again
        /// Nothing plays: the end of the queue with repeat off, an empty queue, or a jump out of bounds.
        case stop
    }

    /// What `remove` did to the cursor.
    enum Removal: Equatable {
        /// The current track survived; the cursor still points at it.
        case currentKept
        /// The current track was removed; the cursor landed on the track that took its place in play order.
        case advanced
        /// The current track was removed from the end of play order with repeat off; the cursor rests on the new last track.
        case restedAtEnd
        /// Every track was removed.
        case emptied
    }

    private(set) var queue: [Track]
    private(set) var currentIndex = 0
    private(set) var isShuffle = false
    private(set) var repeatMode: RepeatMode = .off
    /// Permutation of queue indices under shuffle, current track first when it was built; empty when shuffle is off.
    private(set) var shuffleOrder: [Int] = []
    /// The cursor's place in `shuffleOrder`; 0 and unused when shuffle is off.
    private(set) var shufflePosition = 0
    /// Repeat-one's first Next restarts the track; this says it already did.
    private var restartConsumed = false
    private var generator: any RandomNumberGenerator

    init(queue: [Track] = [], generator: any RandomNumberGenerator = SystemRandomNumberGenerator()) {
        self.queue = queue
        self.generator = generator
    }

    // MARK: - Reading

    /// Queue indices in the order they play: the shuffle order under shuffle, else queue order.
    var playOrder: [Int] { isShuffle ? shuffleOrder : Array(queue.indices) }

    /// The cursor's index into `playOrder`.
    var playPosition: Int { isShuffle ? shufflePosition : currentIndex }

    /// True when nothing plays after the current track without wrapping.
    var isAtEnd: Bool { playPosition >= playCount - 1 }

    private var playCount: Int { isShuffle ? shuffleOrder.count : queue.count }

    private func queueIndex(atPlayPosition position: Int) -> Int { isShuffle ? shuffleOrder[position] : position }

    // MARK: - Answering a move

    /// What would play after `move`, without moving the cursor. The peek behind the transport buttons and prefetch.
    func step(_ move: Move) -> Step {
        guard !queue.isEmpty else { return .stop }
        switch move {
        case .jump(let index):
            return queue.indices.contains(index) ? .go(to: index) : .stop
        case .previous:
            return backward()
        case .next:
            if repeatMode == .one && !restartConsumed { return .again }
            return forward(wraps: repeatMode != .off)
        case .skip:
            return forward(wraps: repeatMode != .off)
        case .ended:
            if repeatMode == .one { return .again }
            return forward(wraps: repeatMode == .all)
        }
    }

    /// Answer `move` and move the cursor to the answer. A `.next` answered `.again` uses up repeat-one's restart.
    @discardableResult
    mutating func advance(_ move: Move) -> Step {
        let answer = step(move)
        switch answer {
        case .go(let index): go(to: index)
        case .again: if move == .next { restartConsumed = true }
        case .stop: break
        }
        return answer
    }

    /// Put the cursor on `queue[index]`; under shuffle it follows into the shuffle order. Out of bounds is ignored.
    mutating func go(to index: Int) {
        guard queue.indices.contains(index) else { return }
        currentIndex = index
        if isShuffle, let position = shuffleOrder.firstIndex(of: index) { shufflePosition = position }
    }

    /// A track loaded: the restart-once gate is armed again.
    mutating func rearmRepeatOne() { restartConsumed = false }

    private func forward(wraps: Bool) -> Step {
        let next = playPosition + 1
        if next < playCount { return .go(to: queueIndex(atPlayPosition: next)) }
        return wraps && playCount > 0 ? .go(to: queueIndex(atPlayPosition: 0)) : .stop
    }

    /// Back one in play order; at the start, repeat-all wraps to the last, else the current track is played again.
    private func backward() -> Step {
        let previous = playPosition - 1
        if previous >= 0 { return .go(to: queueIndex(atPlayPosition: previous)) }
        return repeatMode == .all && playCount > 0 ? .go(to: queueIndex(atPlayPosition: playCount - 1)) : .again
    }

    // MARK: - Shuffle and repeat

    /// Shuffle on or off. On, the current track leads a fresh order of the rest; off, the cursor stays on the
    /// current track at its queue position.
    mutating func setShuffle(_ on: Bool) {
        isShuffle = on
        reshuffle()
    }

    /// Repeat mode changed; the restart-once gate is armed again.
    mutating func setRepeat(_ mode: RepeatMode) {
        repeatMode = mode
        restartConsumed = false
    }

    mutating func cycleRepeat() { setRepeat(repeatMode.next) }

    private mutating func reshuffle() {
        shuffleOrder = isShuffle && !queue.isEmpty ? shuffled(keeping: currentIndex) : []
        shufflePosition = 0
    }

    /// Every queue index once: `current` first, the rest in a random order.
    private mutating func shuffled(keeping current: Int) -> [Int] {
        [current] + scattered(queue.indices.filter { $0 != current })
    }

    /// `items` in a random order: Fisher-Yates over the injected generator, written out here so a seeded order is
    /// defined by this code and not by the standard library's `shuffle(using:)`, which Swift does not promise to
    /// keep the same across toolchains. Walking from the back, each slot swaps with one drawn from the slots up to
    /// and including itself; a draw is `next() % (slot + 1)`, whose bias (under slot / 2^64) no queue can reach.
    private mutating func scattered(_ items: [Int]) -> [Int] {
        var items = items
        for slot in items.indices.reversed().dropLast() {
            items.swapAt(slot, Int(generator.next() % UInt64(slot + 1)))
        }
        return items
    }

    // MARK: - Editing

    /// A new queue with the cursor on `startAt` (clamped). `shuffle` sets shuffle on or off; nil leaves it as it is.
    mutating func replace(with tracks: [Track], startAt: Int = 0, shuffle: Bool? = nil) {
        queue = tracks
        if let shuffle { isShuffle = shuffle }
        currentIndex = max(0, min(startAt, tracks.count - 1))
        reshuffle()
    }

    /// Swap the track at `index` for a fuller copy of itself (metadata only: same id, so play order is untouched).
    mutating func refresh(at index: Int, with track: Track) {
        guard queue.indices.contains(index), queue[index].id == track.id else { return }
        queue[index] = track
    }

    /// Empty the queue and put the cursor back at the start. Shuffle and repeat keep their settings.
    mutating func clear() {
        queue = []
        currentIndex = 0
        shuffleOrder = []
        shufflePosition = 0
    }

    /// Append to the end of the queue and of play order. `shuffled` scatters the new tracks among themselves in the
    /// order (a station's batch); otherwise they play in the order given. Returns the queue index of the first of
    /// them to play (nil when `tracks` is empty), for the caller that resumes there.
    @discardableResult
    mutating func append(_ tracks: [Track], shuffled scatter: Bool = false) -> Int? {
        let first = queue.count
        queue.append(contentsOf: tracks)
        guard isShuffle else { return tracks.isEmpty ? nil : first }
        let added = scatter ? scattered(Array(first..<queue.count)) : Array(first..<queue.count)
        shuffleOrder.append(contentsOf: added)
        return added.first
    }

    /// Insert right after the current track. Under shuffle the order is drawn afresh with the current track first
    /// and the new tracks straight after it (in a random order among themselves), so the cursor returns to 0 and
    /// the current track does not move; what had already played is forgotten. An empty queue has no current track to
    /// go after, so nothing happens: the controller starts those tracks instead (`startInsteadOfAdding`).
    mutating func insertNext(_ tracks: [Track]) {
        guard !tracks.isEmpty, !queue.isEmpty else { return }
        let anchor = min(currentIndex, queue.count - 1)
        let insertAt = anchor + 1
        queue.insert(contentsOf: tracks, at: insertAt)
        guard isShuffle else { return }
        let inserted = Set(insertAt..<(insertAt + tracks.count))
        var order = shuffled(keeping: anchor)
        let pulled = order.filter { inserted.contains($0) }
        order.removeAll { inserted.contains($0) }
        order.insert(contentsOf: pulled, at: 1)
        shuffleOrder = order
        shufflePosition = 0
    }

    /// Remove tracks by queue index (out-of-range ones are ignored). The cursor stays on the current track; when
    /// that track is removed it lands on the track that takes its place in play order, wrapping to the first with
    /// repeat on and resting on the last with repeat off.
    @discardableResult
    mutating func remove(_ doomed: Set<Int>) -> Removal {
        let doomed = doomed.filter { queue.indices.contains($0) }
        guard !doomed.isEmpty else { return .currentKept }
        var renumbered: [Int: Int] = [:]
        for index in queue.indices where !doomed.contains(index) { renumbered[index] = renumbered.count }
        let order = playOrder
        let oldPosition = min(playPosition, order.count)
        let survivors = order.compactMap { renumbered[$0] }
        queue = queue.indices.filter { !doomed.contains($0) }.map { queue[$0] }
        guard !queue.isEmpty else {
            clear()
            return .emptied
        }
        let removal: Removal
        let position: Int
        if let kept = renumbered[currentIndex] {
            position = survivors.firstIndex(of: kept) ?? 0
            removal = .currentKept
        } else {
            let before = order[..<oldPosition].filter { renumbered[$0] != nil }.count
            if before < survivors.count {
                (position, removal) = (before, .advanced)
            } else if repeatMode != .off {
                (position, removal) = (0, .advanced)
            } else {
                (position, removal) = (survivors.count - 1, .restedAtEnd)
            }
        }
        currentIndex = survivors[position]
        if isShuffle {
            shuffleOrder = survivors
            shufflePosition = position
        }
        return removal
    }

    /// Remove every track that plays after the current one. Nothing happens when none are left.
    mutating func removeUpcoming() {
        remove(Set(playOrder.dropFirst(playPosition + 1)))
    }

    /// Move tracks within play order. Under shuffle only the shuffle order changes; otherwise the queue itself is
    /// reordered. Index-based, so duplicate tracks are safe. The current track stays current.
    mutating func move(fromPlayPositions source: IndexSet, toPlayPosition destination: Int) {
        guard !queue.isEmpty else { return }
        if isShuffle {
            shuffleOrder.move(fromOffsets: source, toOffset: destination)
            shufflePosition = shuffleOrder.firstIndex(of: currentIndex) ?? shufflePosition
        } else {
            var order = Array(queue.indices)
            order.move(fromOffsets: source, toOffset: destination)
            let old = queue
            queue = order.map { old[$0] }
            currentIndex = order.firstIndex(of: currentIndex) ?? currentIndex
        }
    }
}
