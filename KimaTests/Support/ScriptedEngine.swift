import AVFoundation
import Foundation
import Observation
@testable import Kima

/// The seam's second adapter (ticket 55): an `AudioEngine` that plays a script and makes no sound. A test shows a
/// scene (`show`), then plays events through it (`ready`, `startPlaying`, `stall`, `fail`, `finish`, `tick`) and the
/// controller sees what it sees from the real engine: the same snapshot, the same callbacks, in the same order. It
/// answers the controller's commands the way `PlaybackEngine` does (a load lands and claims the player, `play` is
/// ignored by an idle or failed engine, `pause` ends the wish to play) and records them: what the controller asked
/// for is `loads`, `seeks`, `playCalls`...
///
/// What it leaves to `PlaybackEngine`'s own tests: the player, the watchdog, FLAC seeks, interruptions and the item's
/// KVO. A test of one of those stays on the real engine with `PlaybackController.silent()`.
///
/// Where it is simpler than the real engine, on purpose: `ready()` lands the resume seek at once and goes straight
/// to buffering or paused (the real engine keeps the seek pending until it lands, `finishResumeSeek`); `pause()`
/// ends the wish to play but leaves `.playing` to the script (`show(.paused)`), as KVO does it there; a refused
/// audio session, an interruption and the watchdog's arming are not modelled.
///
/// `@Observable` like the real engine: `LockScreenFeed` and the controller's derived state watch it.
@MainActor
@Observable
final class ScriptedEngine: AudioEngine {

    /// A `load(url:autoplay:seekTo:speed:)` the controller issued.
    struct Load: Equatable {
        var url: URL
        var autoplay: Bool
        var seekTo: Double?
        var speed: Float
    }

    // MARK: - The engine's state (read through `snapshot`; changed by the script and by the controller's commands)

    private(set) var status: EngineStatus = .idle
    private(set) var isPlaying = false
    private(set) var audioError: String?
    private(set) var duration: Double = 0
    private(set) var currentTime: Double = 0
    private(set) var speed: Float = 1
    private(set) var wantsPlayback = false
    private(set) var pendingSeek: Double?
    private(set) var wasPlayingBeforeFailure = false
    private(set) var currentLoadReachedReady = false
    private(set) var loadEpoch = 0
    private var landedEpoch = 0

    var snapshot: EngineSnapshot {
        EngineSnapshot(
            status: status, isPlaying: isPlaying, audioError: audioError, duration: duration,
            isWaitingForAudio: wantsPlayback && (status == .loading || status == .buffering),
            loadEpoch: loadEpoch, isLoadPending: loadEpoch != landedEpoch, pendingSeek: pendingSeek,
            wasPlayingBeforeFailure: wasPlayingBeforeFailure, currentLoadReachedReady: currentLoadReachedReady)
    }

    // MARK: - What the controller asked for (not observed: a test reads these, the controller never does)

    @ObservationIgnored private(set) var loads: [Load] = []
    /// The stream the engine holds now: set by `load`, let go of by `clear` and `signalExternalError`.
    @ObservationIgnored private(set) var loadedURL: URL?
    @ObservationIgnored private(set) var sessionMode: AVAudioSession.Mode = .default
    @ObservationIgnored private(set) var seeks: [Double] = []
    @ObservationIgnored private(set) var playCalls = 0
    @ObservationIgnored private(set) var pauseCalls = 0
    @ObservationIgnored private(set) var clearCalls = 0
    @ObservationIgnored private(set) var preparedStreams: [URL] = []
    @ObservationIgnored private(set) var externalErrors: [String] = []

    // MARK: - The callbacks the controller wires

    @ObservationIgnored var onEnded: (() -> Void)?
    @ObservationIgnored var onFailed: (() -> Void)?
    @ObservationIgnored var onStalled: (() -> Void)?
    @ObservationIgnored var onPlaying: (() -> Void)?
    @ObservationIgnored var onReady: (() -> Void)?
    @ObservationIgnored var onPlaybackStateChanged: (() -> Void)?
    @ObservationIgnored var onTick: (() -> Void)?

    // MARK: - The script

    /// The engine as `scene` says, at once: no callback, no item. The way to start a test mid-story, or to hold a
    /// state the engine cannot reach together (audio and an error) to see which the display prefers.
    func show(_ scene: EngineScene) {
        isPlaying = scene.isPlaying
        wantsPlayback = scene.wantsPlayback
        audioError = scene.audioError
        status = scene.status
    }

    /// The playhead, quietly (a seek landing, a resume position).
    func at(_ seconds: Double) { currentTime = seconds }

    /// The item's length, quietly.
    func lasts(_ seconds: Double) { duration = seconds }

