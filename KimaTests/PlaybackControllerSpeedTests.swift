import XCTest
@testable import Kima

/// The controller says what speed is wanted and the engine holds it (ticket 54): a load carries it, a change of
/// the saved speed of the playing kind reaches the engine, and nothing else does. Seam: the controller's public
/// speed interface and `engine.speed`; the engine's own rule (a speed never starts playback) is in
/// PlaybackEngineSpeedTests.
@MainActor
final class PlaybackControllerSpeedTests: LongFormSessionTestCase {

    private func restoreSavedSpeedsAfterTheTest() {
        let keys = ["kima.speed.audiobook", "kima.speed.podcast"]
        let saved = keys.map { UserDefaults.standard.object(forKey: $0) }
        addTeardownBlock {
            for (key, value) in zip(keys, saved) { UserDefaults.standard.set(value, forKey: key) }
        }
    }

    func testAChangeToTheSavedSpeedOfTheKindThatPlaysReachesTheEngine() async throws {
        let c = try controller()
        c.audiobookSpeed = 1.5
        c.podcastSpeed = 1.25
        try await start(.episode, on: c)
        await waitUntil(message: "the load carries the podcast speed") { c.scriptedEngine.speed == 1.25 }
        c.podcastSpeed = 1.75
        XCTAssertEqual(c.scriptedEngine.speed, 1.75)
    }

    func testAChangeToTheSavedSpeedOfTheOtherKindLeavesTheEngineAlone() async throws {
        let c = try controller()
        c.podcastSpeed = 1.25
        try await start(.episode, on: c)
        await waitUntil(message: "the load carries the podcast speed") { c.scriptedEngine.speed == 1.25 }
        c.audiobookSpeed = 2
        XCTAssertEqual(c.scriptedEngine.speed, 1.25)
    }

    func testTheSpeedPickerSavesAndAppliesTheSpeedOfTheKindThatPlays() async throws {
        restoreSavedSpeedsAfterTheTest()
        let c = try controller()
        try await start(.audiobook, on: c)
        c.setLongFormSpeed(1.75)
        XCTAssertEqual(c.audiobookSpeed, 1.75)
        XCTAssertEqual(c.scriptedEngine.speed, 1.75)
        XCTAssertEqual(UserDefaults.standard.float(forKey: "kima.speed.audiobook"), 1.75)
    }

    func testMusicLoadsAtNormalSpeedAfterALongFormItem() async throws {
        let c = try controller()
        c.podcastSpeed = 1.5
        try await start(.episode, on: c)
        await waitUntil(message: "the episode loads at its speed") { c.scriptedEngine.speed == 1.5 }
        c.play(tracks: [try Track.fixture("t1")], startAt: 0)
        await waitUntil(message: "the track's load resets the speed") { c.scriptedEngine.speed == 1 }
    }
}
