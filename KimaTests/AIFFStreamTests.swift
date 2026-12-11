import AVFoundation
import XCTest
@testable import Kima

/// The hub's direct-play stream answers an AIFF file as `audio/aiff` and a DSF/DFF file as `audio/x-dsf` /
/// `audio/x-dff` (server 1.13.1; it said `audio/mpeg` before). The stream URL has no file extension, so AVPlayer
/// picks its decoder from that header. AIFF must start, seek and be heard where the clock says; DSD, which
/// AVFoundation cannot decode, must fail through the engine's error path, not hang or play silence.
@MainActor
final class AIFFStreamTests: FLACClockTestCase {

    /// Replaces the harness's FLAC server with one serving `data` as `mime`.
    private func serve(_ data: Data, as mime: String) throws {
        server.stop()
        server = RangeFileServer(data: data, mime: mime)
        try server.start()
    }

    /// Starts from the top and a seek lands where it was asked: AIFF is plain PCM, so the item's own seek needs no stream restart.
    func testAnAiffStreamPlaysAndSeeks() async throws {
        try serve(try FLACClockFixture.data(ext: "aiff"), as: "audio/aiff")
        await playing()
        XCTAssertEqual(engine.status, .playing)
        XCTAssertEqual(engine.duration, 90, accuracy: 0.1)
        try await assertHeardAndShown(at: 1.2)

        engine.seek(to: 60)
        await waitUntil(5, message: "the seek never landed") { abs(self.engine.currentTime - 60) < 1.5 }
        XCTAssertFalse(engine.isRestartedStream, "only a FLAC restarts its stream")
        try await assertHeardAndShown(at: 61.2)
    }

    /// A DSF file served as `audio/x-dsf` is a failed item: the engine shows its error and calls `onFailed` (which
    /// the controller's recovery rides on) once, within seconds. Only `x-dsf` is served here; `x-dff` is not exercised.
    func testADsdStreamFailsThroughTheErrorPath() async throws {
        try serve(Self.dsf(), as: "audio/x-dsf")
        var failures = 0
        engine.onFailed = { _ in failures += 1 }

        engine.load(url: server.url, autoplay: true)

        // 10 s is `playing()`'s budget for the same range fetches and item-status hop to the main actor.
        await waitUntil(10, message: "a DSD stream neither played nor failed") { self.engine.status == .error }
        XCTAssertEqual(failures, 1)
        XCTAssertEqual(engine.audioError, "playback failed — tap to retry")
        XCTAssertFalse(engine.isPlaying)
    }

    /// A DSF file's three chunks (DSD, fmt, data) around one block of stereo silence at 2.8224 MHz.
    private static func dsf() -> Data {
        let channels = 2, blockSize = 4096
        let payload = blockSize * channels
        let dsdChunk = 28, fmtChunk = 52, dataHeader = 12
        var data = Data("DSD ".utf8)
        data.appendLE64(dsdChunk)
        data.appendLE64(dsdChunk + fmtChunk + dataHeader + payload) // total file size
        data.appendLE64(0)                                          // no metadata chunk
        data.append(contentsOf: "fmt ".utf8)
        data.appendLE64(fmtChunk)
        data.appendLE32(1)                                          // format version
        data.appendLE32(0)                                          // format id: DSD raw
        data.appendLE32(2)                                          // channel type: stereo
        data.appendLE32(channels)
        data.appendLE32(2_822_400)                                  // sampling frequency
        data.appendLE32(1)                                          // bits per sample
        data.appendLE64(blockSize * 8)                              // samples per channel
        data.appendLE32(blockSize)
        data.appendLE32(0)                                          // reserved
        data.append(contentsOf: "data".utf8)
        data.appendLE64(dataHeader + payload)
        data.append(Data(repeating: 0x69, count: payload))          // 0x69 is DSD silence
        return data
    }
}
