import Foundation

// MARK: - Enqueue and queue-editing entry points
//
// The edits themselves (and what they do to the shuffle order) are `order`'s (PlayOrder.swift); these publish
// and sync after them. Navigation + end/fail handling lives in PlaybackController+Queue.swift.

extension PlaybackController {

    // MARK: - Enqueue (Add to Queue)

    /// Append a single track to the end of the current queue (see `enqueue(tracks:)`).
    @discardableResult
    func enqueue(track: Track) -> QueueAddOutcome {
        enqueue(tracks: [track])
    }

    /// Append an ordered list of tracks to the end of the current queue, leaving current
    /// playback untouched. With nothing loaded, or during an audiobook or podcast, the tracks
    /// start playing instead (`startInsteadOfAdding`); the outcome says which, for the toast.
    @discardableResult
    func enqueue(tracks: [Track]) -> QueueAddOutcome {
        guard !tracks.isEmpty else { return .added }
        if let started = startInsteadOfAdding(tracks, shuffle: false) { return started }
        order.append(tracks)
        nowPlayingHook?()
        syncHook?()
        return .added
    }

    // MARK: - Queue editing (play-order based)

    /// Queue indices in the order they play: the shuffle order under shuffle, else 0..<count.
    var playOrder: [Int] { order.playOrder }

    /// Index into `playOrder` of the current track.
    var playPosition: Int { order.playPosition }

    /// Move tracks within the play order (see `PlayOrder.move`). No reshuffle.
    func moveInQueue(fromPlayPositions source: IndexSet, toPlayPosition destination: Int) {
        guard !queue.isEmpty else { return }
        order.move(fromPlayPositions: source, toPlayPosition: destination)
        syncHook?()
    }

    /// Remove every track that plays after the current one. No-op when none are left.
    func clearUpcoming() {
        let before = queue.count
        order.removeUpcoming()
        guard queue.count != before else { return }
        syncHook?()
    }
}
