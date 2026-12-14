import XCTest
@testable import Kima

/// A cancel answered 200 is not proof the row is gone. Lidarr may still hold the
/// album (`deleted:false`), so the list is re-read, as the web client does after its delete.
@MainActor
final class ActiveDownloadsCancelTests: XCTestCase {
    override func tearDown() { StubURLProtocol.reset() }

    private func job(_ id: String) -> String {
        #"{"id":"\#(id)","subject":"artist - \#(id)","type":"album","status":"processing","createdAt":"2026-12-10T00:00:00Z"}"#
    }

    /// A server holding `held` ids: a DELETE for a held id answers `deleted:false` and keeps the
    /// row; any other DELETE answers `deleted:true` and drops it. Active reads list what remains.
    private func serve(rows: [String], held: Set<String>) {
        nonisolated(unsafe) var remaining = rows
        StubURLProtocol.handler = { [job] req in
            let path = req.url?.path ?? ""
            if req.httpMethod == "DELETE", path.hasPrefix("/api/downloads/") {
                let id = String(path.dropFirst("/api/downloads/".count))
                if held.contains(id) { return (200, Data(#"{"success":true,"deleted":false}"#.utf8)) }
                remaining.removeAll { $0 == id }
                return (200, Data(#"{"success":true,"deleted":true}"#.utf8))
            }
            if path.hasSuffix("/notifications/downloads/active") {
                return (200, Data("[\(remaining.map(job).joined(separator: ","))]".utf8))
            }
            if path.hasSuffix("/downloads/failed") { return (200, Data("[]".utf8)) }
            return (404, Data())
        }
    }

    private func loaded(_ client: KimaAPIClient) async -> ActiveDownloadsViewModel {
        let vm = ActiveDownloadsViewModel()
        await vm.initialLoad(client: client)
        return vm
    }

    func testACancelLidarrHoldsLeavesTheRowThere() async {
        serve(rows: ["a", "b"], held: ["a"])
        let client = KimaAPIClient.stubbed()
        let vm = await loaded(client)
        await vm.cancelDownload(id: "a", client: client, toast: ToastCenter())
        XCTAssertEqual(vm.downloads.map(\.id), ["a", "b"])
    }

    func testACancelTheServerCompletedRemovesTheRow() async {
        serve(rows: ["a", "b"], held: [])
        let client = KimaAPIClient.stubbed()
        let vm = await loaded(client)
        await vm.cancelDownload(id: "a", client: client, toast: ToastCenter())
        XCTAssertEqual(vm.downloads.map(\.id), ["b"])
    }

    func testCancelAllWithOneHeldRowLeavesOnlyThatRow() async {
        serve(rows: ["a", "b", "c"], held: ["b"])
        let client = KimaAPIClient.stubbed()
        let vm = await loaded(client)
        await vm.cancelAll(client: client, toast: ToastCenter())
        XCTAssertEqual(vm.downloads.map(\.id), ["b"])
    }

    func testAFirstLoadTheTaskCancelledIsNotShownAsAnError() async {
        StubURLProtocol.handler = { _ in (500, Data()) }
        let client = KimaAPIClient.stubbed()
        let vm = ActiveDownloadsViewModel()
        let task = Task { await vm.initialLoad(client: client) }
        task.cancel()
        await task.value
        XCTAssertNil(vm.error, "leaving the screen mid-load shows no error")
        XCTAssertTrue(vm.isLoading, "the page stays on its spinner until the next screen loads it again")
    }

    func testAFirstLoadThatFailsShowsTheError() async {
        StubURLProtocol.handler = { _ in (500, Data()) }
        let vm = ActiveDownloadsViewModel()
        await vm.initialLoad(client: KimaAPIClient.stubbed())
        XCTAssertNotNil(vm.error)
        XCTAssertTrue(vm.downloads.isEmpty)
    }

    func testAFailedPollKeepsTheListAndShowsNoError() async {
        serve(rows: ["a"], held: [])
        let client = KimaAPIClient.stubbed()
        let vm = await loaded(client)
        StubURLProtocol.handler = { _ in (500, Data()) }
        await vm.cancelDownload(id: "zzz", client: client, toast: ToastCenter())   // ends in a re-read that fails
        XCTAssertEqual(vm.downloads.map(\.id), ["a"])
        XCTAssertNil(vm.error)
    }
}
