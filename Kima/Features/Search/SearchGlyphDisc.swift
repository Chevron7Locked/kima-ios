import SwiftUI

/// A symbol on a hairline-edged surface disc: the search entry rows and the empty states.
struct SearchGlyphDisc: View {
    let systemName: String
    var diameter: CGFloat = 72
    var glyphSize: CGFloat = 26
    var weight: Font.Weight = .light
    var tint: Color = KimaColor.textMuted

    var body: some View {
        ZStack {
            Circle()
                .fill(KimaColor.surface)
                .frame(width: diameter, height: diameter)
                .overlay(Circle().strokeBorder(KimaColor.hairline, lineWidth: 1))
            Image(systemName: systemName)
                .font(.system(size: glyphSize, weight: weight))
                .foregroundStyle(tint)
        }
    }
}
