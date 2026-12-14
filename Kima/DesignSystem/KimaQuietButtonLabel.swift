import SwiftUI

extension View {
    /// The quiet secondary button label: headline text on a raised card, no brand colour.
    /// A destructive step that is armed passes `KimaColor.dangerFill`.
    func kimaQuietButtonLabel(fill: Color = KimaColor.surfaceRaised) -> some View {
        font(KimaType.headline)
            .foregroundStyle(KimaColor.textPrimary)
            .padding(.horizontal, KimaSpacing.lg)
            .padding(.vertical, KimaSpacing.md)
            .background(fill, in: RoundedRectangle(cornerRadius: KimaRadius.card))
    }
}
