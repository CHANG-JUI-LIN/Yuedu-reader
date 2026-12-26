import SwiftUI

/// The reader's 閱讀進度, 朗讀進度 and the audiobook player's 播放進度 on the Mac, where SwiftUI's own
/// slider reports a drag from its start to its end. The parameters are the iOS one's.
struct ScrubSlider: View {
    /// Where the thumb sits while it is not held.
    var value: Double
    var bounds: ClosedRange<Double> = 0...1
    var tint: Color
    var trackTint: Color? = nil
    var isThumbless = false
    /// The value under the pointer while it scrubs; nil once the scrub is over.
    var onScrub: (Double?) -> Void
    /// The value the pointer let go at.
    var onCommit: (Double) -> Void
    /// VoiceOver's step up and down; nil where there is nowhere to go.
    var onIncrement: (() -> Void)?
    var onDecrement: (() -> Void)?

    @State private var held: Double?

    var body: some View {
        Slider(
            value: Binding(
                get: { held ?? min(max(value, bounds.lowerBound), bounds.upperBound) },
                set: { held = $0; onScrub($0) }
            ),
            in: bounds
        ) { isHeld in
            guard !isHeld, let released = held else { return }
            held = nil
            onCommit(released)
        }
        .tint(tint)
        .controlSize(isThumbless ? .small : .regular)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onIncrement?()
            case .decrement: onDecrement?()
            @unknown default: break
            }
        }
    }
}

#Preview {
    @Previewable @State var progress = 0.4
    ScrubSlider(value: progress, tint: DSColor.accent, onScrub: { _ in }, onCommit: { progress = $0 })
        .accessibilityLabel(localized("閱讀進度"))
        .padding(DSSpacing.lg)
}
