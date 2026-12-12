import XCTest
@testable import Kima

/// The audiobook page's load: the server's own error text on a first failure, the book kept (and no toast) when a
/// reload fails, and the optimistic progress edits that a failed save rolls back. Seam: `AudiobookDetailViewModel`
/// over `StubURLProtocol`.
@MainActor
final class AudiobookDetailLoadTests: StubHostTestCase {
    override class var hostName: String { "audiobook-detail.test" }

    private static let bookJSON = #"{"id":"b1","title":"the book","author":"a","duration":100}"#
    private static let finishedBookJSON = #"""
    {"id":"b1","title":"the book","author":"a","duration":100,
     "progress":{"currentTime":40,"progress":40,"isFinished":false,"lastPlayedAt":"2026-01-01T00:00:00.000Z"}}
    """#

    private func serve(_ json: String, progressStatus: Int = 200) {
        StubURLProtocol.handler = { req in
            let isProgress = req.url?.path.hasSuffix("/progress") == true
            if isProgress { return (progressStatus, Data(#"{"success":true}"#.utf8)) }
            return (200, Data(json.utf8))
        }
    }

    // MARK: - Load

    func testALoadShowsTheBook() async {
        serve(Self.bookJSON)
        let vm = AudiobookDetailViewModel()
        await vm.load(id: "b1", client: client)
        XCTAssertEqual(vm.audiobook?.title, "the book")
        XCTAssertEqual(paths, ["/api/audiobooks/b1"])
    }

    func testAFailedFirstLoadShowsTheErrorsOwnText() async {
        StubURLProtocol.handler = { _ in (500, Data()) }
        let vm = AudiobookDetailViewModel()
        await vm.load(id: "b1", client: client)
        var expected = ""
        do { _ = try await client.getAudiobook(id: "b1") } catch { expected = error.localizedDescription }
        XCTAssertFalse(expected.isEmpty)
        XCTAssertEqual(vm.phase.failureText, expected)
        XCTAssertNil(vm.audiobook)
    }

    func testARetryAfterAFailedLoadShowsTheBook() async {
        StubURLProtocol.handler = { _ in (500, Data()) }
        let vm = AudiobookDetailViewModel()
        await vm.load(id: "b1", client: client)
        serve(Self.bookJSON)
        await vm.load(id: "b1", client: client)
        XCTAssertEqual(vm.audiobook?.id, "b1")
    }

    func testAFailedReloadKeepsTheBookAndSaysNothing() async {
        serve(Self.bookJSON)
        let vm = AudiobookDetailViewModel()
        await vm.load(id: "b1", client: client)
        StubURLProtocol.handler = { _ in (500, Data()) }
        await vm.load(id: "b1", client: client)
        XCTAssertEqual(vm.audiobook?.title, "the book")
        XCTAssertNil(vm.phase.failureText)
    }

    // MARK: - Progress edits

    func testResetShowsNoProgressAtOnceAndReturnsWhatItReplaced() async throws {
        serve(Self.finishedBookJSON)
        let vm = AudiobookDetailViewModel()
        await vm.load(id: "b1", client: client)
        let replaced = try await vm.resetProgress(client: client)
        XCTAssertEqual(replaced?.currentTime, 40)
        XCTAssertNil(vm.audiobook?.progress)
    }

    func testAFailedResetPutsTheProgressBack() async {
        serve(Self.finishedBookJSON, progressStatus: 500)
        let vm = AudiobookDetailViewModel()
        await vm.load(id: "b1", client: client)
        do {
            _ = try await vm.resetProgress(client: client)
            XCTFail("the failed save did not throw")
        } catch {}
        XCTAssertEqual(vm.audiobook?.progress?.currentTime, 40)
    }

    func testMarkCompleteShowsTheFinishedBook() async throws {
        serve(Self.bookJSON)
        let vm = AudiobookDetailViewModel()
        await vm.load(id: "b1", client: client)
        _ = try await vm.markComplete(client: client)
        XCTAssertEqual(vm.audiobook?.progress?.isFinished, true)
        XCTAssertEqual(vm.audiobook?.progress?.currentTime, 100)
    }

    func testAFailedMarkCompleteRestoresTheBook() async {
        serve(Self.bookJSON, progressStatus: 500)
        let vm = AudiobookDetailViewModel()
        await vm.load(id: "b1", client: client)
        _ = try? await vm.markComplete(client: client)
        XCTAssertNil(vm.audiobook?.progress)
    }

    func testRestoreShowsTheEarlierProgressAndAFailedRestoreRollsBack() async throws {
        serve(Self.finishedBookJSON)
        let vm = AudiobookDetailViewModel()
        await vm.load(id: "b1", client: client)
        let before = try await vm.resetProgress(client: client)
        try await vm.restoreProgress(before, client: client)
        XCTAssertEqual(vm.audiobook?.progress?.currentTime, 40)

        serve(Self.finishedBookJSON, progressStatus: 500)
        _ = try? await vm.restoreProgress(nil, client: client)
        XCTAssertEqual(vm.audiobook?.progress?.currentTime, 40, "the failed undo was not rolled back")
    }

    func testEditsBeforeTheBookLoadsDoNothing() async throws {
        serve(Self.bookJSON)
        let vm = AudiobookDetailViewModel()
        let replaced = try await vm.markComplete(client: client)
        XCTAssertNil(replaced)
        XCTAssertNil(vm.audiobook)
        XCTAssertTrue(paths.isEmpty)
    }
}
