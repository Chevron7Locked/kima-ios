import XCTest
@testable import Kima

/// ADR 0002: a sample is main playback with three exceptions, one test each, driven through the session the entry
/// point built; and a real episode started after a sample has none of them (ticket 49). The next-episode answer
/// itself is PodcastNextEpisodeTests'.
@MainActor
final class LongFormSampleTests: LongFormSessionTestCase {

    private func progressRequests() -> [URLRequest] {
        StubURLProtocol.requests.filter { $0.url?.path.contains("/progress") == true }
    }

    private func lookups() -> [String] { requestedPaths.filter { $0.hasSuffix("/next") } }

    /// Paused at `time`: what a save at this moment would send.
    private func pause(at time: Double, _ c: PlaybackController) {
        c.scriptedEngine.show(EngineScene(status: .paused))
        c.scriptedEngine.at(time)
    }

    // MARK: The three exceptions

    func testASampleSavesNoProgress() async throws {
        let c = try controller()
        try await start(.sample, on: c)
        pause(at: 600, c)
        c.longFormSession?.saveProgress()
        await waitUntil(absenceWindow, message: "a progress save went out", expectTimeout: true) { !progressRequests().isEmpty }
    }

    func testASampleMarksNothingFinishedWhenItEnds() async throws {
        let c = try controller(nextBody: Self.nextIsE2(progress: 0))
        try await start(.sample, on: c)
        c.handlePodcastEpisodeEnded(autoplay: false)
        XCTAssertNil(c.longFormSession?.finishedItemId)
        await waitUntil(absenceWindow, message: "a progress save went out", expectTimeout: true) { !progressRequests().isEmpty }
    }

    func testNothingPlaysAfterASample() async throws {
        let c = try controller(nextBody: Self.nextIsE2(progress: 0))
        try await start(.sample, on: c)
        c.handlePodcastEpisodeEnded(autoplay: false)
        await waitUntil(absenceWindow, message: "the server was asked what comes next", expectTimeout: true) { !lookups().isEmpty }
        XCTAssertEqual(playingId(c), "sample-100")
        XCTAssertFalse(c.scriptedEngine.wantsPlayback, "it paused at the end instead")
    }

    func testNothingIsWarmedForAfterASample() async throws {
        let c = try controller(nextBody: Self.nextIsE2(progress: 0))
        try await start(.sample, on: c)
        c.prefetchNextStream()
        await waitUntil(absenceWindow, message: "the next episode was looked up", expectTimeout: true) {
            !lookups().isEmpty || c.scriptedEngine.preparedStreams.last != nil
        }
    }

    // MARK: A real episode after a sample

    func testARealEpisodeAfterASampleSavesItsProgress() async throws {
        let c = try controller()
        try await start(.sample, on: c)
        try await start(.episode, on: c)
        XCTAssertEqual(c.longFormSession?.policy, .standard)
        XCTAssertFalse(c.ownsSampleSession(of: "100"))
        pause(at: 600, c)
        c.longFormSession?.saveProgress()
        await waitUntil(message: "the episode's position was saved") { !progressRequests().isEmpty }
    }

    func testARealEpisodeAfterASampleIsMarkedFinishedAndPlaysTheNext() async throws {
        let c = try controller(nextBody: Self.nextIsE2(progress: 0))
        try await start(.sample, on: c)
        try await start(.episode, on: c)
        c.handlePodcastEpisodeEnded(autoplay: false)
        XCTAssertEqual(c.longFormSession?.finishedItemId, "e1")
        await waitUntil(message: "the next episode plays") { playingId(c) == "e2" }
        await waitUntil(message: "the finished save went out") {
            StubURLProtocol.bodies.contains { String(decoding: $0, as: UTF8.self).contains(#""isFinished":true"#) }
        }
    }

    func testARealEpisodeAfterASampleWarmsTheNextEpisode() async throws {
        let c = try controller(nextBody: Self.nextIsE2(progress: 0))
        try await start(.sample, on: c)
        try await start(.episode, on: c)
        c.prefetchNextStream()
        await waitUntil(message: "the next episode was looked up") { !lookups().isEmpty }
    }

    func testARealEpisodeAfterASampleRunsTheProgressTimer() async throws {
        let time = ManualClock()
        let c = try controller()
        c.longFormSettings = .init(clock: time.clock, notifications: NotificationCenter())
        try await start(.sample, on: c)
        try await start(.episode, on: c)
        await waitUntil(message: "the timer is asleep") { time.sleepers(for: .seconds(15)) == 1 }
    }

    // MARK: The next episode continues the session

    func testTheNextEpisodeContinuesTheSessionWithoutStartingAnother() async throws {
        let c = try controller(nextBody: Self.nextIsE2(progress: 77))
        let client = KimaAPIClient.stubbed()
        try await start(.episode, on: c, client: client)
        let session = c.longFormSession
        c.handlePodcastEpisodeEnded(autoplay: false)
        await waitUntil(message: "the next episode plays") { playingId(c) == "e2" }
        XCTAssertEqual(c.longFormSession?.lastSavedTime, 77)
        await waitUntil(message: "the load carries the start position") { c.scriptedEngine.pendingSeek == 77 }
        XCTAssertEqual(c.longFormNowPlayingMeta?.title, "e2")
        XCTAssertEqual(c.longFormNowPlayingMeta?.artist, "show", "the show's name carries over")
        XCTAssertEqual(c.longFormSession?.finishedItemId, "e1", "the finished episode's mark is kept so its save is not undone")
        XCTAssertTrue(c.longFormSession === session, "the session continues, with its client, policy and timer")
        XCTAssertTrue(c.longFormSession?.client === client)
        XCTAssertEqual(c.longFormSession?.policy, .standard)
        guard case .podcastEpisode(_, _, let queue) = c.playbackType else { return XCTFail("not an episode") }
        XCTAssertEqual(queue.map(\.id), ["e1", "e2"], "the list playback started from carries over")
    }
}
