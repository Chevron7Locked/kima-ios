import SwiftUI

/// Home's lead card under the greeting: the first made-for-you mix, large, in the colour of its first cover. Tapping
/// anywhere on it plays the mix from the top; the amber disc spins while the mix's tracks are fetched.
struct TodaysPickCard: View {
    let mix: HomeMix
    let isStarting: Bool
    let onPlay: () -> Void

    var body: some View {
        KimaFeatureCard(
            coverId: mix.coverUrls.first,
            title: mix.name,
            titleFont: KimaType.pageTitle,
            byline: mix.description,
            detail: mix.trackCount == 1 ? "1 track" : "\(mix.trackCount) tracks",
            isLoading: isStarting,
            spokenPrefix: "today's pick",
            onPlay: onPlay
        ) {
            PlaylistMosaicView(coverIds: mix.coverUrls, cellSize: 256, fitsCovers: true)
        }
        .accessibilityHint("plays the mix")
        .accessibilityIdentifier("todays-pick")
        .padding(.horizontal, KimaSpacing.lg)
        .padding(.vertical, KimaSpacing.md)
    }
}
