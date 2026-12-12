import XCTest
@testable import Kima

/// What the activity sheet's history and imports tabs load and clear: the lists, each tab's own failure line, the
/// list kept when a reload fails, and the optimistic clear that comes back with a toast when the server says no.
/// Seam: `ActivityStore` over `StubURLProtocol`.
@MainActor
final class ActivityStoreLoadTests: StubHostTestCase {
    override class var hostName: String { "activity-store.test" }

    private static func historyJSON(_ ids: [String]) -> Data {
        let rows = ids.map {
            #"{"id":"\#($0)","subject":"Low - \#($0)","type":"album","status":"completed","error":null,"createdAt":"2026-12-01T00:00:00Z","completedAt":null}"#
        }
        return Data("[\(rows.joined(separator: ","))]".utf8)
    }

    private static func importJSON(_ ids: [String]) -> Data {
        let rows = ids.map {
            #"{"id":"\#($0)","playlistName":"mix","status":"completed","albumsTotal":1,"albumsCompleted":1,"error":null,"createdAt":"2026-12-01T00:00:00Z"}"#
        }
        return Data("[\(rows.joined(separator: ","))]".utf8)
    }

    private static let ok = Data(#"{"success":true}"#.utf8)

    /// A store whose history already shows `ids`, with the request record cleared for the act.
    private func storeShowing(_ ids: [String]) async -> ActivityStore {
        StubURLProtocol.handler = { _ in (200, Self.historyJSON(ids)) }
        let store = ActivityStore()
        await store.loadHistory(client: client)
        StubURLProtocol.requests = []
        return store
    }

    // MARK: - History load

    func testALoadShowsTheHistory() async {
        StubURLProtocol.handler = { _ in (200, Self.historyJSON(["a", "b"])) }
        let store = ActivityStore()
        await store.loadHistory(client: client)
        XCTAssertEqual(store.history.map(\.id), ["a", "b"])
        XCTAssertEqual(paths, ["/api/notifications/downloads/history"])
    }

    func testAFailedFirstLoadShowsTheTabsOwnLineAndARetryLoads() async {
        StubURLProtocol.handler = { _ in (500, Data()) }
        let store = ActivityStore()
        await store.loadHistory(client: client)
        XCTAssertEqual(store.historyPage.phase.failureText, "couldn't load download history")

        StubURLProtocol.handler = { _ in (200, Self.historyJSON(["a"])) }
        await store.loadHistory(client: client)
        XCTAssertEqual(store.history.map(\.id), ["a"])
    }

    func testAFailedReloadKeepsTheListAndSaysNothing() async {
        let store = await storeShowing(["a", "b"])
        StubURLProtocol.handler = { _ in (500, Data()) }
        await store.loadHistory(client: client)
        XCTAssertEqual(store.history.map(\.id), ["a", "b"])
        XCTAssertNil(store.historyPage.phase.failureText)
    }

    func testAReloadReplacesTheList() async {
        let store = await storeShowing(["a"])
        StubURLProtocol.handler = { _ in (200, Self.historyJSON(["b", "c"])) }
        await store.loadHistory(client: client)
        XCTAssertEqual(store.history.map(\.id), ["b", "c"])
    }

    // MARK: - Clear one

    func testClearingOneRowRemovesItAndPostsItsClear() async {
        let store = await storeShowing(["a", "b", "c"])
        StubURLProtocol.handler = { _ in (200, Self.ok) }
        let toast = ToastCenter()
        await store.clearHistoryItem(id: "b", client: client, toast: toast)
        XCTAssertEqual(store.history.map(\.id), ["a", "c"])
        XCTAssertEqual(paths, ["/api/notifications/downloads/b/clear"])
        XCTAssertNil(toast.current)
    }

    func testAFailedClearPutsTheRowBackWhereItWasAndToasts() async {
        let store = await storeShowing(["a", "b", "c"])
        StubURLProtocol.handler = { _ in (500, Data()) }
        let toast = ToastCenter()
        await store.clearHistoryItem(id: "b", client: client, toast: toast)
        XCTAssertEqual(store.history.map(\.id), ["a", "b", "c"])
        XCTAssertEqual(toast.current?.message, "couldn't remove it. try again.")
        XCTAssertEqual(toast.current?.style, .error)
    }

    func testAClearTheServerRefusesWithSuccessFalseIsAFailureToo() async {
        let store = await storeShowing(["a", "b"])
        StubURLProtocol.handler = { _ in (200, Data(#"{"success":false}"#.utf8)) }
        let toast = ToastCenter()
        await store.clearHistoryItem(id: "a", client: client, toast: toast)
        XCTAssertEqual(store.history.map(\.id), ["a", "b"])
        XCTAssertEqual(toast.current?.message, "couldn't remove it. try again.")
    }

    func testClearingARowThatIsNotShownSendsNothing() async {
        let store = await storeShowing(["a"])
        let toast = ToastCenter()
        await store.clearHistoryItem(id: "gone", client: client, toast: toast)
        XCTAssertTrue(paths.isEmpty)
        XCTAssertEqual(store.history.map(\.id), ["a"])
        XCTAssertNil(toast.current)
    }

    // MARK: - Clear all

    func testClearAllEmptiesTheListAndPostsClearAll() async {
        let store = await storeShowing(["a", "b"])
        StubURLProtocol.handler = { _ in (200, Self.ok) }
        let toast = ToastCenter()
        await store.clearAllHistory(client: client, toast: toast)
        XCTAssertEqual(store.historyPage.phase.loadedValue?.isEmpty, true, "an emptied list is loaded and empty")
        XCTAssertEqual(paths, ["/api/notifications/downloads/clear-all"])
        XCTAssertNil(toast.current)
    }

    func testAFailedClearAllBringsEveryRowBackAndToasts() async {
        let store = await storeShowing(["a", "b"])
        StubURLProtocol.handler = { _ in (500, Data()) }
        let toast = ToastCenter()
        await store.clearAllHistory(client: client, toast: toast)
        XCTAssertEqual(store.history.map(\.id), ["a", "b"])
        XCTAssertEqual(toast.current?.message, "couldn't clear history. try again.")
        XCTAssertEqual(toast.current?.style, .error)
    }

    /// The rows a reload would have written, built the way the client decodes them.
    private func rows(_ ids: [String]) throws -> [DownloadHistoryItem] {
        try JSONDecoder().decode([DownloadHistoryItem].self, from: Self.historyJSON(ids))
    }

    /// Holds the clear request until `release` is signalled, then answers with `status`.
    private func holdClears(until release: DispatchSemaphore, status: Int) {
        StubURLProtocol.handler = { _ in
            release.wait()
            return (status, Data())
        }
    }

    func testAFailedClearDoesNotDoubleARowThatAReloadPutBack() async throws {
        let store = await storeShowing(["a", "b", "c"])
        let release = DispatchSemaphore(value: 0)
        holdClears(until: release, status: 500)
        let toast = ToastCenter()
        let clear = Task { await store.clearHistoryItem(id: "b", client: client, toast: toast) }
        await waitUntil(message: "the clear request starts") { !StubURLProtocol.requests.isEmpty }
        store.historyPage.show(try rows(["a", "b", "c"]))  // a reload landed while the clear was out
        release.signal()
        await clear.value
        XCTAssertEqual(store.history.map(\.id), ["a", "b", "c"], "the row came back twice")
    }

    func testAFailedClearAllKeepsTheFresherListAReloadWrote() async throws {
        let store = await storeShowing(["a", "b"])
        let release = DispatchSemaphore(value: 0)
        holdClears(until: release, status: 500)
        let toast = ToastCenter()
        let clear = Task { await store.clearAllHistory(client: client, toast: toast) }
        await waitUntil(message: "the clear request starts") { !StubURLProtocol.requests.isEmpty }
        store.historyPage.show(try rows(["a", "b", "new"]))
        release.signal()
        await clear.value
        XCTAssertEqual(store.history.map(\.id), ["a", "b", "new"], "the old snapshot overwrote the fresher list")
        XCTAssertEqual(toast.current?.message, "couldn't clear history. try again.")
    }

    // MARK: - Imports

    func testAnImportsLoadShowsTheJobs() async {
        StubURLProtocol.handler = { _ in (200, Self.importJSON(["j1", "j2"])) }
        let store = ActivityStore()
        await store.loadImports(client: client)
        XCTAssertEqual(store.imports.map(\.id), ["j1", "j2"])
        XCTAssertEqual(paths, ["/api/spotify/imports"])
    }

    func testAFailedImportsLoadShowsTheTabsOwnLine() async {
        StubURLProtocol.handler = { _ in (500, Data()) }
        let store = ActivityStore()
        await store.loadImports(client: client)
        XCTAssertEqual(store.importsPage.phase.failureText, "couldn't load imports")
    }

    func testAFailedImportsReloadKeepsTheJobs() async {
        StubURLProtocol.handler = { _ in (200, Self.importJSON(["j1"])) }
        let store = ActivityStore()
        await store.loadImports(client: client)
        StubURLProtocol.handler = { _ in (500, Data()) }
        await store.loadImports(client: client)
        XCTAssertEqual(store.imports.map(\.id), ["j1"])
    }

    func testCancellingAnImportPostsItThenReadsTheListAgain() async {
        StubURLProtocol.handler = { req in
            req.url?.path.hasSuffix("/cancel") == true ? (200, Self.ok) : (200, Self.importJSON(["j1"]))
        }
        let store = ActivityStore()
        await store.cancelImport(id: "j1", client: client)
        XCTAssertEqual(paths, ["/api/spotify/import/j1/cancel", "/api/spotify/imports"])
        XCTAssertEqual(store.imports.map(\.id), ["j1"])
    }

    func testAFailedCancelStillReadsTheListAgain() async {
        StubURLProtocol.handler = { req in
            req.url?.path.hasSuffix("/cancel") == true ? (500, Data()) : (200, Self.importJSON(["j1"]))
        }
        let store = ActivityStore()
        await store.cancelImport(id: "j1", client: client)
        XCTAssertEqual(paths, ["/api/spotify/import/j1/cancel", "/api/spotify/imports"])
    }
}
