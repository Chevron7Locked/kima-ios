import SwiftUI
import UIKit

/// A detail page's colours, taken from its cover: the page ground runs from the cover's dark colour at the top to a
/// near-black floor, the byline takes its bright colour, and the secondary controls a glass of it. A cover with no
/// colour worth taking (none, or grey) gives the app's violet instead.
struct KimaRoom: Equatable {
    /// The cover's palette, or nil when the room falls back to violet.
    let palette: CoverArtPalette?

    init(palette: CoverArtPalette?) {
        self.palette = palette.flatMap { Self.isColourful($0) ? $0 : nil }
    }

    private var dark: Color { palette?.darkVibrant ?? KimaColor.ambient }
    private var muted: Color { palette?.darkMuted ?? KimaColor.ambient }
    private var bright: Color { palette?.vibrant ?? KimaColor.ambient }

    /// Top of the page: the cover's dark colour, held dark enough for text at 4.5:1.
    var top: Color { dark.mix(with: KimaColor.base, by: 0.45) }
    /// The page's floor, from halfway down.
    var floor: Color { muted.mix(with: KimaColor.base, by: 0.72) }
    /// Text in the cover's colour: its bright colour lifted toward the text colour so it reads on the room.
    var ink: Color { bright.mix(with: KimaColor.textPrimary, by: 0.55) }
    /// Ground for the secondary controls.
    var glass: Color { bright.mix(with: KimaColor.base, by: 0.55).opacity(0.55) }
    /// Ring around the secondary controls.
    var rim: Color { ink.opacity(0.22) }
    /// The art's cast shadow: depth in the cover's own colour.
    var depth: Color { dark.mix(with: .black, by: 0.3).opacity(0.75) }

    var ground: some View {
        LinearGradient(stops: [.init(color: top, location: 0), .init(color: floor, location: 0.55),
                               .init(color: floor, location: 1)],
                       startPoint: .top, endPoint: .bottom)
    }

    /// Below this saturation the cover reads as grey, and a grey page is duller than the violet one.
    private static let minSaturation: CGFloat = 0.2

    private static func isColourful(_ palette: CoverArtPalette) -> Bool {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        guard UIColor(palette.vibrant).getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        else { return false }
        return saturation >= minSaturation
    }
}

extension EnvironmentValues {
    /// The room the view sits in; nil off a detail page. Secondary controls take its glass when set.
    @Entry var kimaRoom: KimaRoom? = nil
}

extension View {
    /// For a detail page's scroll view (ignoring the top safe area): the page takes its cover's colours. Loads the
    /// cover's palette, lays the room's ground behind the whole page, hands the room to the controls on it, keeps
    /// the status bar clear once the page scrolls, and shows the page's name in the top bar once its hero's name has
    /// scrolled under it. The colour fades in when the palette lands.
    func kimaCoverRoom(coverId: String?) -> some View {
        modifier(KimaCoverRoom(coverId: coverId))
    }
}

private struct KimaCoverRoom: ViewModifier {
    let coverId: String?

    @State private var palette: CoverArtPalette? = nil
    @State private var barTitle = KimaBarTitle()

    func body(content: Content) -> some View {
        let room = KimaRoom(palette: palette)
        content
            .kimaHiddenTopScrollEdge()
            .kimaScrollTopGround()
            .environment(\.kimaRoom, room)
            .environment(\.kimaBarTitle, barTitle)
            .mask { KimaBarTitleMask(title: barTitle).ignoresSafeArea() }
            .toolbar {
                ToolbarItem(placement: .principal) { KimaBarTitleView(title: barTitle) }
            }
            .background { room.ground.ignoresSafeArea() }
            .kimaLoadsPalette(coverId: coverId, into: $palette)
    }
}

extension View {
    /// Loads the cover's palette into `palette` whenever `coverId` changes; the colour fades in when it lands.
    /// The one place a page or card takes a cover's colours (`kimaCoverRoom` and `KimaFeatureCard` both use it).
    func kimaLoadsPalette(coverId: String?, into palette: Binding<CoverArtPalette?>) -> some View {
        modifier(KimaPaletteLoader(coverId: coverId, palette: palette))
    }
}

private struct KimaPaletteLoader: ViewModifier {
    let coverId: String?
    @Binding var palette: CoverArtPalette?

    @Environment(AppEnvironment.self) private var env

    func body(content: Content) -> some View {
        content.task(id: coverId) {
            let landed = await CoverArtColor.palette(coverId: coverId, server: env.server)
            withAnimation(.easeOut(duration: 0.4)) { palette = landed }
        }
    }
}
