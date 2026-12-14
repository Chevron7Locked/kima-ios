import Foundation

// MARK: - CarPlayPlayback
//
// Tap → player mapping for the browse tree. Every entry point drives `env.player`, the same `PlaybackController`
// the phone uses (via `CarPlayLink`); CarPlay never builds its own player. No CarPlay-framework import here.

@MainActor
enum CarPlayPlayback {

    /// Audiobooks and Continue both route through this, into `PlaybackController.openBook`, which
    /// owns the already-loaded guard and the detail fetch. False when the book couldn't be fetched
    /// (the caller says so).
    @discardableResult
    static func playAudiobook(id: String, resumeAt: Double? = nil, env: AppEnvironment) async -> Bool {
        await env.player.openBook(id: id, client: env.client, resumeAt: resumeAt)
    }

    /// Force-reload `id` at `resumeAt`, bypassing the shared dispatch's same-book guard that
    /// `playAudiobook(id:resumeAt:env:)` routes through. Used by "Start
    /// Over" (`resumeAt: 0`) and chapter rows (the chapter's book-absolute start), where the book may already be current
    /// but the user wants a re-seek, not a no-op. False when the book couldn't be fetched (the caller says so).
    @discardableResult
    static func restartAudiobook(id: String, at resumeAt: Double = 0, env: AppEnvironment) async -> Bool {
        guard let book = try? await env.client.getAudiobook(id: id) else { return false }
        await env.player.playAudiobook(book, client: env.client, resumeAt: resumeAt)
        return true
    }

    /// Podcasts tab: `episode` + `podcast` + `queue` are already in memory (fetched together via
    /// `getPodcast(id:)` when the episode list was pushed), so this is a synchronous hand-off.
    static func playPodcastEpisode(_ episode: Episode, podcast: Podcast, queue: [Episode], env: AppEnvironment) {
        env.player.playPodcastEpisode(episode, podcast: podcast, queue: queue, client: env.client)
    }

    /// Playlists tab: `items` is the FULL (untruncated) track list for the playlist, even when
    /// the visible CarPlay rows were capped for the list-item limit — the player queue should
    /// still contain every track so skip/next behaves like the phone app.
    static func playPlaylistTrack(at index: Int, items: [PlaylistItem], env: AppEnvironment) {
        env.player.play(tracks: items.map(\.asTrack), startAt: index)
    }
}
