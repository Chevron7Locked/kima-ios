import XCTest
@testable import Kima

/// The answer to "what plays next" asked when an episode became ready (ticket 50), kept for ten minutes and used
/// at the end. Same seam as LongFormSessionNextTests.
@MainActor
final class LongFormSessionLookupTests: LongFormNextTestCase {

    // MARK: The answer asked when the episode became ready

    func testTheEndUsesTheAnswerAskedWhenTheEpisodeWasReady() async throws {
        serve()
        let r = try rig()
        _ = await r.session.nextEpisodeLookup(podcastId: "p", episodeId: "e2").value
        serve(next: "{}", status: 500)   // offline by the time the episode ends
        await r.session.episodeEnded(autoplay: false).value
        XCTAssertEqual(r.played, ["e3"])
        XCTAssertEqual(r.nextAsks.count, 1)
    }

    func testAskingAgainWhileTheFirstIsFreshIsOneAsk() async throws {
        serve()
        let r = try rig()
        let first = r.session.nextEpisodeLookup(podcastId: "p", episodeId: "e2")
        let second = r.session.nextEpisodeLookup(podcastId: "p", episodeId: "e2")
        _ = await (first.value, second.value)
        XCTAssertEqual(r.nextAsks.count, 1)
    }

    func testAnAnswerOlderThanTenMinutesIsAskedAgain() async throws {
        serve()
        let r = try rig()
        _ = await r.session.nextEpisodeLookup(podcastId: "p", episodeId: "e2").value
        r.time.advance(by: .seconds(599))
        _ = await r.session.nextEpisodeLookup(podcastId: "p", episodeId: "e2").value
        XCTAssertEqual(r.nextAsks.count, 1, "asked again inside ten minutes")
        r.time.advance(by: .seconds(2))
        _ = await r.session.nextEpisodeLookup(podcastId: "p", episodeId: "e2").value
        XCTAssertEqual(r.nextAsks.count, 2)
    }

    func testAFailedAskIsAskedAgain() async throws {
        serve(next: "{}", status: 500)
        let r = try rig()
        let first = await r.session.nextEpisodeLookup(podcastId: "p", episodeId: "e2").value
        XCTAssertTrue(first.isUnknown)
        await waitUntil(message: "the lookup took the failure") { r.session.nextLookup?.failed == true }
        serve()
        let second = await r.session.nextEpisodeLookup(podcastId: "p", episodeId: "e2").value
        XCTAssertEqual(r.nextAsks.count, 2)
        guard case .next(let episode) = second else { return XCTFail("the second ask did not answer") }
        XCTAssertEqual(episode.id, "e3")
    }

    func testAnEarlyAnswerGoneStaleIsAskedAgainAtTheEnd() async throws {
        serve()
        let r = try rig()
        _ = await r.session.nextEpisodeLookup(podcastId: "p", episodeId: "e2").value
        r.time.advance(by: .seconds(601))
        serve(next: NextAnswers.episode("e9"))
        await r.session.episodeEnded(autoplay: false).value
        XCTAssertEqual(r.played, ["e9"], "used an answer older than ten minutes")
        XCTAssertEqual(r.nextAsks.count, 2)
    }

    func testAnOlderRealAnswerBeatsAFailedAskAtTheEnd() async throws {
        serve()
        let r = try rig()
        _ = await r.session.nextEpisodeLookup(podcastId: "p", episodeId: "e2").value
        await waitUntil(message: "the lookup holds its answer") { r.session.nextLookup?.answer != nil }
        r.time.advance(by: .seconds(601))
        serve(next: "{}", status: 500)
        await r.session.episodeEnded(autoplay: false).value
        XCTAssertEqual(r.played, ["e3"], "the list's row beat an answer the server gave earlier")
    }

    func testAnEarlyAskStillOnItsWayIsNotAskedTwice() async throws {
        let gate = ServerGate()
        serve(gate: gate)
        let r = try rig()
        _ = r.session.nextEpisodeLookup(podcastId: "p", episodeId: "e2")
        let chosen = r.session.episodeEnded(autoplay: false)
        await waitUntil(message: "waiting on the early ask") { r.time.sleepers(for: .seconds(3)) == 1 }
        r.time.advance(by: .seconds(3))
        await chosen.value
        XCTAssertEqual(r.played, ["e1"])
        XCTAssertEqual(r.nextAsks.count, 1, "waited for a second ask after the first was too slow")
        gate.open()
        await waitUntil(message: "the early ask's answer moved playback") { r.played == ["e1", "e3"] }
    }

    func testAnAskForAnotherEpisodeIsNotUsed() async throws {
        serve()
        let r = try rig()
        _ = await r.session.nextEpisodeLookup(podcastId: "p", episodeId: "e1").value
        serve(next: NextAnswers.episode("e9"))
        await r.session.episodeEnded(autoplay: false).value
        XCTAssertEqual(r.played, ["e9"])
    }

}
