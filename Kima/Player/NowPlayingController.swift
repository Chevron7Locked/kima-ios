import Foundation
import MediaPlayer
import UIKit

/// Owns `MPNowPlayingInfoCenter` (lock screen metadata) and `MPRemoteCommandCenter` (headphone / lock-screen
/// controls). `@MainActor`; remote-command handlers fire on a system queue and hop to the main actor first.
/// Elapsed time is pushed at most every 5 s during playback, immediately on user actions. Artwork is fetched
/// once per item; a failed or cancelled download leaves none and is not retried.
@MainActor
final class NowPlayingController {

    // MARK: - Dependencies

    /// Internal (no access modifier) so `NowPlayingController+RemoteCommands.swift` can read it
    /// across the file boundary — same cross-file-extension pattern `PlaybackController` uses.
    weak var controller: PlaybackController?
    private let server: KimaServer

    // MARK: - Artwork

    /// Cover art for the currently-playing item, wrapped once when it lands. Single image — bounded by definition.
    /// Cleared on item change; populated by fetchArtwork (which delegates storage to
    /// ImageCache.shared so the image survives across NowPlayingController lifetimes).
    private var currentArtwork: MPMediaItemArtwork?
    private var artworkFetchTask: Task<Void, Never>?

    /// Generic now-playing item ID whose artwork download was last initiated — a music
    /// track ID, an audiobook's `bookId`, or a podcast `episode.id`. Prevents re-fetching
    /// on every `refresh()` call for the same item.
    private var lastArtworkItemId: String?

    /// Cover (a music cover id, or a long-form cover URL) last fetched for the lock screen. Keyed separately from
    /// `lastArtworkItemId` because a bare radio/shuffle track can be hydrated with its `album.coverArt` AFTER the
    /// first push — same track id, newly-available cover — and that must still trigger a fetch.
    private var lastArtworkCoverKey: String?

    // MARK: - Position throttle

    /// Monotonic timestamp of the last `ElapsedPlaybackTime` push.
    private var lastPositionPushTime: CFTimeInterval = 0

    /// The monotonic clock the position throttle reads; a test holds it.
    var now: () -> CFTimeInterval = CACurrentMediaTime

    // MARK: - Init

    init(controller: PlaybackController, server: KimaServer) {
        self.controller = controller
        self.server = server
        registerRemoteCommands()
    }

    // MARK: - Refresh

    /// Rebuild and push `MPNowPlayingInfoCenter.nowPlayingInfo` from the controller's state.
    /// - Parameter isUserAction: `true` for the feed's publish (a play, pause, seek, skip, item or speed change):
    ///   always pushes `ElapsedPlaybackTime`, resets the throttle and sets up the remote commands. `false` for the
    ///   1 Hz tick: while playing it does nothing until 5 s have passed since the last position push.
    func refresh(isUserAction: Bool = false) {
        guard let controller else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState  = .stopped
            return
        }

        // The one derived display value (ADR 0001): the published state maps from this, never a bare is-playing
        // read — during a fetch window it must offer pause, not play.
        let display = controller.transportDisplayState
        let clock = now()
        guard isUserAction || positionDue(display: display, at: clock) else { return }

        let item = controller.currentItem
        if isUserAction { configureRemoteCommands(longForm: item.isLongForm) }

