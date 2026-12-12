import AVFoundation
import XCTest
@testable import Kima

/// The engine owns playback speed (ticket 54, ADR 0003). The controller says what speed is wanted; the
/// engine applies it only when it runs the player, so a speed set while paused or blocked can never
/// start playback. Seam: a real `PlaybackEngine` on a real `AVPlayer`, loaded with the silent clip.
@MainActor
final class PlaybackEngineSpeedTests: XCTestCase {

    /// An engine with an item loaded and ready, paused: the user has not asked for sound.
    private func pausedEngine(speed: Float = 1) async throws -> PlaybackEngine {
        let e = PlaybackEngine()
        e.activateSession = { _ in }
        e.detachHostObservers()
        e.load(url: try makeSilentClipURL(), autoplay: false, speed: speed)
        addTeardownBlock { await MainActor.run { e.clear() } }
        await waitUntil(5, message: "the clip reaches ready, paused") { e.status == .paused }
        return e
    }

    func testASpeedSetWhilePausedDoesNotStartPlayback() async throws {
        let e = try await pausedEngine()
        e.setSpeed(1.5)
        XCTAssertEqual(e.player.rate, 0, "a stored speed must not start the player")
        XCTAssertEqual(e.status, .paused)
        XCTAssertFalse(e.snapshot.isPlaying)
    }

    func testTheSpeedAppliesOnTheNextPlay() async throws {
        let e = try await pausedEngine()
        e.setSpeed(1.5)
        e.play()
        XCTAssertEqual(e.player.rate, 1.5, "play() runs the player at the wanted speed")
    }

    func testAPausedLoadWithASpeedPlaysAtThatSpeed() async throws {
        let e = try await pausedEngine(speed: 1.25)
        XCTAssertEqual(e.player.rate, 0)
        e.play()
        XCTAssertEqual(e.player.rate, 1.25)
    }

    func testASpeedSetWhileRunningTakesEffectNow() async throws {
        let e = try await pausedEngine()
        e.play()
        XCTAssertEqual(e.player.rate, 1)
        e.setSpeed(2)
        XCTAssertEqual(e.player.rate, 2)
    }

    /// A pause leaves the stored speed alone: resuming plays at the speed the user chose.
    func testAPauseAndResumeKeepsTheSpeed() async throws {
        let e = try await pausedEngine(speed: 1.5)
        e.play()
        e.pause()
        XCTAssertEqual(e.player.rate, 0)
        e.play()
        XCTAssertEqual(e.player.rate, 1.5)
    }

    /// An interruption blocks the engine; a speed set meanwhile does not unblock it (ADR 0003), even while
    /// `isPlaying` still shows the sound that was playing (the KVO write that clears it comes after).
    func testASpeedSetWhileBlockedLeavesTheEngineBlocked() async throws {
        let e = try await pausedEngine()
        e.status = .blocked
        e.isPlaying = true
        e.setSpeed(1.5)
        XCTAssertEqual(e.player.rate, 0)
        XCTAssertEqual(e.status, .blocked)
    }
}
