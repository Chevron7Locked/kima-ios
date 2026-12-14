import XCTest
@testable import Kima

/// GET /whats-new/update-status's shape: the about section's server row.
final class ServerUpdateStatusTests: XCTestCase {
    func testUpdateStatus() throws {
        let status = try JSONDecoder().decode(ServerUpdateStatus.self, from: Data(
            #"{"enabled":true,"current":"1.12.0","latest":"1.13.0","hasUpdate":true,"lastCheckedAt":null}"#.utf8))
        XCTAssertTrue(status.hasUpdate)
        XCTAssertEqual(status.latest, "1.13.0")
        let off = try JSONDecoder().decode(ServerUpdateStatus.self, from: Data(
            #"{"enabled":false,"current":"1.12.0","latest":null,"hasUpdate":false,"lastCheckedAt":null}"#.utf8))
        XCTAssertNil(off.latest)
    }
}
