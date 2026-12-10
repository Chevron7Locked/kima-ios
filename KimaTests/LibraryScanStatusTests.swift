import XCTest
@testable import Kima

/// Ticket 31: a 404 on `GET /library/scan/status/:jobId` means the scan ended (server 1.13.1 removes
/// a finished job as it is read; web `useScanStatus` reads it completed). The rule lives in the one
/// status read both pollers share, so it is pinned there and through each poller.
@MainActor
final class LibraryScanStatusTests: XCTestCase {
    /// The first-run model under test, if any: stopped before the request record is reset, so a
    /// poll still in flight cannot land in the next test's reads.
    private var firstRunModel: SyncProgressViewModel?
    /// Reads of a failing status route to wait for: more than one, so "keeps polling" is shown.
    private let repeatedReads = 5

    override func setUp() { StubURLProtocol.reset() }
    override func tearDown() async throws {
        firstRunModel?.stop()
        firstRunModel = nil
        try await Task.sleep(for: .milliseconds(50))   // lets a request already past cancel land first
        StubURLProtocol.reset()
    }

    private func statusReads() -> Int {
        StubURLProtocol.requests.filter { $0.url?.path.contains("/library/scan/status/") == true }.count
    }

    /// The scan starts with job 7; the status route answers `status`.
    private func serve(status: Int, body: String = #"{"error":"Job not found"}"#) {
        StubURLProtocol.handler = { request in
            if request.url?.path.hasSuffix("/library/scan") == true {
                return (200, Data(#"{"jobId":"7"}"#.utf8))
            }
            return (status, Data(body.utf8))
        }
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

    // MARK: the More tab

    func testA404EndsTheMoreTabSyncAsDoneWithNoFailureText() async {
        serve(status: 404)
        let sync = LibrarySyncModel(pollInterval: .milliseconds(1))
        sync.start(client: .stubbed())
        await waitUntil(message: "the sync never left the running states") { !sync.isRunning }

        XCTAssertEqual(sync.state, .done)
        XCTAssertEqual(statusReads(), 1, "a finished scan is read once, not polled on")
    }

    func testTenFailedReadsInARowStillFailTheMoreTabSync() async {
        serve(status: 500, body: "{}")
        let sync = LibrarySyncModel(pollInterval: .milliseconds(1))
        sync.start(client: .stubbed())
        await waitUntil(message: "the sync never gave up") { !sync.isRunning }

        XCTAssertEqual(sync.state, .failed("lost contact with the server. the scan may still be running"))
        XCTAssertEqual(statusReads(), 10)
    }

    // MARK: the first-run screen

    private func firstRun() -> SyncProgressViewModel {
        SyncProgressViewModel(server: KimaServer(baseURL: URL(string: "https://stub.test")!),
                              pollInterval: .milliseconds(1), makeClient: { _ in .stubbed() })
    }

    func testA404EndsTheFirstRunScanAsCompleted() async {
        serve(status: 404)
        let vm = firstRun()
        firstRunModel = vm
        vm.start()
        await waitUntil(message: "the first-run scan never completed") { vm.phase == .completed }

        XCTAssertEqual(statusReads(), 1)
    }

    func testA500KeepsTheFirstRunScanPolling() async {
        serve(status: 500, body: "{}")
        let vm = firstRun()
        firstRunModel = vm
        vm.start()
        await waitUntil(message: "the poll never repeated") { self.statusReads() >= self.repeatedReads }

        XCTAssertEqual(vm.phase, .scanning(jobId: "7", progress: 0))
    }
}
