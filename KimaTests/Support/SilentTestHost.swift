import Foundation
@testable import Kima

// The audio-test isolation seam (ticket 06 addendum): tests that drive real audio in the shared
// simulator host take their controller from here, so host-audio quiet is the default — the engine
// retires its own host-facing observers (`detachHostObservers`) instead of each test reaching
// into the plumbing by hand. Lifted from ClipPreviewYieldTests, where two flake rounds came from
// exactly that.

extension PlaybackController {
    /// A controller on the real `PlaybackEngine` whose host-audio noise is silenced: for the tests that need real
    /// audio (FLAC, AIFF, the stall watchdog). A clip genuinely plays inside the shared test host, so the session
    /// observers and the player's time-control KVO would move the engine's state mid-assertion if left attached.
    /// A test that only needs the engine's state scripted takes `PlaybackController.scripted()` instead.
    /// `orderSeed` seeds the shuffle, so a test's shuffled order has one exact answer (nil: the system's generator).
    static func silent(orderSeed: UInt64? = nil) -> PlaybackController {
        let engine = PlaybackEngine()
        engine.detachHostObservers()
        return PlaybackController(server: KimaServer(baseURL: URL(string: "http://test.local")!), engine: engine,
                                  orderGenerator: SeededGenerator.forOrder(seed: orderSeed))
    }
}

/// A valid 60-second silent WAV: loads and plays without failing inside the test window, and
/// never reaches its end notification, so only the rule under test can stop it.
func makeSilentClipURL() throws -> URL {
    let count = 8_000 * 60 // 8-bit mono at 8 kHz
    var data = Data()
    data.append(contentsOf: "RIFF".utf8)
    data.appendLE32(36 + count)
    data.append(contentsOf: "WAVE".utf8)
    data.append(contentsOf: "fmt ".utf8)
    data.appendLE32(16)
    data.appendLE16(1)            // PCM
    data.appendLE16(1)            // mono
    data.appendLE32(8_000)        // sample rate
    data.appendLE32(8_000)        // byte rate
    data.appendLE16(1)            // block align
    data.appendLE16(8)            // bits per sample
    data.append(contentsOf: "data".utf8)
    data.appendLE32(count)
    data.append(Data(repeating: 0x80, count: count)) // u8 silence
    let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("clip-\(UUID().uuidString).wav")
    try data.write(to: url)
    return url
}

extension Data {
    mutating func appendLE32(_ value: Int) {
        for shift in stride(from: 0, through: 24, by: 8) {
            append(UInt8((value >> shift) & 0xFF))
        }
    }

    mutating func appendLE64(_ value: Int) {
        for shift in stride(from: 0, through: 56, by: 8) {
            append(UInt8((value >> shift) & 0xFF))
        }
    }

    mutating func appendLE16(_ value: Int) {
        append(UInt8(value & 0xFF))
        append(UInt8((value >> 8) & 0xFF))
    }
}
