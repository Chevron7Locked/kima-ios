import SwiftUI

// MARK: - LibraryMasthead

/// The library's masthead: the title, then one card holding how much of the library has been played (a large
/// meter), a band split by each mood's share of the library in the vibe map's colours, and how many tracks are
/// still unplayed. Until the stats arrive (or on a server without them) the card shows the active tab's count.
struct LibraryMasthead: View {
    /// e.g. 7 for "7% of library played"; nil until loaded.
    let playedPercent: Int?
    /// e.g. "6,412 tracks never played".
    let neverPlayedLine: String?
    /// The active tab's count, e.g. "315 artists".
    let fallback: String
    let moods: [LibraryMoods.Share]

    private static let radius: CGFloat = 16

    var body: some View {
        VStack(alignment: .leading, spacing: KimaSpacing.md) {
            Text("library")
                .font(KimaType.pageTitle)
                .foregroundStyle(KimaColor.textPrimary)
                .tracking(-0.4)
                .lineLimit(1)

            VStack(alignment: .leading, spacing: KimaSpacing.md) {
                if let playedPercent { meter(playedPercent) }
                moodBand
                if let line = neverPlayedLine ?? (playedPercent == nil ? fallback : nil) {
                    Text(line)
                        .font(KimaType.caption)
                        .foregroundStyle(KimaColor.textSecondary)
                        .monospacedDigit()
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .contentTransition(.opacity)
                }
            }
            .animation(.easeOut(duration: 0.25), value: playedPercent)
            .padding(KimaSpacing.lg)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: Self.radius, style: .continuous)
                    .fill(KimaColor.fillQuiet)
                    .overlay {
                        LinearGradient(colors: [leadMoodColour.opacity(0.22), .clear],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)
                            .clipShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
                    }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, KimaSpacing.lg)
        .padding(.top, KimaSpacing.md)
        .padding(.bottom, KimaSpacing.lg)
    }

    private func meter(_ percent: Int) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: KimaSpacing.sm) {
            Text("\(percent)%")
                .font(.custom("BricolageGrotesque-Bold", size: 64, relativeTo: .largeTitle))
                .tracking(-1)
                .monospacedDigit()
                .foregroundStyle(KimaColor.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text("of library played")
                .font(KimaType.bodyStrong)
                .foregroundStyle(KimaColor.textSecondary)
                .lineLimit(1)
        }
        .accessibilityElement(children: .combine)
    }

    /// The card's wash takes the library's largest mood; the app's ambient violet until the vibe map loads.
    private var leadMoodColour: Color {
        moods.max(by: { $0.fraction < $1.fraction }).map { VibeMoodPalette.mapColor(for: $0.key) } ?? KimaColor.ambient
    }

    /// One 10pt bar, each mood's stretch as wide as its share; a faint track until the vibe map loads.
    private var moodBand: some View {
        GeometryReader { geo in
            HStack(spacing: 0) {
                ForEach(moods) { share in
                    Rectangle()
                        .fill(VibeMoodPalette.mapColor(for: share.key))
                        .frame(width: geo.size.width * share.fraction)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(KimaColor.fillQuiet)
            .clipShape(Capsule())
            .animation(.easeOut(duration: 0.4), value: moods)
        }
        .frame(height: 10)
        .accessibilityElement()
        .accessibilityLabel("moods: " + moods.map {
            "\(VibeMoodPalette.label(for: $0.key)) \(Int(($0.fraction * 100).rounded()))%"
        }.joined(separator: ", "))
        .accessibilityHidden(moods.isEmpty)
    }
}
