import SwiftUI

extension View {
    /// Content clipped to a continuous rounded rectangle with the shared 1pt hairline edge: every
    /// cover, thumbnail and art placeholder, and the card plates that clip what they hold (pass
    /// `KimaRadius.card`; heroes pass `KimaRadius.hero`). Extras such as badges stay outside it.
    /// Circular avatars and the 0.5pt sleeve frame are their own treatments.
    func kimaArtworkTile(cornerRadius: CGFloat = KimaRadius.image) -> some View {
        clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(KimaColor.hairline, lineWidth: 1)
            )
    }
}
