import SwiftUI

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

extension InsettableShape {
    /// The same filled, edged shape drawn on its own, for a disc or badge that holds nothing.
    func kimaOutlinedFill<Fill: ShapeStyle>(
        _ fill: Fill,
        edge: Color = KimaColor.hairline,
        edgeWidth: CGFloat = 1
    ) -> some View {
        self.fill(fill)
            .overlay(strokeBorder(edge, lineWidth: edgeWidth))
    }
}
