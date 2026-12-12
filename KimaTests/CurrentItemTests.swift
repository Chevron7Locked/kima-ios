import XCTest
@testable import Kima

/// What is loaded (ticket 56): one answer per kind (track, audiobook, episode, sample), the two metadata sources
/// merged into it, and nothing when nothing is. The controller's answer is read through the same resolver.
@MainActor
final class CurrentItemTests: XCTestCase {

    private func controller() -> PlaybackController {
        PlaybackController(server: KimaServer(baseURL: URL(string: "http://test.local")!), engine: PlaybackEngine())
    }

    private let meta = LongFormNowPlayingMeta(title: "t", artist: "a", coverURL: URL(string: "http://x/cv.jpg"))

    // MARK: - Per kind

    func testNothingLoadedIsNoItem() {
        XCTAssertNil(controller().currentItem)
    }

    func testATrackIsTheItemWithItsTrackId() throws {
        let c = controller()
        c.seedQueue([try Track.fixture("a")])
        XCTAssertEqual(c.currentItem?.kind, .track)
        XCTAssertEqual(c.currentItem?.id, "a")
        XCTAssertNil(c.currentItem?.chapter)
    }

    func testAnEpisodeIsTheItemWithItsEpisodeId() throws {
        let c = controller()
        let ep = try Episode.fixture("e1")
        c.playbackType = .podcastEpisode(podcastId: "p", episode: ep, queue: [ep])
        XCTAssertEqual(c.currentItem?.kind, .episode)
        XCTAssertEqual(c.currentItem?.id, "e1")
    }

    func testASampleIsTheEpisodeCarryingTheMintedId() throws {
        let c = controller()
        let ep = try Episode.fixture(PlaybackController.podcastSampleEpisodeId(for: "100"))
        c.playbackType = .podcastEpisode(podcastId: "100", episode: ep, queue: [ep])
        XCTAssertEqual(c.currentItem?.kind, .sample)
        XCTAssertEqual(c.currentItem?.id, "sample-100")
    }

    func testAnAudiobookIsTheBookAndItsLoadedFileIsTheChapter() {
        let c = controller()
        let book = BookSession(bookId: "b1", totalDuration: 200, files: [
            AudiobookTrack(index: 1, startOffset: 0, duration: 100),
            AudiobookTrack(index: 2, startOffset: 100, duration: 100)], loadedFileIndex: 2)
        c.playbackType = .audiobook(book)
        XCTAssertEqual(c.currentItem?.kind, .audiobook)
        XCTAssertEqual(c.currentItem?.id, "b1")
        XCTAssertEqual(c.currentItem?.chapter, 2)
    }

    func testAnotherChapterOfTheSameBookIsAnotherItem() {
        var book = BookSession(bookId: "b1", totalDuration: 200, files: [
            AudiobookTrack(index: 1, startOffset: 0, duration: 100),
            AudiobookTrack(index: 2, startOffset: 100, duration: 100)], loadedFileIndex: 1)
        let first = CurrentItem.resolve(playbackType: .audiobook(book), track: nil, meta: meta)
        _ = book.advanceFile()
        let second = CurrentItem.resolve(playbackType: .audiobook(book), track: nil, meta: meta)
        XCTAssertNotEqual(first, second)
    }

    // MARK: - Kind questions

    func testLongFormIsEveryKindButTheTrack() throws {
        let ep = try Episode.fixture("e1")
        let sample = try Episode.fixture("\(CurrentItem.samplePrefix)1")
        let kinds: [(LongFormPlaybackType, Track?, longForm: Bool, audiobook: Bool)] = [
            (.track, try Track.fixture("a"), false, false),
            (.audiobook(.singleFile()), nil, true, true),
            (.podcastEpisode(podcastId: "p", episode: ep, queue: [ep]), nil, true, false),
            (.podcastEpisode(podcastId: "1", episode: sample, queue: [sample]), nil, true, false),
        ]
        for (type, track, longForm, audiobook) in kinds {
            let item = CurrentItem.resolve(playbackType: type, track: track, meta: nil)
            XCTAssertEqual(item.isLongForm, longForm, "\(type)")
            XCTAssertEqual(item.isAudiobook, audiobook, "\(type)")
        }
        XCTAssertFalse(CurrentItem?.none.isLongForm, "no item is not long-form")
    }

    // MARK: - The metadata, merged

