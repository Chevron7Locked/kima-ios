import XCTest
@testable import Kima

/// What a manual Soulseek download says when the server answers 200 with nothing started (ticket 36).
@MainActor
final class SoulseekDownloadReplyTests: XCTestCase {
    override func setUp() { StubURLProtocol.reset() }
    override func tearDown() { StubURLProtocol.reset() }

    private func result() throws -> SoulseekResult {
        try JSONDecoder().decode(SoulseekResult.self, from: Data("""
        {"username":"peer","path":"music/low/things.flac","filename":"things.flac","size":1000,"bitrate":900,
         "format":"flac","parsedArtist":"Low","parsedAlbum":"Things","parsedTitle":"Things"}
        """.utf8))
    }

    /// Fires the download against a stub answering `status`/`body`, and waits for the row to stop spinning (the POST
    /// returned and the reply was handled).
    private func download(_ status: Int, _ body: String) async throws -> ToastCenter {
        StubURLProtocol.handler = { _ in (status, Data(body.utf8)) }
        let vm = SearchViewModel()
        let toast = ToastCenter()
        vm.downloadSoulseek(try result(), client: .stubbed(), toast: toast)
        await waitUntil(message: "the download POST never finished") { vm.downloadingKeys.isEmpty }
        return toast
    }

    func testAFileAlreadyInTheLibrarySaysSo() async throws {
        let toast = try await download(200, #"{"success":true,"alreadyInLibrary":true,"message":"Already in the library"}"#)
        XCTAssertEqual(toast.current?.message, "already in your library")
        XCTAssertEqual(toast.current?.style, .info)
    }

    func testAFileAlreadyQueuedByAnotherUserSaysSo() async throws {
        let toast = try await download(200, #"{"success":true,"alreadyQueued":true,"message":"Already queued by another user"}"#)
        XCTAssertEqual(toast.current?.message, "already queued by another user")
        XCTAssertEqual(toast.current?.style, .info)
    }

    func testAStartedDownloadStaysSilent() async throws {
        let toast = try await download(200, #"{"success":true,"filePath":"/music/x.flac","message":"Download started"}"#)
        XCTAssertNil(toast.current, "progress shows in the Activity feed, not a toast")
    }

    func testAnEmptyBodyStaysSilent() async throws {
        let toast = try await download(200, "{}")
        XCTAssertNil(toast.current)
    }

    func testARefusedDownloadStillToastsItsFailure() async throws {
        let toast = try await download(500, #"{"error":"boom"}"#)
        XCTAssertEqual(toast.current?.style, .error)
    }
}
