import XCTest
@testable import Kima

/// The shared posture for suites that write real logins: snapshot the simulator's login and
/// stored address, start every test from nothing (no credentials, no stored address), hard-
/// assert Keychain writability (no environment-dependent skips), and put
/// everything back afterwards. `StubURLProtocol.reset()` runs on both ends so HTTP state can
/// never leak across suites that share the process. Main-actor so subclasses' setUp overrides
/// inherit that isolation (the sign-in view models under test are @MainActor).
@MainActor
class KeychainLoginTestCase: XCTestCase {
    private var savedLogin = KeychainLoginSnapshot()

    override func setUpWithError() throws {
        StubURLProtocol.reset()
        savedLogin = KeychainLoginSnapshot()
        UserDefaults.standard.removeObject(forKey: ServerURLStore.key)   // snapshot holds the real address
        let probe = KimaServer(baseURL: URL(string: "https://keychain-probe.invalid")!)
        XCTAssertTrue(KeychainStore.setCredential("probe", for: KeychainStore.apiKey, server: probe),
                      "Keychain writes must work in the test host; these tests never skip on the environment")
        XCTAssertTrue(KeychainStore.clearCredentials())
    }

    /// XCTest prefers an async `tearDown` over the sync one, so this is the single teardown
    /// path for every subclass. Subclasses that leave background loops running stop them in
    /// `quiesce()`; the HTTP-state reset and login restore below then run last, so no stray
    /// request can land after the wipe or outlive the suite.
    override func tearDown() async throws {
        await quiesce()
        StubURLProtocol.reset()
        savedLogin.restore()
    }

    /// Stores `server` as the signed-in address with a live access token and no refresh token, so a 401
    /// propagates instead of looping.
    func signIn(to server: KimaServer, token: String = "live-token") {
        UserDefaults.standard.set(server.baseURL.absoluteString, forKey: ServerURLStore.key)
        XCTAssertTrue(KeychainStore.setCredential(token, for: KeychainStore.accessToken, server: server))
    }

    /// Hook for suites that start loops: stop what you started here and let in-flight requests
    /// settle. Runs before the reset and restore; does nothing by default.
    func quiesce() async {}
}
