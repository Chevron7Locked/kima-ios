import XCTest
@testable import Kima

/// Quick import (ticket 34): `status == "failed"` means the server refused the import before
/// queueing it, and `message` says why. Seam: `ImportViewModel.startQuickImport` over a stubbed
/// client; the refusal is read off the reply, as web's `importRefusal` does.
@MainActor
final class ImportViewModelQuickImportTests: XCTestCase {
    override func setUp() { StubURLProtocol.reset() }
    override func tearDown() { StubURLProtocol.reset() }

    private func quickImport(replying body: String) async -> ImportViewModel {
        StubURLProtocol.handler = { _ in (200, Data(body.utf8)) }
        let vm = ImportViewModel()
        vm.urlText = "https://open.spotify.com/playlist/abc"
        await vm.startQuickImport(using: .stubbed())
        return vm
    }

    private func assertError(_ vm: ImportViewModel, _ expected: String,
                             file: StaticString = #filePath, line: UInt = #line) {
        guard case .error(let message) = vm.state else {
            return XCTFail("expected the error state, got \(vm.state)", file: file, line: line)
        }
        XCTAssertEqual(message, expected, file: file, line: line)
    }

    func testARefusedImportShowsTheServersReasonLowercasedAndIsNotDone() async {
        let vm = await quickImport(
            replying: #"{"jobId":"j","status":"failed","message":"Spotify could not be reached"}"#)
        assertError(vm, "spotify could not be reached")
        XCTAssertFalse(vm.isDone)
    }

    func testARefusalWithNoMessageSaysThePlainDefault() async {
        let vm = await quickImport(replying: #"{"jobId":"j","status":"failed"}"#)
        assertError(vm, "the import could not be started.")
    }

    func testAQueuedImportIsDone() async {
        let vm = await quickImport(replying: #"{"jobId":"j","status":"pending"}"#)
        guard case .done(let jobId) = vm.state else { return XCTFail("expected done, got \(vm.state)") }
        XCTAssertEqual(jobId, "j")
    }

    func testAnOlderServerWithNoStatusIsDone() async {
        let vm = await quickImport(replying: #"{"jobId":"j"}"#)
        XCTAssertTrue(vm.isDone)
    }
}
