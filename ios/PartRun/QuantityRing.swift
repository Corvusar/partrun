import SwiftUI

/// The quantity left to buy, ringed by how much of the requirement is already bought.
struct QuantityRing: View {
    let remaining: Int
    let progress: Double
    @ScaledMetric private var diameter: CGFloat
    private let font: Font
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(remaining: Int, progress: Double, large: Bool = false) {
        self.remaining = remaining
        self.progress = progress
        _diameter = ScaledMetric(wrappedValue: large ? 120 : 52, relativeTo: large ? .largeTitle : .title3)
        font = large ? .system(.largeTitle, design: .rounded, weight: .bold)
            : .system(.title3, design: .rounded, weight: .bold)
    }

    private var covered: Bool { remaining == 0 }
    private var lineWidth: CGFloat { max(3, diameter / 16) }

    var body: some View {
        ZStack {
            Circle().fill(covered ? Palette.doneSoft : Palette.actionSoft)
            Circle()
                .trim(from: 0, to: progress)
                .stroke(covered ? Palette.done : Palette.action,
                        style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(lineWidth / 2)
            if covered {
                Image(systemName: "checkmark")
                    .font(font)
                    .foregroundStyle(Palette.done)
                    .symbolEffect(.bounce, value: covered && !reduceMotion)
                    .transition(.scale.combined(with: .opacity))
            } else {
                Text(remaining, format: .number)
                    .font(font)
                    .monospacedDigit()
                    .contentTransition(.numericText(countsDown: true))
                    .foregroundStyle(Palette.action)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    .padding(.horizontal, lineWidth * 2)
            }
        }
        .frame(width: diameter, height: diameter)
        .phaseAnimator([1.0, 1.12, 1.0], trigger: covered) { content, scale in
            content.scaleEffect(covered && !reduceMotion ? scale : 1)
        } animation: { _ in
            .spring(duration: 0.28, bounce: 0.45)
        }
        .animation(reduceMotion ? nil : .snappy(duration: Motion.progress), value: remaining)
        .animation(reduceMotion ? nil : .snappy(duration: Motion.progress), value: progress)
    }
}
