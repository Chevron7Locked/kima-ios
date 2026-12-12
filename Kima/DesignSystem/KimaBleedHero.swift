import SwiftUI

/// The top of a detail page whose art leads: the art edge to edge from the top of the screen, dissolving into the
/// page's room (`kimaCoverRoom`), the page's name and lines over the fade, its actions below. Square on iPhone; 4:3
/// on regular width, so on iPad the art doesn't fill the screen. It stretches on a pull-down.
/// `art` is the bare art (`fillsContainer` art fills the frame); the hero sizes, crops and fades it.
/// `onArtTap` makes the art a button (open the cover full screen). Without `actions`, the page lays its own action
/// row under the hero.
struct KimaBleedHero<Art: View, Info: View, Actions: View>: View {
    let topInset: CGFloat
    var onArtTap: (() -> Void)? = nil
    @ViewBuilder let art: () -> Art
    @ViewBuilder let info: () -> Info
    @ViewBuilder let actions: () -> Actions

    @Environment(\.horizontalSizeClass) private var sizeClass

    init(topInset: CGFloat, onArtTap: (() -> Void)? = nil, @ViewBuilder art: @escaping () -> Art,
         @ViewBuilder info: @escaping () -> Info, @ViewBuilder actions: @escaping () -> Actions) {
        self.topInset = topInset
        self.onArtTap = onArtTap
        self.art = art
        self.info = info
        self.actions = actions
    }

    var body: some View {
        VStack(alignment: .leading, spacing: KimaSpacing.lg) {
            ZStack(alignment: .bottomLeading) {
                bleed
                VStack(alignment: .leading, spacing: KimaSpacing.xs) {
                    info()
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, KimaSpacing.lg)
                // A long name at a large text size grows the hero rather than running under the bars.
                .padding(.top, topInset + KimaSpacing.xxl)
            }
            actions()
                .padding(.horizontal, KimaSpacing.lg)
        }
        .padding(.bottom, KimaSpacing.sm)
    }

    private var bleed: some View {
        Color.clear
            .aspectRatio(sizeClass == .regular ? 4 / 3 : 1, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .overlay {
                ZStack {
                    art()
                    // Under the name the art goes soft as well as dark, so lettering on the cover doesn't fight it.
                    art()
                        .blur(radius: 18)
                        .mask {
                            LinearGradient(stops: [.init(color: .clear, location: 0.45), .init(color: .black, location: 0.8)],
                                           startPoint: .top, endPoint: .bottom)
                        }
                        .accessibilityHidden(true)
                }
                .clipped()
                .mask {
                    LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.42),
                                           .init(color: .black.opacity(0.35), location: 0.78), .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                // Keeps the status bar and back button legible on a pale cover.
                .overlay(alignment: .top) {
                    LinearGradient(colors: [KimaColor.base.opacity(0.5), .clear], startPoint: .top, endPoint: .bottom)
                        .frame(height: topInset + KimaSpacing.xxl)
                        .allowsHitTesting(false)
                }
                // On iPad the art runs past the page's column to the screen edges, at the column's height.
                .kimaColumnBleed()
            }
            .visualEffect { content, proxy in
                // Pulled down past the top: grow from the bottom edge so the art still meets the top of the screen.
                let pulled = max(0, proxy.frame(in: .scrollView).minY)
                return content.scaleEffect(1 + pulled / max(proxy.size.height, 1), anchor: .bottom)
            }
            .contentShape(Rectangle())
            .onTapGesture { onArtTap?() }
            .allowsHitTesting(onArtTap != nil)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("cover")
            .accessibilityAddTraits(onArtTap == nil ? [] : .isButton)
            .accessibilityHint(onArtTap == nil ? "" : "opens the cover full screen")
            .accessibilityHidden(onArtTap == nil)
    }
}

extension KimaBleedHero where Actions == EmptyView {
    init(topInset: CGFloat, onArtTap: (() -> Void)? = nil, @ViewBuilder art: @escaping () -> Art,
         @ViewBuilder info: @escaping () -> Info) {
        self.init(topInset: topInset, onArtTap: onArtTap, art: art, info: info) { EmptyView() }
    }
}

/// A bleed hero's name: large, up to three lines, shrinking to fit rather than wrapping word by word.
struct KimaBleedHeroTitle: View {
    let text: String

    var body: some View {
        Text(text.lowercased())
            .font(KimaType.hero)
            .foregroundStyle(KimaColor.textPrimary)
            .tracking(-0.6)
            .lineLimit(3)
            .minimumScaleFactor(0.6)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

/// The line under a bleed hero's name: who made it, in the room's colour.
struct KimaBleedHeroByline: View {
    let text: String

    @Environment(\.kimaRoom) private var room

    var body: some View {
        Text(text.lowercased())
            .font(KimaType.headline)
            .foregroundStyle(room?.ink ?? KimaColor.textSecondary)
            .lineLimit(2)
    }
}

/// A bleed hero's fact line (length, count, year, genre): the parts joined with " · " on one line.
struct KimaBleedHeroMeta: View {
    let parts: [String]

    var body: some View {
        if !parts.isEmpty {
            Text(parts.joined(separator: " · "))
                .font(KimaType.caption)
                .monospacedDigit()
                .foregroundStyle(KimaColor.textSecondary)
                .lineLimit(1)
        }
    }
}
