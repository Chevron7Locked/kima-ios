import SwiftUI

// MARK: - Outlined fill

extension View {
    /// A filled shape behind the view with a stroke along its inside edge: the app's pills, chips,
    /// input wells, cards and glass discs. Unlike `kimaArtworkTile` it does not clip the content.
    func kimaOutlinedFill<Fill: ShapeStyle, S: InsettableShape>(
        _ fill: Fill,
        in shape: S,
        edge: Color = KimaColor.hairline,
        edgeWidth: CGFloat = 1
    ) -> some View {
        background(fill, in: shape)
            .overlay(shape.strokeBorder(edge, lineWidth: edgeWidth))
    }
}