    func testATrackSpeaksFromItsTrack() throws {
        let track = try JSONDecoder().decode(Track.self, from: Data(
            #"{"id":"a","title":"song","duration":100,"artist":{"id":"r","name":"band"},"album":{"id":"al","title":"disc","coverArt":"cov"}}"#.utf8))
        let item = CurrentItem.resolve(playbackType: .track, track: track, meta: meta)
        XCTAssertEqual(item?.metadata?.title, "song", "the track wins; the long-form meta is ignored on music")
        XCTAssertEqual(item?.metadata?.artist, "band")
        XCTAssertEqual(item?.metadata?.albumTitle, "disc")
        XCTAssertEqual(item?.metadata?.coverId, "cov")
        XCTAssertNil(item?.metadata?.coverURL)
    }

    func testLongFormSpeaksFromItsMeta() throws {
        let ep = try Episode.fixture("e1")
        let item = CurrentItem.resolve(playbackType: .podcastEpisode(podcastId: "p", episode: ep, queue: [ep]),
                                       track: try Track.fixture("stale"), meta: meta)
        XCTAssertEqual(item?.metadata?.title, "t", "the meta wins; a stale track is ignored on long-form")
        XCTAssertEqual(item?.metadata?.artist, "a")
        XCTAssertEqual(item?.metadata?.coverURL, meta.coverURL)
        XCTAssertNil(item?.metadata?.coverId)
        XCTAssertEqual(item?.id, "e1")
    }

    // MARK: - Episode id and speed

    func testOnlyAPodcastKindHasAnEpisodeId() throws {
        let ep = try Episode.fixture("e1")
        let sample = try Episode.fixture("\(CurrentItem.samplePrefix)1")
        let podcast = LongFormPlaybackType.podcastEpisode(podcastId: "p", episode: ep, queue: [ep])
        XCTAssertEqual(CurrentItem.resolve(playbackType: podcast, track: nil, meta: nil)?.episodeId, "e1")
        let samplePlay = LongFormPlaybackType.podcastEpisode(podcastId: "1", episode: sample, queue: [sample])
        XCTAssertEqual(CurrentItem.resolve(playbackType: samplePlay, track: nil, meta: nil)?.episodeId, "\(CurrentItem.samplePrefix)1")
        XCTAssertNil(CurrentItem.resolve(playbackType: .audiobook(.singleFile()), track: nil, meta: nil)?.episodeId)
        XCTAssertNil(CurrentItem.resolve(playbackType: .track, track: try Track.fixture("a"), meta: nil)?.episodeId)
    }

    func testALongFormItemWithoutATrackIsAnActiveSession() throws {
        let c = controller()
        XCTAssertFalse(c.isActive)
        let ep = try Episode.fixture("e1")
        c.playbackType = .podcastEpisode(podcastId: "p", episode: ep, queue: [ep])
        XCTAssertTrue(c.isActive, "the lock screen's controls answer for a podcast that has no current track")
    }

    func testTheSpeedIsTheSpeedOfTheKindThatPlays() throws {
        let c = controller()
        c.audiobookSpeed = 1.25
        c.podcastSpeed = 1.5
        XCTAssertEqual(c.currentSpeed, 1.0, "nothing loaded plays at 1")
        c.seedQueue([try Track.fixture("a")])
        XCTAssertEqual(c.currentSpeed, 1.0, "music has no speed setting")
        c.playbackType = .audiobook(.singleFile())
        XCTAssertEqual(c.currentSpeed, 1.25)
        let ep = try Episode.fixture("e1")
        c.playbackType = .podcastEpisode(podcastId: "p", episode: ep, queue: [ep])
        XCTAssertEqual(c.currentSpeed, 1.5)
    }

    func testLongFormWithoutMetaIsAnItemWithNothingToShow() throws {
        let item = CurrentItem.resolve(playbackType: .audiobook(.singleFile(bookId: "b")), track: nil, meta: nil)
        XCTAssertEqual(item?.id, "b")
        XCTAssertNil(item?.metadata)
    }

    func testAnItemWhoseCoverArrivesLaterIsAnotherAnswer() throws {
        let bare = try Track.fixture("a")
        let covered = try JSONDecoder().decode(Track.self, from: Data(
            #"{"id":"a","title":"a","duration":100,"album":{"id":"al","title":"al","coverArt":"cov"}}"#.utf8))
        XCTAssertNotEqual(CurrentItem.resolve(playbackType: .track, track: bare, meta: nil),
                          CurrentItem.resolve(playbackType: .track, track: covered, meta: nil))
    }
}
