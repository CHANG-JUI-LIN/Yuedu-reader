import SwiftUI
#if os(macOS)
import AppKit
import Combine
#endif

extension View {
    /// A horizontal `ScrollView` without its bar. A mouse has no way to drag one along, so on the Mac
    /// it has a button at either end while the pointer is over it, as the App Store's rows have.
    func sidewaysScroll() -> some View {
        #if os(macOS)
        modifier(MacSidewaysScroll())
        #else
        scrollIndicators(.hidden)
        #endif
    }
}

#if os(macOS)
private struct MacSidewaysScroll: ViewModifier {
    @State private var scroller = MacSidewaysScroller()
    @State private var isHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .scrollIndicators(.never)
            .background { MacSidewaysProbe(scroller: scroller) }
            .overlay {
                if isHovered {
                    HStack {
                        if scroller.canGoBack { button(forward: false) }
                        Spacer()
                        if scroller.canGoForward { button(forward: true) }
                    }
                    .padding(.horizontal, DSSpacing.sm)
                    .transition(.opacity)
                }
            }
            .onHover { hovers in
                if hovers { scroller.attach() }
                withAnimation(reduceMotion ? nil : DSAnimation.fast) { isHovered = hovers }
            }
    }

    private func button(forward: Bool) -> some View {
        Button { scroller.turn(forward: forward, animated: !reduceMotion) } label: {
            Image(systemName: forward ? "chevron.right" : "chevron.left")
                .font(DSFont.headline)
                .foregroundStyle(DSColor.textPrimary)
                .frame(width: DSLayout.macSidewaysButtonSize, height: DSLayout.macSidewaysButtonSize)
                .background(.regularMaterial, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .shadow(color: DSColor.shadow, radius: DSSpacing.xs)
        .accessibilityLabel(localized(forward ? "下一頁" : "上一頁"))
    }
}

/// Moves the AppKit scroll view SwiftUI made, by what it shows at a time.
@MainActor
@Observable
private final class MacSidewaysScroller {
    private(set) var canGoBack = false
    private(set) var canGoForward = false
    @ObservationIgnored weak var probe: NSView?
    @ObservationIgnored private weak var scrollView: NSScrollView?
    @ObservationIgnored private var observation: AnyCancellable?

    /// Finds the scroll view the probe lies behind, and follows it. Asked again at each visit of the pointer:
    /// SwiftUI may have made another.
    func attach() {
        guard let found = scrollViewOverProbe() else { return }
        if found !== scrollView {
            scrollView = found
            found.contentView.postsBoundsChangedNotifications = true
            observation = NotificationCenter.default.publisher(for: NSView.boundsDidChangeNotification, object: found.contentView)
                .sink { [weak self] _ in MainActor.assumeIsolated { self?.measure() } }
        }
        measure()
    }

    func turn(forward: Bool, animated: Bool) {
        guard let scrollView, let last = lastOffset else { return }
        let clip = scrollView.contentView
        // A little of what was at the edge stays in view.
        let step = clip.bounds.width * 0.85
        let x = min(max(clip.bounds.minX + (forward ? step : -step), 0), last)
        let target = CGPoint(x: x, y: clip.bounds.minY)
        if animated {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.35
                context.allowsImplicitAnimation = true
                clip.animator().setBoundsOrigin(target)
            }
        } else {
            clip.setBoundsOrigin(target)
        }
        scrollView.reflectScrolledClipView(clip)
    }

    private var lastOffset: CGFloat? {
        guard let scrollView, let document = scrollView.documentView else { return nil }
        return max(document.frame.width - scrollView.contentView.bounds.width, 0)
    }

    private func measure() {
        let x = scrollView?.contentView.bounds.minX ?? 0, last = lastOffset ?? 0
        let back = x > 1, forward = x < last - 1
        if canGoBack != back { canGoBack = back }
        if canGoForward != forward { canGoForward = forward }
    }

    private func scrollViewOverProbe() -> NSScrollView? {
        guard let probe, probe.window != nil else { return nil }
        let place = probe.convert(probe.bounds, to: nil)
        var ancestor = probe.superview
        while let view = ancestor {
            if let found = Self.scrollView(in: view, at: place) { return found }
            // Past the scroll view the row itself lies in there is nothing to find.
            if view is NSClipView { return nil }
            ancestor = view.superview
        }
        return nil
    }

    private static func scrollView(in view: NSView, at place: CGRect) -> NSScrollView? {
        for child in view.subviews {
            if let scroll = child as? NSScrollView {
                let frame = scroll.convert(scroll.bounds, to: nil)
                if abs(frame.width - place.width) < 2, frame.contains(CGPoint(x: place.midX, y: place.midY)) { return scroll }
            }
            if let found = scrollView(in: child, at: place) { return found }
        }
        return nil
    }
}

private struct MacSidewaysProbe: NSViewRepresentable {
    let scroller: MacSidewaysScroller

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        scroller.probe = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { scroller.probe = view }
}
#endif

#Preview {
    ScrollView(.horizontal) {
        HStack { ForEach(1..<30) { Text($0, format: .number).padding(DSSpacing.xl).background(DSColor.surface) } }
    }
    .sidewaysScroll()
}
