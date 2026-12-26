import AppKit
import SwiftUI

/// What iOS reads off its `UIScrollView` (`ScrollOffsetReader.swift`), read off the `NSScrollView`
/// a Mac page scrolls in. Put each inside the scroll content, as there.
extension View {
    /// How far the scroll view has scrolled from its top: as placed, then on every scroll.
    func reportsScrollOffset(_ action: @escaping (CGFloat) -> Void) -> some View {
        background(ScrollViewObserver(onOffset: action).accessibilityHidden(true))
    }

    /// How tall the scroll view has to be to show all its content.
    func reportsScrollContentHeight(_ action: @escaping (CGFloat) -> Void) -> some View {
        background(ScrollViewObserver(onContentHeight: action).accessibilityHidden(true))
    }

    /// Calls `action` as the reader starts scrolling, never for a scroll the app makes.
    func onScrollDragBegan(_ action: @escaping () -> Void) -> some View {
        background(ScrollViewObserver(onScrollBegan: action).accessibilityHidden(true))
    }

    /// While `pins` holds, keeps the page at its end as its content changes size; a scroll by the
    /// reader ends it.
    func pinsScrollToEnd(_ pins: Bool, through morph: Bool, bottomInset: CGFloat,
                         scrolledAway: @escaping () -> Void) -> some View {
        background(ScrollViewObserver(onScrollBegan: { if pins { scrolledAway() } }, pinsToEnd: pins)
            .accessibilityHidden(true))
    }
}

private struct ScrollViewObserver: NSViewRepresentable {
    var onOffset: ((CGFloat) -> Void)?
    var onContentHeight: ((CGFloat) -> Void)?
    var onScrollBegan: (() -> Void)?
    var pinsToEnd = false

    func makeNSView(context: Context) -> ObserverView { ObserverView(self) }

    func updateNSView(_ view: ObserverView, context: Context) {
        view.observer = self
        view.pinIfAsked()
    }

    final class ObserverView: NSView {
        var observer: ScrollViewObserver
        private weak var scrollView: NSScrollView?
        private var tokens: [any NSObjectProtocol] = []

        init(_ observer: ScrollViewObserver) {
            self.observer = observer
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

        isolated deinit { tokens.forEach(NotificationCenter.default.removeObserver) }

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            tokens.forEach(NotificationCenter.default.removeObserver)
            tokens = []
            guard window != nil else { return }
            scrollView = enclosingScrollView
            // The value as placed goes out on the main actor's next turn: SwiftUI is still putting
            // this view in the window.
            Task { @MainActor [weak self] in self?.report(placed: true) }
            guard let scrollView else { return }
            scrollView.contentView.postsBoundsChangedNotifications = true
            scrollView.documentView?.postsFrameChangedNotifications = true
            observe(NSView.boundsDidChangeNotification, of: scrollView.contentView) { $0.report() }
            if let document = scrollView.documentView {
                observe(NSView.frameDidChangeNotification, of: document) { view in
                    view.pinIfAsked()
                    view.report()
                }
            }
            observe(NSScrollView.willStartLiveScrollNotification, of: scrollView) { $0.observer.onScrollBegan?() }
        }

        private func observe(_ name: Notification.Name, of object: AnyObject,
                             _ action: @escaping @MainActor (ObserverView) -> Void) {
            tokens.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: .main) { [weak self] _ in
                // Delivered on the main queue, as asked.
                MainActor.assumeIsolated { if let self { action(self) } }
            })
        }

        private func report(placed: Bool = false) {
            guard let scrollView else {
                if placed { observer.onOffset?(0) }
                return
            }
            observer.onOffset?(scrollView.contentView.bounds.minY + scrollView.contentInsets.top)
            if let height = scrollView.documentView?.frame.height {
                observer.onContentHeight?(height + scrollView.contentInsets.top + scrollView.contentInsets.bottom)
            }
        }

        func pinIfAsked() {
            guard observer.pinsToEnd, let scrollView, let document = scrollView.documentView else { return }
            let clip = scrollView.contentView
            let end = max(-scrollView.contentInsets.top,
                          document.frame.height + scrollView.contentInsets.bottom - clip.bounds.height)
            guard abs(clip.bounds.minY - end) > 0.5 else { return }
            clip.scroll(to: CGPoint(x: clip.bounds.minX, y: end))
            scrollView.reflectScrolledClipView(clip)
        }
    }
}
