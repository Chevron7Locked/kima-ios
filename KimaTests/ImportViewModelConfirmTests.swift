import XCTest
@testable import Kima

/// The full import's confirm step (tickets 34, 35). Seam: `ImportViewModel.confirmImport` over a
/// stubbed client, driven from a preview the view model polled itself; requests are read off the
/// stub transport.
@MainActor
final class ImportViewModelConfirmTests: XCTestCase {
    override func setUp() { StubURLProtocol.reset() }
    override func tearDown() { StubURLProtocol.reset() }

    /// A view model sitting at `.previewReady`, its preview polled from the stub. `importReply` is what
    /// POST /spotify/import answers.
    private func readyModel(importReply: String = #"{"jobId":"j","status":"pending"}"#) async -> ImportViewModel {
        StubURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("/spotify/preview/start") { return (200, Data(#"{"jobId":"p1"}"#.utf8)) }
            if path.hasSuffix("/spotify/preview/p1") {
                return (200, Data(#"{"status":"completed","preview":{"playlist":{"id":"pl","name":"Mix"},"summary":{},"albumsToDownload":[]}}"#.utf8))
            }
            return (200, Data(importReply.utf8))
        }
        let vm = ImportViewModel()
        vm.urlText = "https://open.spotify.com/playlist/pl"
        vm.startPreview(using: .stubbed())
        await waitUntil(5, message: "preview never became ready") {
            if case .previewReady = vm.state { return true }
            return false
        }
        return vm
    }

    func testARefusedFullImportShowsTheReasonAndIsNotDone() async {
        let vm = await readyModel(importReply: #"{"jobId":"j","status":"failed","message":"Spotify could not be reached"}"#)
        await vm.confirmImport(using: .stubbed(), canAcquire: true)
        guard case .error(let message) = vm.state else { return XCTFail("expected the error state, got \(vm.state)") }
        XCTAssertEqual(message, "spotify could not be reached")
    }

    func testAQueuedFullImportIsDone() async {
        let vm = await readyModel()
        await vm.confirmImport(using: .stubbed(), canAcquire: true)
        guard case .done(let jobId) = vm.state else { return XCTFail("expected done, got \(vm.state)") }
        XCTAssertEqual(jobId, "j")
    }
}
