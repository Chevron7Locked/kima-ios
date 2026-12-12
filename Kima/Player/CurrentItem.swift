import Foundation

// MARK: - CurrentItem
// What the player has loaded, as one value: its kind, its identity and the metadata it shows, merged from the
// two places they live (the music track, and `longFormNowPlayingMeta` for everything else). The lock screen, the
// views and the controller ask this instead of switching on `LongFormPlaybackType` and picking a source by hand.
// A pure value: it reads no controller, engine or clock. `PlaybackController.currentItem` builds it from the
// stored inputs, so an observer of the controller's item is told when any of them moves.

struct CurrentItem: Equatable, Sendable {

    /// ADR 0002: a sample is main playback of an episode, told apart by the id only `playPodcastSample` mints.
    enum Kind: Equatable, Sendable { case track, audiobook, episode, sample }

    /// What the item shows: the track's own fields, or the long-form meta's. Nil on a long-form item whose meta
    /// has not been set (the lock screen then has nothing to say).
    struct Metadata: Equatable, Sendable {
        let title: String
        /// Nil for a music track with no credited artist; a long-form item always has one (maybe empty).
        let artist: String?
        let albumTitle: String?
        /// The server's cover id of a music track; its art is built from the server base.
        let coverId: String?
        /// A long-form item's resolved cover URL.
        let coverURL: URL?
    }

    let kind: Kind
    /// The track's id, the book's id, or the episode's id (a sample's minted id).
    let id: String
    /// An audiobook's loaded file, 1-based: the chapter. A new chapter is a new item, so the lock screen is told.
    let chapter: Int?
    let metadata: Metadata?

    var isLongForm: Bool { kind != .track }
    var isAudiobook: Bool { kind == .audiobook }
    /// A podcast item, followed or sample: what `LongFormPlaybackType.podcastEpisode` carries.
    var isPodcast: Bool { kind == .episode || kind == .sample }
    /// The episode's id when a podcast is loaded, a sample's minted id included.
    var episodeId: String? { isPodcast ? id : nil }

    /// The prefix of the episode id `playPodcastSample` mints, which tells a sample from a real episode.
    static let samplePrefix = "sample-"

    /// The answer for these inputs; nil when nothing is loaded (music with no current track).
    static func resolve(playbackType: LongFormPlaybackType, track: Track?, meta: LongFormNowPlayingMeta?) -> CurrentItem? {
        switch playbackType {
        case .track:
            guard let track else { return nil }
            return CurrentItem(kind: .track, id: track.id, chapter: nil, metadata: Metadata(
                title: track.effectiveTitle, artist: track.artist?.name, albumTitle: track.album?.title,
                coverId: track.album?.coverArt, coverURL: nil))
        case .audiobook(let session):
            return CurrentItem(kind: .audiobook, id: session.bookId, chapter: session.loadedFileIndex,
                               metadata: longForm(meta))
        case .podcastEpisode(_, let episode, _):
            let kind: Kind = episode.id.hasPrefix(samplePrefix) ? .sample : .episode
            return CurrentItem(kind: kind, id: episode.id, chapter: nil, metadata: longForm(meta))
        }
    }

    private static func longForm(_ meta: LongFormNowPlayingMeta?) -> Metadata? {
        meta.map { Metadata(title: $0.title, artist: $0.artist, albumTitle: nil, coverId: nil, coverURL: $0.coverURL) }
    }
}

/// The questions a view asks of "whatever is loaded", answered for nothing loaded too.
extension Optional where Wrapped == CurrentItem {
    /// A podcast or an audiobook is loaded.
    var isLongForm: Bool { self?.isLongForm ?? false }
    /// An audiobook is loaded.
    var isAudiobook: Bool { self?.isAudiobook ?? false }
}
