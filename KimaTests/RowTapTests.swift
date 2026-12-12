import XCTest
@testable import Kima

/// The one row-tap decision (ticket 57): each page hands its ownership rule and its actions to
/// the controller, and what a tap does is decided beside the hero dispatch, never on the page.
/// The rules differ per page because the data differs; each is pinned owned and unowned. The
/// rule is pure (`RowTapRule.action`), so most of this needs no controller; the adapter tests
/// prove the three outcomes reach the right action. Identity dispatches (ADR 0001).
@MainActor
final class RowTapTests: XCTestCase {

    private func album(id: String? = "al1", title: String? = "Real Album") -> TrackAlbumRef {
        TrackAlbumRef(id: id, title: title, coverArt: nil)
    }

    // MARK: - Album rule: missing or unowned previews

    func testOwnedAlbumOwnedTrackPlays() {
        XCTAssertEqual(RowTapRule.album(isMissing: false, albumIsOwned: true).action(isCurrent: false), .play)
    }

    func testMissingTrackOnOwnedAlbumPreviews() {
        XCTAssertEqual(RowTapRule.album(isMissing: true, albumIsOwned: true).action(isCurrent: false), .preview)
    }

    func testPresentTrackOnUnownedAlbumPreviews() {
        XCTAssertEqual(RowTapRule.album(isMissing: false, albumIsOwned: false).action(isCurrent: false), .preview)
    }

    func testMissingTrackOnUnownedAlbumPreviews() {
        XCTAssertEqual(RowTapRule.album(isMissing: true, albumIsOwned: false).action(isCurrent: false), .preview)
    }

    /// Album and artist rows keep their pre-ticket behaviour: an owned row replays the queue
    /// from itself even when it is the current one. Only Discover toggles.
    func testOwnedAlbumRowPlaysEvenWhenCurrent() {
        XCTAssertEqual(RowTapRule.album(isMissing: false, albumIsOwned: true).action(isCurrent: true), .play)
    }

    // MARK: - Artist rule: no album, no id, no title or "Unknown Album" previews

    func testArtistTrackWithARealAlbumPlays() {
        XCTAssertEqual(RowTapRule.artist(album: album()).action(isCurrent: false), .play)
    }

    func testArtistTrackWithNilAlbumPreviews() {
        XCTAssertEqual(RowTapRule.artist(album: nil).action(isCurrent: false), .preview)
    }

    func testArtistTrackWithNoAlbumIdPreviews() {
        XCTAssertEqual(RowTapRule.artist(album: album(id: nil)).action(isCurrent: false), .preview)
    }

    func testArtistTrackWithNoAlbumTitlePreviews() {
        XCTAssertEqual(RowTapRule.artist(album: album(title: nil)).action(isCurrent: false), .preview)
    }

    /// The server's placeholder compares as data, title-case: a lowercased spelling is a real
    /// album as far as the rule goes.
    func testArtistTrackOnTheUnknownAlbumPlaceholderPreviews() {
        XCTAssertEqual(RowTapRule.artist(album: album(title: "Unknown Album")).action(isCurrent: false), .preview)
        XCTAssertEqual(RowTapRule.artist(album: album(title: "unknown album")).action(isCurrent: false), .play)
    }

    func testOwnedArtistRowPlaysEvenWhenCurrent() {
        XCTAssertEqual(RowTapRule.artist(album: album()).action(isCurrent: true), .play)
    }

    // MARK: - Browse rule: a preview link makes the row a control

    func testBrowseTrackWithAPreviewLinkPreviews() {
        XCTAssertEqual(RowTapRule.browse(previewUrl: "https://cdn.test/clip.mp3").action(isCurrent: false), .preview)
    }

    func testBrowseTrackWithoutAPreviewLinkDoesNothing() {
        XCTAssertEqual(RowTapRule.browse(previewUrl: nil).action(isCurrent: false), .inert)
    }

    /// An empty link is still a link: web's `track.previewUrl` check and the page's old
    /// `previewUrl.map` both treat a present string as present.
    func testBrowseTrackWithAnEmptyLinkStillPreviews() {
        XCTAssertEqual(RowTapRule.browse(previewUrl: "").action(isCurrent: false), .preview)
    }

    // MARK: - Discover rule: the current row toggles, any other plays

    func testDiscoverCurrentRowToggles() {
        XCTAssertEqual(RowTapRule.discover.action(isCurrent: true), .toggleCurrent)
    }

    func testDiscoverOtherRowPlays() {
        XCTAssertEqual(RowTapRule.discover.action(isCurrent: false), .play)
    }

    // MARK: - What a row shows: previews

    func testPreviewsFollowsEachPagesOwnershipRule() {
        XCTAssertTrue(RowTapRule.album(isMissing: true, albumIsOwned: true).previews)
        XCTAssertFalse(RowTapRule.album(isMissing: false, albumIsOwned: true).previews)
        XCTAssertTrue(RowTapRule.artist(album: nil).previews)
        XCTAssertFalse(RowTapRule.artist(album: album()).previews)
        XCTAssertTrue(RowTapRule.browse(previewUrl: "x").previews)
        XCTAssertFalse(RowTapRule.browse(previewUrl: nil).previews)
        XCTAssertFalse(RowTapRule.discover.previews)
    }

