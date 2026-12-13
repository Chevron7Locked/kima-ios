import SwiftUI

/// A page's lead card: one thing, large, in the colour of its cover. The art sits on the left; the title, a byline in
/// the cover's ink, an optional progress bar and the page's one amber play disc with a short detail stack on the right.
/// Tapping anywhere on it plays. Home's today's pick and the audiobooks and podcasts tabs open on one.
struct KimaFeatureCard<Art: View>: View {
    /// The cover the card takes its colour from.
    let coverId: String?
    let title: String
    var titleFont: Font = KimaType.figure
    let byline: String?
    /// Beside the play disc: "12 tracks", "2h 10m left".
    let detail: String
    /// 0–1 when the thing is partway through.
    var progress: Double? = nil
    /// Spins the disc and holds the card while what it plays is being fetched.
    var isLoading = false
    /// The disc shows pause while the card's thing is what is sounding.
    var isAudible = false
    /// Spoken before the card's words, e.g. "today's pick".
    var spokenPrefix: String? = nil
    let onPlay: () -> Void
    @ViewBuilder let art: () -> Art

    @Environment(AppEnvironment.self) private var env
    @State private var palette: CoverArtPalette? = nil

    private static var artSide: CGFloat { 128 }
    private static var radius: CGFloat { 16 }

    var body: some View {
        let room = KimaRoom(palette: palette)
        Button(action: onPlay) {
            HStack(alignment: .center, spacing: KimaSpacing.lg) {
                art()
                    .frame(width: Self.artSide, height: Self.artSide)
                    .clipShape(RoundedRectangle(cornerRadius: KimaRadius.card, style: .continuous))
                    .shadow(color: room.depth, radius: 18, x: 0, y: 10)
                VStack(alignment: .leading, spacing: KimaSpacing.xs) {
                    Text(title.lowercased())
                        .font(titleFont)
                        .foregroundStyle(KimaColor.textPrimary)
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                    if let byline, !byline.isEmpty {
                        Text(byline.lowercased())
                            .font(KimaType.bodyStrong)
                            .foregroundStyle(room.ink)
                            .lineLimit(2)
                    }
                    Spacer(minLength: KimaSpacing.sm)
                    if let progress {
                        KimaProgressBar(fraction: progress, height: 4, track: KimaColor.fillQuiet)
                            .frame(height: 4)
                            .padding(.bottom, KimaSpacing.xs)
                    }
                    HStack(spacing: KimaSpacing.md) {
                        KimaHeroPlayDisc(isAudible: isAudible, isLoading: isLoading)
                        Text(detail)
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
        .disabled(isLoading)
        // Set on the Button itself: wrapped in `.accessibilityElement(children: .ignore)`, the Button stayed the
        // element and kept the label it builds from its children ("album artwork, …"), so these never landed.
        .accessibilityLabel((spokenPrefix.map { "\($0): " } ?? "")
            + [title, byline, detail].compactMap { $0?.lowercased() }.filter { !$0.isEmpty }.joined(separator: ", "))
        .task(id: coverId) {
            let landed = await CoverArtColor.palette(coverId: coverId, server: env.server)
            withAnimation(.easeOut(duration: 0.4)) { palette = landed }
        }
    }
}
