import SwiftUI

/// A detail page's one amber control: a 48pt play/pause disc with a dark glyph (album, artist, playlist, podcast,
/// audiobook, audiobook series, shared track).
struct KimaHeroPlayButton: View {
    var isAudible = false
    var label: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            KimaHeroPlayDisc(isAudible: isAudible)
        }
        // The card press: a small dip and a soft tap.
        .buttonStyle(.kimaCard)
        .accessibilityLabel(label ?? (isAudible ? "pause" : "play"))
        // Stable test hook ("hero-play"): a detail page's one amber control; pages hold at most one.
        .accessibilityIdentifier("hero-play")
    }
}

/// The hero play's look without the button, for a card that plays wherever it is tapped. `isLoading`: the play is
/// being fetched, so a spinner stands in for the glyph.
struct KimaHeroPlayDisc: View {
    var isAudible = false
    var isLoading = false

    var body: some View {
        ZStack {
            Circle().fill(KimaColor.brand)
            if isLoading {
                ProgressView().tint(KimaColor.onBrand)
            } else {
                Image(systemName: isAudible ? "pause.fill" : "play.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(KimaColor.onBrand)
                    .offset(x: isAudible ? 0 : 1)
                    .contentTransition(.symbolEffect(.replace))
            }
        }
        .frame(width: 48, height: 48)
    }
}