    // MARK: - The dispatch: which action runs

    /// Records which of the page's actions ran.
    private struct Taps { var played = 0, previewed = 0 }

    private func tap(_ c: PlaybackController, _ rule: RowTapRule, id: String) -> Taps {
        var taps = Taps()
        c.handleRowTap(rule, trackId: id, play: { taps.played += 1 }, preview: { taps.previewed += 1 })
        return taps
    }

    /// Discover's non-current row: plays, and leaves the held session alone. The hero, featured
    /// and crate rows build their tap in one function (`DiscoverView.pickRow`) that calls this
    /// dispatch; no test renders a row, so the three sites are covered through that shared call.
    func testNonCurrentDiscoverRowPlaysAndLeavesTheSessionAlone() throws {
        let c = PlaybackController.stubbed()
        c.play(tracks: [try Track.fixture("a")], startAt: 0)
        c.engine.status = .paused
        c.engine.wantsPlayback = false

        let taps = tap(c, .discover, id: "z")

        XCTAssertEqual(taps.played, 1)
        XCTAssertEqual(taps.previewed, 0)
        XCTAssertFalse(c.engine.wantsPlayback, "a play action is the page's: the dispatch must not resume the held session")
    }

    /// The current row, paused: the tap resumes in place and the page's play never runs.
    func testCurrentDiscoverRowResumesWhenPaused() throws {
        let c = PlaybackController.stubbed()
        c.play(tracks: [try Track.fixture("a")], startAt: 0)
        c.engine.status = .paused
        c.engine.wantsPlayback = false
        let requests = c.playRequestCount

        let taps = tap(c, .discover, id: "a")

        XCTAssertEqual(taps.played, 0)
        XCTAssertEqual(taps.previewed, 0)
        XCTAssertTrue(c.engine.wantsPlayback, "a paused current row must resume")
        XCTAssertEqual(c.playRequestCount, requests, "resuming is not a new play request")
    }

    /// The current row while audible: the same tap pauses (display and dispatch agree).
    func testCurrentDiscoverRowPausesWhileAudible() throws {
        let c = PlaybackController.stubbed()
        c.play(tracks: [try Track.fixture("a")], startAt: 0)
        c.engine.wantsPlayback = true
        c.engine.applyTimeControlStatus(.playing)

        let taps = tap(c, .discover, id: "a")

        XCTAssertEqual(taps.played, 0)
        XCTAssertFalse(c.engine.wantsPlayback, "an audible current row must pause")
    }

    /// The fetch overlap (ADR 0001): bytes on the way is audible, so a current row shows pause
    /// through it and its tap must pause the fetch too, as the hero does.
    func testCurrentDiscoverRowPausesWhileFetching() throws {
        let c = PlaybackController.stubbed()
        c.play(tracks: [try Track.fixture("a")], startAt: 0)
        c.engine.wantsPlayback = true
        c.engine.status = .loading

        let taps = tap(c, .discover, id: "a")

        XCTAssertEqual(taps.played, 0)
        XCTAssertFalse(c.engine.wantsPlayback, "a current row mid-fetch must pause the fetch")
    }

    /// Nothing holds the session: any Discover row plays.
    func testDiscoverRowPlaysWhenNothingIsCurrent() {
        let taps = tap(PlaybackController.stubbed(), .discover, id: "a")

        XCTAssertEqual(taps.played, 1)
        XCTAssertEqual(taps.previewed, 0)
    }

    func testUnownedAlbumRowRunsThePreviewNotThePlay() {
        let taps = tap(PlaybackController.stubbed(), .album(isMissing: true, albumIsOwned: true), id: "a")

        XCTAssertEqual(taps.previewed, 1)
        XCTAssertEqual(taps.played, 0)
    }

    func testOwnedArtistRowRunsThePlayNotThePreview() {
        let taps = tap(PlaybackController.stubbed(), .artist(album: album()), id: "a")

        XCTAssertEqual(taps.played, 1)
        XCTAssertEqual(taps.previewed, 0)
    }

    /// A preview row never toggles main playback, even when its id is the current track.
    func testPreviewRowOnTheCurrentTrackStillPreviewsAndLeavesMainPlaybackAlone() throws {
        let c = PlaybackController.stubbed()
        c.play(tracks: [try Track.fixture("a")], startAt: 0)
        c.engine.status = .paused
        c.engine.wantsPlayback = false

        let taps = tap(c, .artist(album: nil), id: "a")

        XCTAssertEqual(taps.previewed, 1)
        XCTAssertFalse(c.engine.wantsPlayback)
    }

    func testBrowseRowWithoutALinkRunsNothing() {
        let taps = tap(PlaybackController.stubbed(), .browse(previewUrl: nil), id: "a")

        XCTAssertEqual(taps.played, 0)
        XCTAssertEqual(taps.previewed, 0)
    }
}
