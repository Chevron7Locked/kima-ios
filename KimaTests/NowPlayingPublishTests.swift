import XCTest
import MediaPlayer
@testable import Kima

/// The lock screen publishes what you hear (ticket 03, ADR 0001): the published playback state
/// derives from `transportDisplayState`, never a bare engine-identity read. One seam — drive the
/// engine truth on the controller, run the publish, read back the real system value. The build-20
/// bug's last surviving surface was here: during a fetch window the lock screen offered play
/// while a tap paused.
@MainActor
final class NowPlayingPublishTests: XCTestCase {

    private func controller() -> PlaybackController {
        PlaybackController.scripted(baseURL: "http://test.local")
    }

    /// The music track every state test stages, so the publish path has a session to speak for.
    private func seededMusic() throws -> PlaybackController {
        let c = controller()
        c.seedQueue([try Track.fixture("a")])
        return c
    }

    /// The podcast session both long-form tests stage: one episode holding the session, with the
    /// lock-screen metadata a real load would set.
    private func seededPodcast() throws -> PlaybackController {
        let c = controller()
        let ep = try Episode.fixture("ep1")
        c.playbackType = .podcastEpisode(podcastId: "sh1", episode: ep, queue: [ep])
        c.longFormNowPlayingMeta = LongFormNowPlayingMeta(title: "seed one", artist: "seed station", coverURL: nil)
        return c
    }

    /// Published state is process-global, and an earlier class's controller may still owe it one publish (a change
    /// is published one main-actor turn after it, and a publish re-arms for the next). A few turns drain that chain
    /// (the count is a margin, not a measured minimum); then start from a blank lock screen.
    override func setUp() async throws {
        for _ in 0..<5 { await Task.yield() }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    /// Published state is process-global; clear it so this class can't leak a session into others.
    override nonisolated func tearDown() {
        MainActor.assumeIsolated {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState = .stopped
        }
        super.tearDown()
    }

    // MARK: - Fetch window (the bug)

    /// A session fetching its sound bytes publishes playing — the lock screen and Control Center
    /// show pause, matching the tap that will stop the fetch. The bare is-playing read published
    /// paused here: play offered while a tap paused.
    func testFetchWindowPublishesPlaying() async throws {
        let c = try seededMusic()
        c.scriptedEngine.show(EngineScene(status: .buffering, wantsPlayback: true))
        await c.lockScreenSettled()
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .playing)
    }

