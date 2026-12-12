import AVFoundation
import Foundation

extension PlaybackEngine: AudioEngine {

    var snapshot: EngineSnapshot {
        EngineSnapshot(
            status: status, isPlaying: isPlaying, audioError: audioError, duration: duration,
            isWaitingForAudio: isWaitingForAudio, loadEpoch: loadEpoch, isLoadPending: loadEpoch != landedEpoch,
            pendingSeek: pendingSeek, wasPlayingBeforeFailure: wasPlayingBeforeFailure,
            currentLoadReachedReady: currentLoadReachedReady)
    }

    #if DEBUG
    func debugShow(_ scene: EngineScene) {
        isPlaying = scene.isPlaying
        wantsPlayback = scene.wantsPlayback
        audioError = scene.audioError
        status = scene.status
    }
    #endif
}
