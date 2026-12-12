import AVFoundation
import Foundation

// MARK: - The controller's side of the seam (ticket 54)
// The controller reads the engine through `snapshot`, `speed` and `currentTime`, and commands it through `load`,
// `play`, `pause`, `seek`, `clear`, `claimLoad`, `claimAudioSession`, `prepareStream`, `signalExternalError` and
// `setSpeed`. The callbacks (`onEnded`, `onFailed`, `onStalled`, `onPlaying`, `onReady`, `onPlaybackStateChanged`,
// `onTick`) are the events it acts on. An adapter for the engine (ticket 55) supplies exactly this, by extracting
// a protocol and retyping the controller's `engine`; today it is the concrete class. The DEBUG shell hooks
// (`AppShellView+Debug`) and some tests still write engine members directly.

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
    /// The newest play-intent claim (`PlaybackEngine.claimLoad`), `isCurrent(_:)` tests one against it.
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

extension PlaybackEngine {

    var snapshot: EngineSnapshot {
        EngineSnapshot(
            status: status, isPlaying: isPlaying, audioError: audioError, duration: duration,
            isWaitingForAudio: isWaitingForAudio, loadEpoch: loadEpoch, isLoadPending: loadEpoch != landedEpoch,
            pendingSeek: pendingSeek, wasPlayingBeforeFailure: wasPlayingBeforeFailure,
            currentLoadReachedReady: currentLoadReachedReady)
    }
}
