import Foundation

// MARK: - Play Next
// Inserts a track right after whatever is playing; idle player or audiobook / podcast starts a music session.
// The insert and what it does to the shuffle order are `order`'s (PlayOrder.insertNext). The caller gets the
// outcome back (this class is toast-free).

/// What "play next" or "add to queue" actually did, so the calling view can say so.
enum QueueAddOutcome: Equatable, Sendable {
    case added             // landed in the queue (play next: right after the current track)
    case startedIdle       // nothing was playing — playback began
    case stoppedAudiobook  // an audiobook was playing — it stopped and the music began
    case stoppedPodcast    // a podcast was playing — it stopped and the music began
}

extension PlaybackController {

    /// Plays `track` immediately after whatever is playing now.
    @discardableResult
    func playNext(_ track: Track) -> QueueAddOutcome { playNext(contentsOf: [track]) }

    /// Batch variant used by drag-and-drop (whole sections can be dragged at once).
    /// Inserted tracks play in the given order, except under shuffle, where they are drawn in a random order
    /// among themselves (PlayOrder.insertNext).
    @discardableResult
    func playNext(contentsOf tracks: [Track]) -> QueueAddOutcome {
        guard !tracks.isEmpty else { return .added }
        if let started = startInsteadOfAdding(tracks, shuffle: nil) { return started }

        order.insertNext(tracks)
        nowPlayingHook?()
        syncHook?()
        return .added
    }

    /// With no music queue to add to, start `tracks` as a new music session and say what happened:
    /// an idle player starts; an audiobook or podcast stops (web parity — their queue is empty, so
    /// adding replaces them). Nil when there is a music queue to add to.
    func startInsteadOfAdding(_ tracks: [Track], shuffle: Bool?) -> QueueAddOutcome? {
        let outcome: QueueAddOutcome
        switch playbackType {
        case .audiobook:       outcome = .stoppedAudiobook
        case .podcastEpisode:  outcome = .stoppedPodcast
        case .track:
            guard queue.isEmpty else { return nil }
            outcome = .startedIdle
        }
        play(tracks: tracks, startAt: 0, shuffle: shuffle)
        return outcome
    }
}
