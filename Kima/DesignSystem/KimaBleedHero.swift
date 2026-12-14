import SwiftUI

/// The top of a detail page whose art leads: the art edge to edge from the top of the screen, dissolving into the
/// page's room (`kimaCoverRoom`), the page's name and lines over the fade, its actions below. Square on iPhone, 4:3
/// on regular width so the art stays short of the screen's height. It stretches on a pull-down.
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
    @Environment(\.kimaBarTitle) private var barTitle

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
        .onChange(of: topInset, initial: true) { [barTitle] _, inset in barTitle?.barBottom = inset }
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

/// A bleed hero's name: large, up to three lines, shrinking to fit rather than wrapping word by word. Once it scrolls
/// up under the top bar, the page's name shows small in the bar (`kimaCoverRoom` lays it there).
struct KimaBleedHeroTitle: View {
    let text: String

    @Environment(\.kimaBarTitle) private var barTitle

    var body: some View {
        let barBottom = barTitle?.barBottom ?? 0
        Text(text.lowercased())
            .font(KimaType.hero)
            .foregroundStyle(KimaColor.textPrimary)
            .tracking(-0.6)
            .lineLimit(3)
            .minimumScaleFactor(0.6)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
            .onGeometryChange(for: Bool.self) { barBottom > 0 && $0.frame(in: .global).maxY < barBottom } action: { [barTitle] under in
                barTitle?.shows = under
            }
            .onChange(of: text, initial: true) { [barTitle] _, name in barTitle?.text = name }
            // A lazy page drops its hero once it is scrolled well past; on a page the hero only leaves upwards.
            .onDisappear { [barTitle] in barTitle?.shows = true }
    }
}

/// The page's name in the top bar, shown once the hero's name has scrolled under it. Written by the hero, read by
/// the bar's name and the page's mask: the page that owns it never re-renders as it changes, so its scroll is
/// undisturbed.
@MainActor
@Observable
final class KimaBarTitle {
    var text = ""
    var shows = false
    /// The bottom of the top bar, in window points (status bar and navigation bar).
    var barBottom: CGFloat = 0
}

extension EnvironmentValues {
    /// Set by `kimaCoverRoom`; nil elsewhere, where a hero's name stays put.
    @Entry var kimaBarTitle: KimaBarTitle? = nil
}

/// While the bar shows the page's name, the page's content fades out before it reaches the bar, so nothing runs
/// under the name. Apply as a mask over the page, ignoring the safe area; it takes the status bar's own cover
/// (`kimaScrollTopGround`) down to the bottom of the bar.
struct KimaBarTitleMask: View {
    let title: KimaBarTitle

    var body: some View {
        let fade: CGFloat = 24
        // One structure at every value, so the mask is never swapped for another view mid-scroll.
        VStack(spacing: 0) {
            Color.black.opacity(title.shows ? 0 : 1)
                .frame(height: max(0, title.barBottom - fade))
            LinearGradient(colors: [.black.opacity(title.shows ? 0 : 1), .black], startPoint: .top, endPoint: .bottom)
                .frame(height: fade)
            Color.black
        }
        .animation(.easeOut(duration: 0.2), value: title.shows)
    }
}

/// The top bar's small name: fades in as the hero's name goes under the bar, out as it comes back.
struct KimaBarTitleView: View {
    let title: KimaBarTitle

    var body: some View {
        Text(title.text.lowercased())
            .font(KimaType.headline)
            .foregroundStyle(KimaColor.textPrimary)
            .lineLimit(1)
            .opacity(title.shows ? 1 : 0)
            .animation(.easeOut(duration: 0.2), value: title.shows)
            .accessibilityHidden(!title.shows)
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
