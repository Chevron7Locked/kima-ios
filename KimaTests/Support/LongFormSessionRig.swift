import Foundation
import XCTest
@testable import Kima

/// A long-form session on its own, as its seam shows it (ticket 50): a manual clock, a private notification center,
/// the stub client, and a stand-in for the player that the session reads (`reading`) and whose intents it carries
/// out the way the controller does (an episode that plays becomes what is playing, on a new load). No controller, no
/// engine, no real time: every wait is for something the session did.
@MainActor
final class LongFormSessionRig {
    let time = ManualClock()
    let center = NotificationCenter()
    private(set) var intents: [LongFormIntent] = []
    /// What the session reads of the player.
    var reading: LongFormReading
    private(set) var session: LongFormSession!

    /// The middle episode of `queue` (default: e3, e2, e1, newest first) of the show "p" playing at `currentTime`,
    /// unless `playbackType` says otherwise.
    init(policy: LongFormPolicy = .standard, playing playbackType: LongFormPlaybackType? = nil,
         queue: [Episode]? = nil, currentTime: Double = 0, nextDeadline: Duration = .seconds(3),
         client: KimaAPIClient = .stubbed()) throws {
        let list = try queue ?? ["e3", "e2", "e1"].map { try Episode.fixture($0) }
        let type = playbackType ?? .podcastEpisode(podcastId: "p", episode: list[list.count / 2], queue: list)
        reading = LongFormReading(playbackType: type, itemId: Self.itemId(of: type), status: .playing, isPlaying: true,
                                  isLoadPending: false, currentTime: currentTime, loadEpoch: 1)
        session = LongFormSession(
            client: client, policy: policy,
            settings: .init(clock: time.clock, nextDeadline: nextDeadline, notifications: center),
            reading: { [weak self] in self?.reading },
            onIntent: { [weak self] in self?.carryOut($0) })
    }

    /// The player does what the session asked: an episode that plays is the playing one, on a new load.
    private func carryOut(_ intent: LongFormIntent) {
        intents.append(intent)
        if case .playEpisode(let podcastId, let episode, let queue, _) = intent {
            reading.playbackType = .podcastEpisode(podcastId: podcastId, episode: episode, queue: queue)
            reading.itemId = episode.id
            reading.loadEpoch += 1
        }
    }

    private static func itemId(of type: LongFormPlaybackType) -> String? {
        switch type {
        case .track: return nil
        case .audiobook(let book): return book.bookId
        case .podcastEpisode(_, let episode, _): return episode.id
        }
    }

    /// The episodes asked to play, in order.
    var played: [String] {
        intents.compactMap { if case .playEpisode(_, let episode, _, _) = $0 { return episode.id } else { return nil } }
    }

    var stops: Int { intents.filter { if case .stop = $0 { return true } else { return false } }.count }

    /// Something else starts playing: another episode, on a new load.
    func startOther(_ id: String) throws {
        let episode = try Episode.fixture(id)
        reading.playbackType = .podcastEpisode(podcastId: "p", episode: episode, queue: [episode])
        reading.itemId = id
        reading.loadEpoch += 1
    }

    /// Wait until every save sent so far has reached the server: the chain runs them in order, so a marker behind
    /// them is the end of them all. After this, "no save was sent" is a fact, not a wait that ran out.
    func flushSaves() async { await session.flushed() }

    /// Let what already waits on the main queue and the main actor run: a notification observer hops through both,
    /// so after this a resign that was going to save has saved (or been dropped).
    func drainMain() async {
        for _ in 0..<3 {
            await withCheckedContinuation { continuation in DispatchQueue.main.async { continuation.resume() } }
            await Task.yield()
        }
    }

    /// The progress saves the server has seen, as (path, body).
    var saves: [(path: String, body: [String: Any])] {
        zip(StubURLProtocol.requests, StubURLProtocol.bodies).compactMap { request, body in
            guard let path = request.url?.path, path.hasSuffix("/progress") else { return nil }
            return (path, (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:])
        }
    }

    /// The "what plays after this episode" asks the server has seen.
    var nextAsks: [String] { StubURLProtocol.requests.compactMap { $0.url?.path }.filter { $0.hasSuffix("/next") } }
}

extension LongFormSession {
    /// Returns once every save sent so far has reached the server: the chain runs them in order, so a marker behind
    /// them is the end of them all. After this, "no save was sent" is a fact, not a wait that ran out.
    func flushed() async {
        await withCheckedContinuation { continuation in
            enqueue { continuation.resume() }
        }
    }
}

/// An answer the server holds back until the test lets it go (the stub handler blocks its connection thread on it).
final class ServerGate: @unchecked Sendable {
    private let semaphore = DispatchSemaphore(value: 0)
    func open() { semaphore.signal() }
    func wait() { semaphore.wait() }
}

enum NextAnswers {
    /// The server's answer to "what plays after this episode": `id`.
    static func episode(_ id: String) -> String {
        #"""
        {"podcast":{"id":"p","title":"Show","coverUrl":null},
         "episode":{"id":"\#(id)","title":"\#(id)","duration":900,"publishedAt":"2026-01-03T00:00:00Z","coverUrl":null,"progress":null}}
        """#
    }
    static let endOfShow = #"{"episode":null}"#
    /// The server's answer to a progress save. A save the client cannot read counts as a failed one, so a stub that
    /// answers progress saves answers with this.
    static let progressSaved = #"{"success":true}"#

    /// The answer to a request that is not a "next" ask: a progress save is saved, anything else is empty.
    static func other(_ request: URLRequest) -> (status: Int, body: Data) {
        let saved = request.url?.path.hasSuffix("/progress") == true
        return (200, Data((saved ? progressSaved : "{}").utf8))
    }
}
