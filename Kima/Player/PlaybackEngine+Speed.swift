import AVFoundation
import Foundation

extension PlaybackEngine {

    /// The wanted playback speed. It is the player's own `defaultRate`: `play()` runs at it, so it takes effect
    /// when the engine runs the player (`runPlayer`), and storing it starts nothing (ADR 0003). No other app code
    /// writes the player's rate.
    var speed: Float { player.defaultRate }

    /// Set the wanted speed. A running engine switches to it now, by running the player again; a paused or
    /// blocked one keeps it for its next play. A load sets it with the load (`load(url:autoplay:seekTo:speed:)`);
    /// a caller that omits `speed` there resets it to 1.
    func setSpeed(_ speed: Float) {
        player.defaultRate = speed
        if (isPlaying || status == .buffering) && !status.isPausedOrBlocked { runPlayer() }
    }
}
