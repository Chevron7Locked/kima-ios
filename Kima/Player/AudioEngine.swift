import AVFoundation
import Foundation

// MARK: - The controller's side of the seam (tickets 54, 55)
// The controller reads the engine through `snapshot`, `speed` and `currentTime`, commands it through the methods
// below, and acts on its callbacks. `AudioEngine` is that surface and nothing more: `PlaybackEngine` is its audio
// adapter (one `AVPlayer`), and the tests' `ScriptedEngine` plays a script through the same seam with no audio.
// The members a test would like to poke (status, isPlaying, wantsPlayback...) are not on it: a test sets a scene
// on the scripted adapter instead.

@MainActor
protocol AudioEngine: AnyObject {

    // MARK: Reads
    var snapshot: EngineSnapshot { get }
    /// Seconds into the current item; the periodic observer moves it at 1 Hz, so it is not in the snapshot.
    var currentTime: Double { get }
    /// The wanted playback speed; see `PlaybackEngine.setSpeed`.
    var speed: Float { get }

    // MARK: Commands
    func load(url: URL, autoplay: Bool, seekTo: Double?, speed: Float)
    func play()
    func pause()
    func seek(to seconds: Double)
    func clear()
    func setSpeed(_ speed: Float)
    func claimLoad() -> Int
    @discardableResult
    func claimAudioSession(mode: AVAudioSession.Mode?) -> Bool
    func prepareStream(url: URL)
    func signalExternalError(_ message: String)

    // MARK: Events the controller acts on
    var onEnded: (() -> Void)? { get set }
    var onFailed: (() -> Void)? { get set }
    var onStalled: (() -> Void)? { get set }
    var onPlaying: (() -> Void)? { get set }
    var onReady: (() -> Void)? { get set }
    var onPlaybackStateChanged: (() -> Void)? { get set }
    var onTick: (() -> Void)? { get set }

    #if DEBUG
    func debugSimulateStall()
    func debugSimulateStreamDrop()
    /// Put the engine in `scene` at once, with no item and no callbacks (the UI-test seeds).
    func debugShow(_ scene: EngineScene)
    #endif
}

#if DEBUG
/// A state the engine can be shown in without having got there: what the DEBUG launch seeds and the tests' scripted
/// adapter set in one step. The members of one scene need not be reachable together (a play that has audio and an
/// error), and a test wants exactly that to pin which one the display prefers.
struct EngineScene: Equatable {
    var status: EngineStatus
    var isPlaying = false
    var wantsPlayback = false
    var audioError: String?

    /// Audible: play wanted, audio coming out. (The DEBUG podcast "playing" seed shows `isPlaying` without
    /// `wantsPlayback`, as the seeds always did: it spells its own scene.)
    static let playing = EngineScene(status: .playing, isPlaying: true, wantsPlayback: true)
    /// Play wanted and no audio yet (the fetch window).
    static let waiting = EngineScene(status: .buffering, wantsPlayback: true)
    static let paused = EngineScene(status: .paused)
    static let stopped = EngineScene(status: .idle)
}
#endif

/// What the controller may know of the engine, read at one instant: one value, so the fields in a decision agree.
/// It leaves out `currentTime`, which the periodic observer moves at 1 Hz: built into every snapshot, it would
/// make each reader of `isPlaying` (a track row, the mini player) re-render every second, because a read of
/// an observed property notifies on every write. The position stays one read of its own, `engine.currentTime`.
/// Building the snapshot still reads ten observed fields, so a reader of `controller.isPlaying` re-fires on a
/// write to any of them (`loadEpoch` once per claim, `pendingSeek` per seek, `duration` per load), none of which
/// is a per-second write.
struct EngineSnapshot: Equatable {
    var status: EngineStatus
    var isPlaying: Bool
    var audioError: String?
    /// Seconds, from the item; 0 while unknown.
    var duration: Double
    /// Play was asked for and no audio has come yet (loading or buffering): a tap now pauses.
    var isWaitingForAudio: Bool
    /// The newest play-intent claim (`AudioEngine.claimLoad`), `isCurrent(_:)` tests one against it.
    var loadEpoch: Int
    /// A load was claimed and hasn't landed: the player still holds the previous item.
    var isLoadPending: Bool
    /// The resume position waiting for `.readyToPlay`.
    var pendingSeek: Double?
    /// The engine's `wantsPlayback` when the item failed or stalled, for the recovery to restore.
    var wasPlayingBeforeFailure: Bool
    /// The current load got to `.readyToPlay`; a failure before that may be a gone track.
    var currentLoadReachedReady: Bool

    /// `claim` is still the active play-intent: no newer claim and no teardown since it was minted. Checked after
    /// an async hop; the check-to-load stretch is sync on the main actor, so no claim can interleave there.
    func isCurrent(_ claim: Int) -> Bool { loadEpoch == claim }
}
