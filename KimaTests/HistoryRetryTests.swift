import XCTest
@testable import Kima

/// What a history retry does with the server's answer: the row goes only when the retry started, and a refusal says
/// why in the server's own sentence (ticket 32).
@MainActor
final class HistoryRetryTests: XCTestCase {
    override func setUp() { StubURLProtocol.reset() }
    override func tearDown() { StubURLProtocol.reset() }

    private func row(_ id: String) throws -> DownloadHistoryItem {
        try JSONDecoder().decode(DownloadHistoryItem.self, from: Data("""
        {"id":"\(id)","subject":"Low - Things","type":"album","status":"failed","error":"x",
         "createdAt":"2026-12-01T00:00:00Z","completedAt":null}
        """.utf8))
    }

    /// A store holding one failed row, with the retry answered `status`/`body` and any other path (the history
    /// refetch) answered `history`.
    private func runRetry(_ status: Int, _ body: String, history: String = "[]") async throws
        -> (store: ActivityStore, toast: ToastCenter) {
        StubURLProtocol.handler = { req in
            req.url?.path.hasSuffix("/retry") == true ? (status, Data(body.utf8)) : (200, Data(history.utf8))
        }
        let store = ActivityStore()
        store.history = [try row("job-1")]
        let toast = ToastCenter()
        await store.retry(id: "job-1", client: .stubbed(), toast: toast)
        return (store, toast)
    }

    func testAnEndedDiscoverWeekKeepsTheRowAndSaysWhy() async throws {
        let (store, toast) = try await runRetry(400, #"{"error":"Cannot retry: this Discover week has ended. Retry its unavailable albums from the Discover page."}"#)
        XCTAssertEqual(store.history.map(\.id), ["job-1"])
        XCTAssertEqual(toast.current?.message,
                       "cannot retry: this discover week has ended. retry its unavailable albums from the discover page.")
        XCTAssertEqual(toast.current?.style, .error)
    }

    func testARetryThatDidNotStartKeepsTheRowAndNeverSaysRestarted() async throws {
        let (store, toast) = try await runRetry(200, #"{"success":false,"error":"The disk is full"}"#)
        XCTAssertEqual(store.history.map(\.id), ["job-1"])
        XCTAssertEqual(toast.current?.message, "the disk is full")
        XCTAssertEqual(toast.current?.style, .error)
    }

    func testAFailedRetryWithAReplacementRefetchesHistory() async throws {
        let replacement = #"[{"id":"job-2","subject":"Low - Things","type":"album","status":"failed","error":"The disk is full","createdAt":"2026-12-02T00:00:00Z","completedAt":null}]"#
        let (store, _) = try await runRetry(200, #"{"success":false,"newJobId":"job-2","error":"The disk is full"}"#,
                                     history: replacement)
        XCTAssertEqual(store.history.map(\.id), ["job-2"], "the replacement takes the failed row's place")
    }

    func testARefusalWithAReplacementInItsBodyRefetchesToo() async throws {
        let replacement = #"[{"id":"job-2","subject":"s","type":"album","status":"failed","error":null,"createdAt":"2026-12-02T00:00:00Z","completedAt":null}]"#
        let (store, toast) = try await runRetry(503, #"{"success":false,"newJobId":"job-2","error":"Lidarr could not be reached"}"#,
                                         history: replacement)
        XCTAssertEqual(store.history.map(\.id), ["job-2"])
        XCTAssertEqual(toast.current?.message, "lidarr could not be reached")
    }

    func testAStartedRetryRemovesTheRowAndSaysRestarted() async throws {
        let (store, toast) = try await runRetry(200, #"{"success":true,"newJobId":"x"}"#)
        XCTAssertTrue(store.history.isEmpty)
        XCTAssertEqual(toast.current?.message, "download restarted")
        XCTAssertEqual(toast.current?.style, .success)
    }

    func testAMemberRefusalKeepsTheOperatorOnlyLabel() async throws {
        let (store, toast) = try await runRetry(403, #"{"error":"Downloads are restricted to the operator"}"#)
        XCTAssertEqual(store.history.map(\.id), ["job-1"])
        XCTAssertEqual(toast.current?.message, AcquirePermission.lockedLabel)
    }

    func testAnAnswerWithNoSentenceFallsBackToTryAgain() async throws {
        let (store, toast) = try await runRetry(500, "")
        XCTAssertEqual(store.history.map(\.id), ["job-1"])
        XCTAssertEqual(toast.current?.message, "couldn't retry. try again.")
    }

    func testABlankSentenceFallsBackToTryAgain() async throws {
        let (_, toast) = try await runRetry(200, #"{"success":false,"error":"  "}"#)
        XCTAssertEqual(toast.current?.message, "couldn't retry. try again.")
    }

    func testAReplyWithoutSuccessIsAStart() async throws {
        let (store, toast) = try await runRetry(200, "{}")
        XCTAssertTrue(store.history.isEmpty)
        XCTAssertEqual(toast.current?.message, "download restarted")
    }

    // Ticket 36: a 200 that fetched nothing says why, and only "queued by another user" keeps the row.

    func testARetryAlreadyQueuedByAnotherUserKeepsTheRowAndSaysSo() async throws {
        let (store, toast) = try await runRetry(200, #"{"success":true,"alreadyQueued":true}"#)
        XCTAssertEqual(store.history.map(\.id), ["job-1"], "the other person's download may still fail")
        XCTAssertEqual(toast.current?.message, "already queued by another user")
        XCTAssertEqual(toast.current?.style, .info)
    }

    func testAReplyBothInTheLibraryAndQueuedSaysTheLibraryFirst() async throws {
        let (store, toast) = try await runRetry(200, #"{"success":true,"alreadyInLibrary":true,"alreadyQueued":true}"#)
        XCTAssertTrue(store.history.isEmpty, "the song is already there, so there is nothing left to retry")
        XCTAssertEqual(toast.current?.message, "already in your library")
    }

    func testARetryThatFailedIsAFailureEvenWithAFlagSet() async throws {
        let (store, toast) = try await runRetry(200, #"{"success":false,"alreadyQueued":true,"error":"Lidarr could not be reached"}"#)
        XCTAssertEqual(store.history.map(\.id), ["job-1"])
        XCTAssertEqual(toast.current?.message, "lidarr could not be reached")
        XCTAssertEqual(toast.current?.style, .error)
    }

    func testARetryAlreadyInTheLibraryRemovesTheRowAndSaysSo() async throws {
        let (store, toast) = try await runRetry(200, #"{"success":true,"alreadyInLibrary":true}"#)
        XCTAssertTrue(store.history.isEmpty)
        XCTAssertEqual(toast.current?.message, "already in your library")
        XCTAssertEqual(toast.current?.style, .info)
    }
}
