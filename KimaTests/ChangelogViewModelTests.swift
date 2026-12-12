import XCTest
@testable import Kima

/// The changelog page's load: its own failure line, the changelog kept (and no toast) when a revisit or a pull
/// fails to reload it. Seam: `ChangelogViewModel` over `StubURLProtocol`.
@MainActor
final class ChangelogViewModelTests: StubHostTestCase {
    override class var hostName: String { "changelog.test" }

    private static func changelogJSON(_ title: String) -> Data {
        Data(#"{"releases":[{"version":"1.2.3","title":"\#(title)","summary":"s","date":"2026-01-01","items":[]}],"openCount":0}"#.utf8)
    }

    func testALoadShowsTheReleases() async {
        StubURLProtocol.handler = { _ in (200, Self.changelogJSON("first")) }
        let vm = ChangelogViewModel()
        await vm.load(client: client)
        XCTAssertEqual(vm.phase.loadedValue?.releases.first?.title, "first")
        XCTAssertEqual(paths, ["/api/whats-new/changelog"])
    }

    func testAFailedFirstLoadShowsThePagesOwnLine() async {
        StubURLProtocol.handler = { _ in (500, Data()) }
        let vm = ChangelogViewModel()
        await vm.load(client: client)
        XCTAssertEqual(vm.phase.failureText, "couldn't load the changelog")
    }

    func testARetryAfterAFailedLoadShowsTheReleases() async {
        StubURLProtocol.handler = { _ in (500, Data()) }
        let vm = ChangelogViewModel()
        await vm.load(client: client)
        StubURLProtocol.handler = { _ in (200, Self.changelogJSON("first")) }
        await vm.load(client: client)
        XCTAssertEqual(vm.phase.loadedValue?.releases.first?.title, "first")
    }

    func testAReloadReplacesTheReleases() async {
        StubURLProtocol.handler = { _ in (200, Self.changelogJSON("first")) }
        let vm = ChangelogViewModel()
        await vm.load(client: client)
        StubURLProtocol.handler = { _ in (200, Self.changelogJSON("second")) }
        await vm.load(client: client)
        XCTAssertEqual(vm.phase.loadedValue?.releases.first?.title, "second")
    }

    func testAFailedReloadKeepsTheReleasesOnScreen() async {
        StubURLProtocol.handler = { _ in (200, Self.changelogJSON("first")) }
        let vm = ChangelogViewModel()
        await vm.load(client: client)
        StubURLProtocol.handler = { _ in (500, Data()) }
        await vm.load(client: client)
        XCTAssertEqual(vm.phase.loadedValue?.releases.first?.title, "first")
        XCTAssertNil(vm.phase.failureText)
    }
}