    /// The periodic observer's tick at `seconds`.
    func tick(at seconds: Double) {
        currentTime = seconds
        onTick?()
    }

    /// The item became ready (`readyToPlay`). A load's first ready announces itself (`onReady`) and applies the
    /// resume position; the engine then waits for audio if play is wanted, and rests paused if it is not.
    /// `announcing: false` only marks the load as ready, for a test that wants the flag and not what `onReady` starts.
    func ready(announcing: Bool = true) {
        let first = !currentLoadReachedReady
        currentLoadReachedReady = true
        guard announcing else { return }
        if first { onReady?() }
        if let target = pendingSeek {
            currentTime = target
            pendingSeek = nil
        }
        status = wantsPlayback ? .buffering : .paused
    }

    /// The player reports it is playing (`applyTimeControlStatus(.playing)`): a stopped engine ignores it, a running
    /// one is audible, and `onPlaying` / `onPlaybackStateChanged` fire on the changes.
    func startPlaying() {
        if status.isPausedOrBlocked { return }
        let changed = status != .playing
        let flipped = !isPlaying
        status = .playing
        isPlaying = true
        if changed { onPlaying?() }
        if flipped { onPlaybackStateChanged?() }
    }

    /// The stall watchdog gave up on the item (`giveUpOnStalledItem`).
    func stall() {
        wasPlayingBeforeFailure = true
        status = .error
        isPlaying = false
        audioError = "the stream timed out"
        onStalled?()
    }

    /// The item failed (`.failed`): `message` is what the engine would have humanised.
    func fail(_ message: String = "playback failed — tap to retry") {
        wasPlayingBeforeFailure = wantsPlayback
        status = .error
        isPlaying = false
        audioError = message
        onFailed?()
    }

    /// The item played to its end.
    func finish() { onEnded?() }

    /// The player's play/pause state changed (`onPlaybackStateChanged`), after a `show` moved it.
    func playbackStateChanged() { onPlaybackStateChanged?() }

    // MARK: - AudioEngine commands

    func load(url: URL, autoplay: Bool, seekTo: Double?, speed: Float) {
        loads.append(Load(url: url, autoplay: autoplay, seekTo: seekTo, speed: speed))
        loadedURL = url
        loadEpoch += 1
        landedEpoch = loadEpoch
        self.speed = speed
        isPlaying = false
        currentTime = 0
        duration = 0
        status = .loading
        audioError = nil
        pendingSeek = seekTo.flatMap(\.asStartPosition)
        wantsPlayback = autoplay
        currentLoadReachedReady = false
    }

    func play() {
        playCalls += 1
        guard status != .idle, status != .error else { return }
        wantsPlayback = true
        if status.isPausedOrBlocked { status = .buffering }
    }

    func pause() {
        pauseCalls += 1
        wantsPlayback = false
        if status == .buffering { status = .paused }
    }

    /// As the real engine: the shown time moves at once; an idle or failed engine has nothing to move; a whole track
    /// still loading starts at the target (ready lands it).
    func seek(to seconds: Double) {
        seeks.append(seconds)
        let target = max(0, seconds)
        currentTime = target
        if status == .error || status == .idle { pendingSeek = nil; return }
        if status == .loading, !currentLoadReachedReady { pendingSeek = target.asStartPosition }
    }

    func clear() {
        clearCalls += 1
        loadedURL = nil
        loadEpoch += 1
        landedEpoch = loadEpoch
        status = .idle
        audioError = nil
        isPlaying = false
        wantsPlayback = false
        currentTime = 0
        duration = 0
    }

    func setSpeed(_ speed: Float) { self.speed = speed }

    func claimLoad() -> Int {
        loadEpoch += 1
        return loadEpoch
    }

    /// A nil mode keeps the last one, as the real engine does.
    @discardableResult
    func claimAudioSession(mode: AVAudioSession.Mode?) -> Bool {
        sessionMode = mode ?? sessionMode
        return true
    }

    func prepareStream(url: URL) { preparedStreams.append(url) }

    func signalExternalError(_ message: String) {
        externalErrors.append(message)
        loadedURL = nil
        loadEpoch += 1
        landedEpoch = loadEpoch
        status = .error
        audioError = message
        isPlaying = false
        wantsPlayback = false
    }

    #if DEBUG
    func debugSimulateStall() {
        guard status == .playing || status == .buffering else { return }
        status = .buffering
        isPlaying = false
        onPlaybackStateChanged?()
    }

    func debugSimulateStreamDrop() { fail("DEBUG simulated stream drop (networkConnectionLost)") }

    func debugShow(_ scene: EngineScene) { show(scene) }
    #endif
}
