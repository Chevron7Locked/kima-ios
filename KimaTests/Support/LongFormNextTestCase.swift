import XCTest
@testable import Kima

/// The base of the long-form session tests (ticket 50): the rig, the server's answers and the
/// teardown that keeps a held answer or a save on its way out of the next test.
/// The show "p" plays e2 from the newest-first list [e3, e2, e1], so the list's next row is the OLDER e1 and the
/// server's answer, e3, tells the two apart.
@MainActor
class LongFormNextTestCase: XCTestCase {
    var rigs: [LongFormSessionRig] = []
    private var gates: [ServerGate] = []

    override func tearDown() async throws {
        gates.forEach { $0.open() }   // a handler still blocked on a gate would hold its connection thread
        gates = []
        for r in rigs {
            r.session.stop()
            await r.flushSaves()   // a save still on its way must not land in the next test's requests
        }
        rigs = []
        StubURLProtocol.reset()
    }

    func rig(_ policy: LongFormPolicy = .standard, playing type: LongFormPlaybackType? = nil, queue: [Episode]? = nil,
             currentTime: Double = 20) throws -> LongFormSessionRig {
        let r = try LongFormSessionRig(policy: policy, playing: type, queue: queue, currentTime: currentTime)
        rigs.append(r)
        return r
    }

    /// The server answers "/next" with `next` (status 200 unless `status` says otherwise), the page of older episodes
    /// with `page`, and everything else with an empty body. `gate`, when given, holds the "/next" answer.
    func serve(next: String = NextAnswers.episode("e3"), status: Int = 200, page: String = #"{"episodes":[],"total":0}"#,
               gate: ServerGate? = nil) {
        if let gate { gates.append(gate) }
        StubURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/next") {
                gate?.wait()
                return (status, Data(next.utf8))
            }
            if path.hasSuffix("/episodes") { return (200, Data(page.utf8)) }
            return NextAnswers.other(request)
        }
    }
}
