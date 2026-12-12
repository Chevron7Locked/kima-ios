import SwiftUI

/// Home's lead card under the greeting: the first made-for-you mix, large, in the colour of its first cover. Tapping
/// anywhere on it plays the mix from the top; the amber disc spins while the mix's tracks are fetched.
struct TodaysPickCard: View {
    let mix: HomeMix
    let isStarting: Bool
    let onPlay: () -> Void

    @Environment(AppEnvironment.self) private var env
    @State private var palette: CoverArtPalette? = nil

    private static let artSide: CGFloat = 128
    private static let radius: CGFloat = 16

    private var coverId: String? { mix.coverUrls.first }

    var body: some View {
        let room = KimaRoom(palette: palette)
        Button(action: onPlay) {
            HStack(alignment: .center, spacing: KimaSpacing.lg) {
                PlaylistMosaicView(coverIds: mix.coverUrls, cellSize: 256, fitsCovers: true)
                    .frame(width: Self.artSide, height: Self.artSide)
                    .clipShape(RoundedRectangle(cornerRadius: KimaRadius.card, style: .continuous))
                    .shadow(color: room.depth, radius: 18, x: 0, y: 10)
                VStack(alignment: .leading, spacing: KimaSpacing.xs) {
                    Text(mix.name.lowercased())
                        .font(KimaType.pageTitle)
                        .foregroundStyle(KimaColor.textPrimary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                    if !mix.description.isEmpty {
                        Text(mix.description.lowercased())
                            .font(KimaType.bodyStrong)
                            .foregroundStyle(room.ink)
                            .lineLimit(2)
                    }
                    Spacer(minLength: KimaSpacing.sm)
                    HStack(spacing: KimaSpacing.md) {
                        KimaHeroPlayDisc(isLoading: isStarting)
                        Text(mix.trackCount == 1 ? "1 track" : "\(mix.trackCount) tracks")
                            .font(KimaType.caption)
                            .monospacedDigit()
                            .foregroundStyle(KimaColor.textSecondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(minHeight: Self.artSide)
            .padding(KimaSpacing.lg)
            .background {
                ZStack {
                    room.ground
                    KimaCoverColourBackdrop(coverId: coverId, palette: palette, topOpacity: 0.35, midOpacity: 0.55)
                        .opacity(0.7)
                }
            }
            .kimaArtworkTile(cornerRadius: Self.radius)
            .contentShape(RoundedRectangle(cornerRadius: Self.radius, style: .continuous))
        }
        .buttonStyle(.kimaCard)
        .disabled(isStarting)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("today's pick: \(mix.name.lowercased()), \(mix.trackCount) tracks")
        .accessibilityHint("plays the mix")
        .accessibilityAddTraits(.isButton)
        .accessibilityIdentifier("todays-pick")
        .padding(.horizontal, KimaSpacing.lg)
        .padding(.vertical, KimaSpacing.md)
        .task(id: coverId) {
            let landed = await CoverArtColor.palette(coverId: coverId, server: env.server)
            withAnimation(.easeOut(duration: 0.4)) { palette = landed }
        }
    }
}
