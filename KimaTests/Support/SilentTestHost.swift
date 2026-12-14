import Foundation
@testable import Kima

// Real-audio tests (FLAC, AIFF, the stall watchdog) drive a `PlaybackEngine` directly: they call its
// `detachHostObservers()` so the host's interruptions and route changes can't move the engine's state,
// and load this clip. A test that only needs the engine's state scripted takes `PlaybackController.scripted()`.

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
