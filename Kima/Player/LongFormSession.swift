import Foundation

// MARK: - Long-form session (GLOSSARY)
// The playback session when it holds an audiobook or a podcast episode. What an entry point says about a
// session is a `LongFormSession` value: what plays, how it shows, where it resumes, and the policy it runs
// under: the request to start one. `PlaybackController.beginLongForm` (+LongFormSession) does the one setup
// all three entry points share. An audiobook's `BookSession` (its files and the one loaded) is a case of the
// session's `playbackType`, unchanged.

/// What a long-form session may do. A sample (ADR 0002) is main playback with three exceptions, and they are
/// held here and nowhere else: every guard asks one of these three questions instead of testing for a sample.
enum LongFormPolicy: Equatable, Sendable {
    /// A real audiobook or a real episode: it saves its progress, is marked finished and plays what comes next.
    case standard
    /// The first-episode teaser of a not-followed show (its Apple id).
    case sample(itunesId: String)

    /// Exception 1: a sample saves no progress (so it runs no progress timer or resign observer either).
    var savesProgress: Bool { !isSample }

    /// Exception 2: a sample marks nothing finished when it ends.
    var marksFinished: Bool { !isSample }

    /// Exception 3: nothing plays after a sample (no next-episode lookup, no warm-up of one).
    var playsAfter: Bool { !isSample }

    private var isSample: Bool { sampleItunesId != nil }

    /// The Apple id a sample streams its snippet under; nil for a real item. Identity, not an exception.
    var sampleItunesId: String? {
        if case .sample(let itunesId) = self { return itunesId }
        return nil
    }
}

/// What differs between the entry points (`playAudiobook`, `playPodcastEpisode`, `playPodcastSample`): the rest of
/// the setup is `beginLongForm`'s. The next-episode advance continues a session and so does not make one.
struct LongFormSession {
    /// The audiobook (with its `BookSession`) or the episode and its list.
    let playbackType: LongFormPlaybackType
    /// The lock screen, mini player and CarPlay card.
    let meta: LongFormNowPlayingMeta
    /// Saves this session's progress and asks what plays next.
    let client: KimaAPIClient
    /// Seconds to start at: into the book, or into the episode.
    let resumeAt: Double
    var policy: LongFormPolicy = .standard
}