        // Nothing loaded, or a long-form item whose meta is not set yet → clear the lock screen entirely.
        guard let item, let meta = item.metadata else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            MPNowPlayingInfoCenter.default().playbackState  = .stopped
            return
        }

        // Artwork follows the item and its resolved cover: a bare radio/shuffle/vibe track is hydrated with its
        // cover later under the same id, and that must still trigger a fetch. On an item change the art resets, so
        // it never carries across items.
        if lastArtworkItemId != item.id {
            lastArtworkItemId  = item.id
            lastArtworkCoverKey = nil
            currentArtwork = nil
            artworkFetchTask?.cancel()
        }
        let coverKey = meta.coverId ?? meta.coverURL?.absoluteString
        let coverChanged = coverKey != lastArtworkCoverKey
        if coverChanged { currentArtwork = nil }   // stale / newly-available cover

        publish(info(for: meta, duration: controller.duration, position: controller.currentTime,
                     speed: Double(controller.currentSpeed), display: display),
                displayState: display)
        lastPositionPushTime = clock

        if coverChanged {
            lastArtworkCoverKey = coverKey
            let url = meta.coverId.flatMap { CoverArtURL.url(base: server, coverId: $0, size: 512) } ?? meta.coverURL
            if let url { fetchArtwork(from: url) }
        }
    }

    // MARK: - Info

    /// While playing, the position is pushed at most every 5 s — the system advances the display from the last
    /// push using the playback rate. Paused (or any other state), it is always due: lock-screen scrubbing must be
    /// accurate.
    private func positionDue(display: PlaybackController.TransportDisplayState, at clock: CFTimeInterval) -> Bool {
        display != .playing || clock - lastPositionPushTime >= 5.0
    }

    /// The now-playing dictionary for `meta`. `speed` is the item's own rate (1 for music).
    private func info(for meta: CurrentItem.Metadata, duration: Double, position: Double, speed: Double,
                      display: PlaybackController.TransportDisplayState) -> [String: Any] {
        var info: [String: Any] = [:]
        info[MPMediaItemPropertyTitle] = meta.title
        if let artist = meta.artist { info[MPMediaItemPropertyArtist] = artist }
        if let album = meta.albumTitle { info[MPMediaItemPropertyAlbumTitle] = album }
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = position
        // `PlaybackRate` drives the OS elapsed-time extrapolation: a non-zero rate while paused makes the
        // lock-screen scrubber drift forward and snap back on each re-push, so it is zeroed unless sound is
        // playing. `DefaultPlaybackRate` always carries the chosen speed; CarPlay's rate button renders it as its
        // label. The pause glyph comes from `playbackState`.
        info[MPNowPlayingInfoPropertyPlaybackRate] = NSNumber(value: display == .playing ? speed : 0.0)
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = NSNumber(value: speed)
        return info
    }

    /// Hands `info` to the system with the current item's artwork, if it has loaded. The published
    /// playback state maps from the one derived display value (ticket 03, ADR 0001) — the glyph
    /// vocabulary translation lives here, downstream, so the audible extension never imports
    /// MediaPlayer and no surface re-derives from engine identity.
    private func publish(_ info: [String: Any], displayState: PlaybackController.TransportDisplayState) {
        var info = info
        if let currentArtwork { info[MPMediaItemPropertyArtwork] = currentArtwork }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState  = Self.playbackState(for: displayState)
    }

    /// Lock-screen reading of the derived display state: playing and waiting both show pause (a
    /// tap stops what you hear, or stops what is coming); retry, blocked and paused show play (a
    /// tap retries, starts after an ended interruption, or resumes); a resting session says
    /// stopped. The system offers no retry arrow — play is the honest glyph there, and the tap
    /// dispatches as retry through `togglePlayPause`'s own precedence.
    private static func playbackState(for display: PlaybackController.TransportDisplayState) -> MPNowPlayingPlaybackState {
        switch display {
        case .playing, .waiting:          return .playing
        case .retry, .blocked, .paused:   return .paused
        case .stopped:                    return .stopped
        }
    }

    // MARK: - Artwork download

    /// Fetch cover art for the playing item from an already-resolved URL and patch it into the live now-playing
    /// dict when it lands, never a full rebuild. Callers resolve the URL (`CoverArtURL` for music/audiobook,
    /// `meta.coverURL` for long-form).
    private func fetchArtwork(from url: URL) {
        artworkFetchTask?.cancel()

        // ImageCache.shared dedups, caches and attaches the auth header for our server host. The decode runs off
        // the main actor; the continuation resumes here on @MainActor with the decoded image.
        artworkFetchTask = Task { [weak self] in
            do {
                let image = try await ImageCache.shared.fetch(url: url)
                guard !Task.isCancelled else { return }
                guard let self else { return }

                // Store on self so subsequent refresh() calls include artwork without a fetch.
                let artwork = MPMediaItemArtwork(boundsSize: CGSize(width: 512, height: 512)) { _ in image }
                self.currentArtwork = artwork
                // Patch the lock screen without a full info rebuild.
                if var info = MPNowPlayingInfoCenter.default().nowPlayingInfo {
                    info[MPMediaItemPropertyArtwork] = artwork
                    MPNowPlayingInfoCenter.default().nowPlayingInfo = info
                }
            } catch {
                // Download failed or task was cancelled — no artwork, no crash.
            }
        }
    }
}
