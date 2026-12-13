import SwiftUI

// MARK: - Card press physics

/// Shared press feel for card-style buttons (covers, tiles, rail cards): a tight, fully-damped
/// spring scale-down while held — picking up a physical object, not a bouncy toy. No overshoot
/// (`dampingFraction` ≥ 0.8): motion should read as precise, never elastic.
struct KimaCardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1.0)
            .animation(.spring(response: 0.28, dampingFraction: 0.82), value: configuration.isPressed)
            // A soft tap the moment the card is pressed — every cover/tile across the app.
            .sensoryFeedback(trigger: configuration.isPressed) { _, pressed in
                pressed ? .impact(weight: .light, intensity: 0.6) : nil
            }
    }
}

extension ButtonStyle where Self == KimaCardPressStyle {
    /// The shared card-press spring — use in place of `.plain` on cover/tile card buttons.
    static var kimaCard: KimaCardPressStyle { KimaCardPressStyle() }
}

/// Press feel for list rows (track rows): a faint fill under the row while held, bleeding into the margin like
/// TrackRow's now-playing wash, so the touch lands visibly without moving the list.
struct KimaRowPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: KimaRadius.card, style: .continuous)
                    .fill(KimaColor.textPrimary.opacity(configuration.isPressed ? 0.06 : 0))
                    .padding(.horizontal, -KimaSpacing.sm)
                    .animation(.easeOut(duration: configuration.isPressed ? 0.05 : 0.25), value: configuration.isPressed)
            }
    }
}

extension ButtonStyle where Self == KimaRowPressStyle {
    /// The shared row press — use in place of `.plain` on track-row buttons.
    static var kimaRow: KimaRowPressStyle { KimaRowPressStyle() }
}
