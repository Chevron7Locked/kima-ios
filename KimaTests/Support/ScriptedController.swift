import Foundation
@testable import Kima

extension PlaybackController {
    /// A controller on the scripted engine (`scriptedEngine` to script it): no audio at all, no sync hook, stream
    /// tickets from `StubURLProtocol`. The engine's state is what the test shows and plays, and a load lands in
    /// `scriptedEngine.loads`. The default of a test that does not need real audio. `orderSeed` seeds the shuffle
    /// (nil: the system's generator).
    @MainActor
    static func scripted(baseURL: String = "https://stub.test", orderSeed: UInt64? = nil) -> PlaybackController {
        let c = PlaybackController(server: KimaServer(baseURL: URL(string: baseURL)!), engine: ScriptedEngine(),
                                   orderGenerator: SeededGenerator.forOrder(seed: orderSeed))
        c.syncHook = nil
        // Load paths ask the stream source for playable URLs (ticket 13); wire one to the stub
        // transport so mint-and-load behavior works as it did through `apiClient`. The client's
        // host is always stub.test — only the controller's server shapes the stream URLs.
        c.streamSource = StreamSource(server: c.server, client: .stubbed())
        return c
    }

    /// `scripted` whose stream tickets come from the stub, so a load mints one and reaches the engine without a
    /// server: a test can watch which track the controller loads (`scriptedEngine.loads`). The caller resets
    /// `StubURLProtocol` in tearDown. `baseURL` is the stream host: a test that needs a load to stay pending (a host
    /// that never answers, as `https://192.0.2.1`) passes it.
    @MainActor
    static func scriptedLoading(baseURL: String = "https://stub.test", orderSeed: UInt64? = nil) -> PlaybackController {
        StubURLProtocol.handler = { _ in (200, Data(#"{"ticket":"t","expiresIn":14400}"#.utf8)) }
        return scripted(baseURL: baseURL, orderSeed: orderSeed)
    }

    /// The scripted engine behind a `scripted()` controller.
    var scriptedEngine: ScriptedEngine {
        guard let scripted = engine as? ScriptedEngine else { fatalError("this controller's engine is not scripted") }
        return scripted
    }
}
