import SwiftUI

/// Reads the top inset (status bar + navigation bar) before the scrolling content inside ignores it,
/// so a hero backdrop can reach the top edge while the hero's text clears the bars.
struct KimaTopInsetReader<Content: View>: View {
    @ViewBuilder let content: (_ topInset: CGFloat) -> Content

    var body: some View {
        GeometryReader { proxy in content(proxy.safeAreaInsets.top) }
    }
}

/// A cover's art, heavily blurred and darkened, filling a backdrop; the page colour until the art has loaded.
/// The caller loads the image.
struct KimaBlurredCoverBackdrop: View {
    let image: UIImage?

    var body: some View {
        Group {
            if let image {
                KimaPreblurredImage(image: image, radius: 44)
                    .overlay(Color.black.opacity(0.52))
            } else {
                KimaColor.base
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
    }
}

/// A cover-coloured backdrop (the feature card's): the cover blurred and darkened with the palette gradient over it
/// at the given opacities. Loads the art itself; the caller owns `palette`.
struct KimaCoverColourBackdrop: View {
    let coverId: String?
    let palette: CoverArtPalette?
    let topOpacity: Double
    let midOpacity: Double

    @Environment(AppEnvironment.self) private var env
    @State private var image: UIImage? = nil

    var body: some View {
        ZStack {
            KimaBlurredCoverBackdrop(image: image)
            PaletteBackdropGradient(palette: palette, topOpacity: topOpacity, midOpacity: midOpacity, lowerOpacity: 0.90)
        }
        .task(id: coverId) {
            guard let id = coverId,
                  let url = CoverArtURL.url(base: env.server, coverId: id, size: 300) else {
                image = nil; return
            }
            image = try? await ImageCache.shared.fetch(url: url)
        }
    }
}

extension View {
    /// Widens a hero's art past the page's readable-width column (`kimaReadableWidth`) out to the screen
    /// edges, so on iPad the art runs full width with no hard sides while the content stays in the column.
    /// No change when the screen is no wider than the column (iPhone).
    func kimaColumnBleed() -> some View {
        modifier(KimaColumnBleed())
    }

    /// Turns off the system's top scroll-edge effect (iOS 26), which would dim a hero's colour under the bars.
    func kimaHiddenTopScrollEdge() -> some View {
        modifier(HiddenTopScrollEdge())
    }
}

private struct HiddenTopScrollEdge: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.scrollEdgeEffectHidden(true, for: .top)
        } else {
            content
        }
    }
}

private struct KimaColumnBleed: ViewModifier {
    @Environment(AppEnvironment.self) private var env

    func body(content: Content) -> some View {
        content.padding(.horizontal, -KimaLayout.columnBleed(viewport: env.viewportWidth))
    }
}
