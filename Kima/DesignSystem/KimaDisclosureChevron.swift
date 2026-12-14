import SwiftUI

/// The trailing chevron on a row that opens another screen.
struct KimaDisclosureChevron: View {
    var size: CGFloat = 12

    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(KimaColor.textMuted)
    }
}
