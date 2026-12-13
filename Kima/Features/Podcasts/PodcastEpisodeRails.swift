import SwiftUI

// MARK: - PodcastEpisodeRails

/// The top of the podcasts page, from the server's listening list: "continue listening" (episodes partway through,
/// with what is left) and "new episodes" (each followed show's newest one while unplayed). The page leads with one
/// episode large: the first one partway through, or the newest when none is. Tapping it plays the episode (or pauses
/// it when it is the one playing). In the rails a card opens its show; its play badge plays or pauses the episode.
/// Each section hides when empty.
struct PodcastEpisodeRails: View {
    let continueItems: [PodcastListeningRow]
    let newItems: [PodcastListeningRow]
    /// The full show for a row, so the player names it and "go to show" opens it.
    let podcast: (PodcastListeningShow) -> Podcast
    let onOpenShow: (String) -> Void

    @Environment(AppEnvironment.self) private var env
    @Environment(PlaybackController.self) private var player

    private static let cardWidth: CGFloat = 132

    var body: some View {
        if let lead = continueItems.first {
            KimaSectionHeader(title: "continue listening")
            leadCard(lead, detail: timeLeft)
            rail(Array(continueItems.dropFirst()), detail: timeLeft)
        }
        if !newItems.isEmpty {
            KimaSectionHeader(title: "new episodes")
            if continueItems.isEmpty, let lead = newItems.first {
                leadCard(lead, detail: released)
                rail(Array(newItems.dropFirst()), detail: released)
            } else {
                rail(newItems, detail: released)
            }
        }
    }

    private func timeLeft(_ item: PodcastListeningRow) -> String {
        "\(max(0, item.episode.duration - (item.episode.progress?.currentTime ?? 0)).lengthLabel) left"
    }

    private func released(_ item: PodcastListeningRow) -> String {
        item.episode.publishedAt.podcastDateDisplay
    }

    private func leadCard(_ item: PodcastListeningRow, detail: (PodcastListeningRow) -> String) -> some View {
        let cover = item.episode.coverUrl ?? item.podcast.coverUrl
        return KimaFeatureCard(
            coverId: cover,
            title: item.episode.title,
            byline: item.podcast.title,
            detail: detail(item),
            progress: partway(item.episode),
            isAudible: isAudible(item.episode),
            onPlay: { play(item) }
        ) {
            CoverArtImage(coverId: cover, size: 512, cornerRadius: 0, placeholderSymbol: "mic")
        }
        .accessibilityHint(isAudible(item.episode) ? "pauses the episode" : "plays the episode")
        .accessibilityIdentifier("lead-card")
        .padding(.horizontal, KimaSpacing.lg)
        .padding(.bottom, KimaSpacing.md)
    }

    /// 0–1 for an episode partway through; nil when unstarted or finished.
    private func partway(_ episode: PodcastListeningEpisode) -> Double? {
        guard let p = episode.progress, p.currentTime > 0, !p.isFinished else { return nil }
        return p.progress / 100
    }

    @ViewBuilder
    private func rail(_ items: [PodcastListeningRow], detail: @escaping (PodcastListeningRow) -> String) -> some View {
        if !items.isEmpty { railRow(items, detail: detail) }
    }

    private func railRow(_ items: [PodcastListeningRow], detail: @escaping (PodcastListeningRow) -> String) -> some View {
        KimaRail(tileWidth: Self.cardWidth) { width in
            ForEach(items) { item in
                KimaCoverCard(
                    title: item.episode.title,
                    // What is left or when it came out goes first: a long show name truncates after it.
                    subtitle: "\(detail(item)) · \(item.podcast.title)",
                    titleLines: 2,
                    isAudible: isAudible(item.episode),
                    onPlay: { play(item) },
                    onTap: { onOpenShow(item.podcast.id) }
                ) {
                    CoverArtImage(coverId: item.episode.coverUrl ?? item.podcast.coverUrl, size: 256, cornerRadius: 0,
                                  placeholderSymbol: "mic")
                        .overlay(alignment: .bottom) { progressBar(item.episode) }
                }
                .frame(width: width)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("\(item.episode.title), \(item.podcast.title), \(detail(item))")
            }
        }
    }

    /// Flush with the cover's bottom edge, under the play badge; only for an episode partway through.
    @ViewBuilder
    private func progressBar(_ episode: PodcastListeningEpisode) -> some View {
        if let fraction = partway(episode) {
            KimaProgressBar(fraction: fraction, track: Color.black.opacity(0.45))
        }
    }

    /// Whether this episode's sound is audible (ADR 0001): the row light, never the tap.
    private func isAudible(_ episode: PodcastListeningEpisode) -> Bool {
        player.audiblePodcastEpisodeId == episode.id
    }

    /// The episode on its own: what plays after it comes from the server when it ends.
    private func play(_ item: PodcastListeningRow) {
        if player.currentItem?.episodeId == item.episode.id {
            player.togglePlayPause()
            return
        }
        let episode = item.episode.asEpisode
        player.playPodcastEpisode(episode, podcast: podcast(item.podcast), queue: [episode], client: env.client)
    }
}
