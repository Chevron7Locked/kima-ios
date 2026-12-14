import XCTest
@testable import Kima

/// Base for a view-model test over `StubURLProtocol` on a host of its own. A subclass overrides `hostName`; the
/// base serves the client pointed at that host, the paths requested through it (stray requests from earlier tests'
/// cancelled tasks land on other hosts, so they cannot shift an assertion) and the reset in `tearDown`, of the
/// stub record and of any request `HeldURLProtocol` parked.
@MainActor
class StubHostTestCase: XCTestCase {

    /// A name unique to the subclass.
    class var hostName: String { "stub-host.test" }

    var host: URL { URL(string: "https://\(Self.hostName)")! }
    var client: KimaAPIClient { .stubbed(baseURL: host) }

    /// The paths requested through `client`, in order.
    var paths: [String] {
        StubURLProtocol.requests.filter { $0.url?.host == host.host }.compactMap { $0.url?.path }
    }

    override func tearDown() {
        StubURLProtocol.reset()
        HeldURLProtocol.reset()
        super.tearDown()
    }
}