    /// The fetch window shows pause but does not run the clock: no sound is out yet, so the
    /// published rate stays zero — the scrubber holds its position instead of drifting and snapping.
    func testFetchWindowFreezesPositionWhileShowingPause() async throws {
        let c = try seededMusic()
        c.scriptedEngine.show(EngineScene(status: .loading, wantsPlayback: true))
        await c.lockScreenSettled()
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .playing)
        let rate = MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double
        XCTAssertEqual(rate, 0.0)
    }

    // MARK: - The rest of the display states, published honestly

    /// Sound out: playing — the pause glyph a tap will honor.
    func testAudiblePublishesPlaying() async throws {
        let c = try seededMusic()
        c.scriptedEngine.show(.playing)
        await c.lockScreenSettled()
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .playing)
        let rate = MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate] as? Double
        XCTAssertEqual(rate, 1.0)   // the clock runs only when sound is
    }

    /// A paused session publishes paused: the lock screen offers play, and a tap resumes.
    func testPausedSessionPublishesPaused() async throws {
        let c = try seededMusic()
        c.scriptedEngine.show(EngineScene(status: .paused))
        await c.lockScreenSettled()
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .paused)
    }

    /// A resting session publishes stopped — the silent tail named by ticket 01's derivation reads
    /// as what it is, not as a paused transport. The old two-valued publish could not say this.
    func testStoppedSessionPublishesStopped() async throws {
        let c = try seededMusic()
        c.scriptedEngine.show(EngineScene(status: .paused))
        await c.lockScreenSettled()
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .paused)
        c.scriptedEngine.show(.stopped)   // staged, playback not wanted
        await c.lockScreenSettled()
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .stopped)
    }

    /// A dead item publishes the play affordance: the system offers no retry glyph, and a tap on
    /// play retries through `togglePlayPause`'s precedence — honest without pretending otherwise.
    func testErroredItemPublishesPlayAffordance() async throws {
        let c = try seededMusic()
        c.scriptedEngine.show(EngineScene(status: .error, audioError: "stream died"))
        await c.lockScreenSettled()
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .paused)
    }

    /// An ended interruption publishes the play affordance: a tap starts sound, never auto-resumes —
    /// the same reading `EngineStatus.blocked` promises in-app.
    func testBlockedPublishesPlayAffordance() async throws {
        let c = try seededMusic()
        c.scriptedEngine.show(EngineScene(status: .blocked))
        await c.lockScreenSettled()
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .paused)
    }

    // MARK: - Long-form (podcast / audiobook path)

    /// The long-form branch publishes from the same derived value: a podcast episode fetching its
    /// sound shows pause on the lock screen too — the surface where build 20's mislabel lived.
    func testPodcastFetchWindowPublishesPlaying() async throws {
        let c = try seededPodcast()
        c.scriptedEngine.show(EngineScene(status: .buffering, wantsPlayback: true))
        await c.lockScreenSettled()
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .playing)
    }

    /// Long-form pause stays paused on the lock screen — the fetch fix must not read a resting
    /// podcast as playing.
    func testPodcastPausedPublishesPaused() async throws {
        let c = try seededPodcast()
        c.scriptedEngine.show(EngineScene(status: .paused))
        await c.lockScreenSettled()
        XCTAssertEqual(MPNowPlayingInfoCenter.default().playbackState, .paused)
    }

    // MARK: - What the lock screen says (the current item's metadata)

    private func info() -> [String: Any]? { MPNowPlayingInfoCenter.default().nowPlayingInfo }

    /// Music speaks from the track: title, artist and album.
    func testMusicPublishesItsTrackMetadata() async throws {
        let c = controller()
        let track = try JSONDecoder().decode(Track.self, from: Data(
            #"{"id":"a","title":"song","duration":100,"artist":{"id":"r","name":"band"},"album":{"id":"al","title":"disc"}}"#.utf8))
        c.seedQueue([track])
        await c.lockScreenSettled()
        XCTAssertEqual(info()?[MPMediaItemPropertyTitle] as? String, "song")
        XCTAssertEqual(info()?[MPMediaItemPropertyArtist] as? String, "band")
        XCTAssertEqual(info()?[MPMediaItemPropertyAlbumTitle] as? String, "disc")
    }

    /// Long-form speaks from its own meta, not from a stale track.
    func testLongFormPublishesItsMetaNotAStaleTrack() async throws {
        let c = controller()
        c.seedQueue([try Track.fixture("stale")])
        let ep = try Episode.fixture("ep1")
        c.playbackType = .podcastEpisode(podcastId: "sh1", episode: ep, queue: [ep])
        c.longFormNowPlayingMeta = LongFormNowPlayingMeta(title: "seed one", artist: "seed station", coverURL: nil)
        await c.lockScreenSettled()
        XCTAssertEqual(info()?[MPMediaItemPropertyTitle] as? String, "seed one")
        XCTAssertEqual(info()?[MPMediaItemPropertyArtist] as? String, "seed station")
    }

    /// The published rate is the speed of the kind that plays: a podcast at its own, a book at its own.
    func testPublishedRateFollowsTheKindsSpeed() async throws {
        let c = try seededPodcast()
        c.podcastSpeed = 1.5
        c.audiobookSpeed = 1.25
        c.scriptedEngine.show(.playing)
        await c.lockScreenSettled()
        XCTAssertEqual(info()?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 1.5)
        c.playbackType = .audiobook(.singleFile())
        await c.lockScreenSettled()
        XCTAssertEqual(info()?[MPNowPlayingInfoPropertyPlaybackRate] as? Double, 1.25)
    }

    // MARK: - The 1 Hz tick

    /// A playing music session whose clock the test holds: the publish for the play has happened, and a marker key
    /// sits in the published info, so a later publish (which replaces the whole dictionary) shows as the marker gone.
    private func playingWithMarker(clock: @escaping () -> CFTimeInterval) async throws -> PlaybackController {
        let c = try seededMusic()
        c.nowPlaying?.now = clock
        c.scriptedEngine.show(.playing)
        await c.lockScreenSettled()
        mark()
        return c
    }

    private func mark() {
        var published = info() ?? [:]
        published["test-marker"] = true
        MPNowPlayingInfoCenter.default().nowPlayingInfo = published
    }

    private var marked: Bool { info()?["test-marker"] != nil }

    /// While playing, the 1 s tick has nothing to say until 5 s have passed since the last position push: the
    /// system advances the time itself from the published rate. After 5 s the tick pushes the position again.
    func testTicksWhilePlayingPublishNothingUntilFiveSecondsPass() async throws {
        var clock: CFTimeInterval = 100
        let c = try await playingWithMarker { clock }
        for second in 1...4 {
            clock = 100 + Double(second)
            c.scriptedEngine.tick(at: Double(second))
        }
        XCTAssertTrue(marked, "four ticks inside 5 s must not republish")
        clock = 105.5
        c.scriptedEngine.tick(at: 5.5)
        XCTAssertFalse(marked, "the tick after 5 s republishes")
        XCTAssertEqual(info()?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double, 5.5)
    }

    /// A pause, a seek and an item change are not ticks: each publishes at once, inside the 5 s.
    func testPauseSeekAndItemChangePublishAtOnceInsideTheFiveSeconds() async throws {
        let c = controller()
        c.seedQueue([try Track.fixture("a"), try Track.fixture("b")])
        c.nowPlaying?.now = { 100 }
        c.scriptedEngine.show(.playing)
        await c.lockScreenSettled()

        mark()
        c.scriptedEngine.tick(at: 1)
        XCTAssertTrue(marked)
        c.movePlayhead(to: 30)
        await c.lockScreenSettled()
        XCTAssertFalse(marked, "a seek publishes at once")

        mark()
        c.seedCursor(at: 1)
        await c.lockScreenSettled()
        XCTAssertFalse(marked, "an item change publishes at once")

        mark()
        c.scriptedEngine.show(EngineScene(status: .paused))
        await c.lockScreenSettled()
        XCTAssertFalse(marked, "a pause publishes at once")
    }
}
