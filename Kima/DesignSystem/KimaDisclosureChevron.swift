import SwiftUI

/// The trailing chevron on a row that opens another screen.
struct KimaDisclosureChevron: View {
    var body: some View {
        Image(systemName: "chevron.right")
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(KimaColor.textMuted)
    }
}
