import Foundation

extension PlaybackController {

    /// What is loaded: the track, the audiobook (and its chapter), the episode or the sample, with the metadata it
    /// shows. Nil when nothing is. Built from the stored inputs (`playbackType`, the queue's current track,
    /// `longFormNowPlayingMeta`), so a reader of this is told when any of them changes.
    var currentItem: CurrentItem? {
        CurrentItem.resolve(playbackType: playbackType, track: currentTrack, meta: longFormNowPlayingMeta)
    }

    /// The rate the current item plays at: the audiobook's or the podcast's own speed, 1 for music and for nothing.
    var currentSpeed: Float {
        switch currentItem?.kind {
        case .audiobook:        return audiobookSpeed
        case .episode, .sample: return podcastSpeed
        case .track, nil:       return 1
        }
    }
}
