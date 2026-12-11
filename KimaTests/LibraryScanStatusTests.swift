import XCTest
@testable import Kima

/// Ticket 31: a 404 on `GET /library/scan/status/:jobId` means the scan ended (server 1.13.1 removes
/// a finished job as it is read; web `useScanStatus` reads it completed). The rule lives in the one
/// status read the scan job polls through; what the job does with each answer is `ScanJobTests`'.
@MainActor
final class LibraryScanStatusTests: XCTestCase {
    override func setUp() { StubURLProtocol.reset() }
    override func tearDown() { StubURLProtocol.reset() }

    /// The status route answers `status`.
    private func serve(status: Int, body: String = #"{"error":"Job not found"}"#) {
        StubURLProtocol.handler = { _ in (status, Data(body.utf8)) }
    }

    // MARK: the shared read

    func testA404StatusReadIsACompletedScan() async throws {
        serve(status: 404)
        let status = try await KimaAPIClient.stubbed().libraryScanStatus(jobId: "7")
        XCTAssertEqual(status.status, "completed")
        XCTAssertEqual(status.progress, 100)
    }

    func testA500StatusReadStillThrows() async {
        serve(status: 500, body: "{}")
        do {
            _ = try await KimaAPIClient.stubbed().libraryScanStatus(jobId: "7")
            XCTFail("a 500 must not read as a scan outcome")
        } catch APIError.http(let status, _) {
            XCTAssertEqual(status, 500)
        } catch {
            XCTFail("expected APIError.http(500), got \(error)")
        }
    }

    func testATransportErrorStillThrows() async {
        do {
            _ = try await KimaAPIClient.offline().libraryScanStatus(jobId: "7")
            XCTFail("offline must not read as a scan outcome")
        } catch APIError.network {
        } catch {
            XCTFail("expected APIError.network, got \(error)")
        }
    }
}
