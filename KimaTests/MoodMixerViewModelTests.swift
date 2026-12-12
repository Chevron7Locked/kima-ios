import XCTest
@testable import Kima

/// What the mood mixer sheet loads and does: the preset counts (and the one toast a failed load gives), and a tap
/// on a mood (fetch the mix, play it, save what played, reload Home's rail, say so). Seam: `MoodMixerViewModel`
/// over `StubURLProtocol`, with a silent controller for the playing.
@MainActor
final class MoodMixerViewModelTests: StubHostTestCase {
    override class var hostName: String { "mood-mixer.test" }

    private static let presets = Data("""
    [{"id":"happy","name":"Upbeat","trackCount":20,"pendingTracks":3},
     {"id":"chill","name":"Calm","trackCount":4,"pendingTracks":3}]
    """.utf8)

    private static func mix(_ ids: [String]) -> Data {
        let tracks = ids.map { #"{"id":"\#($0)","title":"t\#($0)","duration":100,"album":null}"# }
        return Data(#"{"id":"m","name":"Upbeat Mix","tracks":[\#(tracks.joined(separator: ","))]}"#.utf8)
    }

    private var toast = ToastCenter()
    private var player = PlaybackController.scripted()
    private var reloads = 0

    override func setUp() {
        super.setUp()
        toast = ToastCenter()
        player = .scripted()
        reloads = 0
    }

    private func generate(_ vm: MoodMixerViewModel, _ mood: MoodType = .happy) async -> Bool {
        await vm.generateMix(mood, client: client, player: player, toast: toast, onMixesReload: { self.reloads += 1 })
    }

    // MARK: - Presets

    func testPresetsAreLoadingUntilTheyLoad() {
        XCTAssertTrue(MoodMixerViewModel().isLoading)
    }

    func testALoadShowsThePresetCounts() async {
        StubURLProtocol.handler = { _ in (200, Self.presets) }
        let vm = MoodMixerViewModel()
        await vm.loadPresets(client: client, toast: toast)
        XCTAssertFalse(vm.isLoading)
        XCTAssertEqual(vm.presets.map(\.id), ["happy", "chill"])
        XCTAssertEqual(vm.trackCount(for: .happy), 20)
        XCTAssertEqual(vm.trackCount(for: .chill), 4)
        XCTAssertEqual(vm.trackCount(for: .party), 0, "a mood the server did not list has no tracks")
        XCTAssertEqual(vm.pendingTracks, 3)
        XCTAssertEqual(paths, ["/api/mixes/mood/buckets/presets"])
        XCTAssertNil(toast.current)
    }

    func testAFailedLoadToastsOnceAndLeavesTheTilesEmpty() async {
        StubURLProtocol.handler = { _ in (500, Data()) }
        let vm = MoodMixerViewModel()
        await vm.loadPresets(client: client, toast: toast)
        XCTAssertFalse(vm.isLoading, "the sheet shows its tiles, disabled, not a spinner")
        XCTAssertTrue(vm.presets.isEmpty)
        XCTAssertEqual(vm.trackCount(for: .happy), 0)
        XCTAssertEqual(vm.pendingTracks, 0)
        XCTAssertEqual(toast.current?.message, "couldn't load moods")
        XCTAssertEqual(toast.current?.style, .error)
    }

    /// The sheet closing cancels its load: that is not a failure, so no toast.
    func testALoadCancelledMidFlightSaysNothing() async {
        let gate = DispatchSemaphore(value: 0)
        StubURLProtocol.handler = { _ in
            gate.wait()
            return (200, Self.presets)
        }
        let vm = MoodMixerViewModel()
        let load = Task { await vm.loadPresets(client: client, toast: toast) }
        await waitUntil(message: "the request starts") { !StubURLProtocol.requests.isEmpty }
        load.cancel()
        gate.signal()
        await load.value
        XCTAssertNil(toast.current, "a cancelled load toasted as a failure")
    }

    // MARK: - Making a mix

    func testATapPlaysTheMixSavesItsIdsToastsAndClosesTheSheet() async {
        StubURLProtocol.handler = { req in
            req.httpMethod == "POST" ? (200, Data("{}".utf8)) : (200, Self.mix(["a", "b"]))
        }
        let vm = MoodMixerViewModel()
        let closes = await generate(vm)
        XCTAssertTrue(closes)
        XCTAssertEqual(player.queue.map(\.id), ["a", "b"])
        XCTAssertEqual(paths.filter { $0.hasSuffix("/save") }, ["/api/mixes/mood/buckets/happy/save"])
        XCTAssertEqual(reloads, 1)
        XCTAssertEqual(toast.current?.message, "playing upbeat mix (2 tracks)")
        XCTAssertEqual(toast.current?.style, .success)
        XCTAssertNil(vm.generating)
    }

    func testASingleTrackMixSaysTrackNotTracks() async {
        StubURLProtocol.handler = { req in
            req.httpMethod == "POST" ? (200, Data("{}".utf8)) : (200, Self.mix(["a"]))
        }
        _ = await generate(MoodMixerViewModel(), .chill)
        XCTAssertEqual(toast.current?.message, "playing calm mix (1 track)")
    }

    func testAMixOfNoTracksSaysSoAndPlaysNothing() async {
        StubURLProtocol.handler = { _ in (200, Self.mix([])) }
        let vm = MoodMixerViewModel()
        let closes = await generate(vm)
        XCTAssertFalse(closes)
        XCTAssertTrue(player.queue.isEmpty)
        XCTAssertEqual(paths, ["/api/mixes/mood/buckets/happy"], "nothing is saved")
        XCTAssertEqual(reloads, 0)
        XCTAssertEqual(toast.current?.message, "not enough tracks for this mood")
        XCTAssertEqual(toast.current?.style, .error)
        XCTAssertNil(vm.generating)
    }

    func testAFailedMixRequestToastsAndKeepsTheSheetOpen() async {
        StubURLProtocol.handler = { _ in (500, Data()) }
        let vm = MoodMixerViewModel()
        let closes = await generate(vm)
        XCTAssertFalse(closes)
        XCTAssertTrue(player.queue.isEmpty)
        XCTAssertEqual(reloads, 0)
        XCTAssertEqual(toast.current?.style, .error)
        XCTAssertFalse(toast.current?.message.isEmpty ?? true)
        XCTAssertNil(vm.generating, "the tiles come back")
    }

    func testAFailedSaveDoesNotStopThePlayingOrTheReload() async {
        StubURLProtocol.handler = { req in
            req.httpMethod == "POST" ? (500, Data()) : (200, Self.mix(["a", "b"]))
        }
        let closes = await generate(MoodMixerViewModel())
        XCTAssertTrue(closes)
        XCTAssertEqual(player.queue.map(\.id), ["a", "b"])
        XCTAssertEqual(reloads, 1)
        XCTAssertEqual(toast.current?.style, .success)
    }

    func testAMoodInFlightMarksItselfAndASecondTapIsIgnored() async {
        let gate = DispatchSemaphore(value: 0)
        StubURLProtocol.handler = { req in
            if req.httpMethod == "POST" { return (200, Data("{}".utf8)) }
            gate.wait()
            return (200, Self.mix(["a"]))
        }
        let vm = MoodMixerViewModel()
        let first = Task { await generate(vm, .happy) }
        await waitUntil(message: "the first tap marks its mood") { vm.generating == .happy }
        let second = await generate(vm, .chill)
        XCTAssertFalse(second, "a second tap while one runs does nothing")
        XCTAssertEqual(vm.generating, .happy)
        gate.signal()
        let closes = await first.value
        XCTAssertTrue(closes)
        XCTAssertEqual(paths.filter { $0 == "/api/mixes/mood/buckets/chill" }.count, 0)
        XCTAssertNil(vm.generating)
    }
}
