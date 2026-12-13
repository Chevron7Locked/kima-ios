import SwiftUI

/// The playing row's mark: three thin bars rising and falling out of step, like a level meter. Under Reduce Motion
/// they stand still at mixed heights.
struct KimaEqualizer: View {
    var color: Color
    var height: CGFloat = 12

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Each bar's keyframe heights (a share of `height`) and its loop length, chosen so no two bars line up.
    private static let bars: [(levels: [CGFloat], period: Double)] = [
        ([0.35, 0.9, 0.5, 1.0, 0.3], 1.1),
        ([0.8, 0.4, 1.0, 0.55, 0.8], 0.9),
        ([0.5, 1.0, 0.3, 0.75, 0.5], 1.25),
    ]

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(Self.bars.indices, id: \.self) { i in
                bar(Self.bars[i])
            }
        }
        .frame(height: height, alignment: .bottom)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func bar(_ bar: (levels: [CGFloat], period: Double)) -> some View {
        let shape = RoundedRectangle(cornerRadius: 1, style: .continuous).fill(color).frame(width: 2.5, height: height)
        if reduceMotion {
            shape.scaleEffect(y: bar.levels[1], anchor: .bottom)
        } else {
            shape.keyframeAnimator(initialValue: bar.levels[0], repeating: true) { content, level in
                content.scaleEffect(y: level, anchor: .bottom)
            } keyframes: { _ in
                KeyframeTrack {
                    for level in bar.levels.dropFirst() {
                        CubicKeyframe(level, duration: bar.period / Double(bar.levels.count - 1))
                    }
                }
            }
        }
    }
}
