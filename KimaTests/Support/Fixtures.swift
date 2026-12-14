import Foundation
import XCTest
@testable import Kima

extension Track {
    /// A minimal 100-second track whose title is its id.
    static func fixture(_ id: String) throws -> Track {
        try JSONDecoder().decode(Track.self, from: Data(#"{"id":"\#(id)","title":"\#(id)","duration":100}"#.utf8))
    }

    /// The same track filed under an album whose title is its id (membership tests).
    static func fixture(_ id: String, albumId: String) throws -> Track {
        try JSONDecoder().decode(Track.self, from: Data(
            #"{"id":"\#(id)","title":"\#(id)","duration":100,"album":{"id":"\#(albumId)","title":"\#(albumId)"}}"#.utf8))
    }

    /// The same track credited to an artist ref (artist-membership tests). Built in code, so
    /// id-less and name-only refs — the cases the artist page's fallback exists for — are easy.
    static func fixture(_ id: String, artist: TrackArtistRef) -> Track {
        Track(id: id, title: id, duration: 100, artist: artist)
    }
}

extension TrackArtistRef {
    /// A credited artist stub with both fields settable (nil = the server omitted it).
    static func ref(id: String?, name: String?) -> TrackArtistRef {
        TrackArtistRef(id: id, name: name)
    }
}

/// The `"progress"` member of an episode or audiobook that left off at `time` seconds, with its leading comma; empty
/// for none.
func progressJSONMember(_ time: Double?) -> String {
    guard let time else { return "" }
    return #","progress":{"currentTime":\#(time),"progress":10,"isFinished":false,"lastPlayedAt":"2026-01-01T00:00:00Z"}"#
}

extension Episode {
    /// A minimal 30-minute episode whose title is its id; `progress` is where it left off.
    static func fixture(_ id: String, progress: Double? = nil) throws -> Episode {
        try JSONDecoder().decode(Episode.self, from: Data(
            #"{"id":"\#(id)","title":"\#(id)","duration":1800,"publishedAt":"2026-01-01T00:00:00Z"\#(progressJSONMember(progress))}"#.utf8))
    }
}

extension PodcastPreview {
    /// A show preview that is not followed, with a cover.
    static func fixture(title: String = "Show", author: String = "A", coverUrl: String? = "cv") throws -> PodcastPreview {
        let cover = coverUrl.map { #","coverUrl":"\#($0)""# } ?? ""
        return try JSONDecoder().decode(PodcastPreview.self, from: Data(
            #"{"title":"\#(title)","author":"\#(author)"\#(cover),"isSubscribed":false}"#.utf8))
    }
}

extension XCTestCase {
    func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(json.utf8))
    }

    /// Lists podcast `id`'s episodes oldest first, for this test only.
    func sortOldestFirst(podcast id: String) {
        let key = PodcastDetailViewModel.sortKey(id)
        UserDefaults.standard.set(PodcastEpisodeSort.oldest.rawValue, forKey: key)
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: key) }
    }
}
