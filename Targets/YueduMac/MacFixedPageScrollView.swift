//
//  MacFixedPageScrollView.swift
//  Yuedu Mac
//

import AppKit

/// What the menu bar asks of a comic's or a PDF's pages, beside `FixedPageModeReader`.
@MainActor
protocol MacFixedPageModeReader: FixedPageModeReader {
    /// On to the next page or screenful (1), or back to the last one (-1).
    func turn(by step: Int)
    /// 放大 and 縮小.
    func zoom(by step: Int)
    func resetZoom()
}

/// The scroll view a book's pages zoom in: a pinch, a two-finger double tap or the menu's 放大.
/// It is the window's first responder, so keys reach it whatever was clicked last in the toolbar.
final class MacFixedPageScrollView: NSScrollView {
    /// Handles a key; false passes it on.
    var onKey: ((NSEvent) -> Bool)?
    /// A scroll over pages that fit the window, which turns them. Nil lets every scroll scroll.
    var onSwipe: ((NSEvent) -> Void)?
    /// The zoom settled at a new size.
    var onZoomSettled: ((CGFloat) -> Void)?

    private static let zoomSteps: [CGFloat] = [1, 1.25, 1.5, 2, 3, 4, FixedPageZoom.maximumScale]

    override var acceptsFirstResponder: Bool { true }

    init(isZoomEnabled: Bool) {
        super.init(frame: .zero)
        drawsBackground = false
        contentView.drawsBackground = false
        automaticallyAdjustsContentInsets = false
        contentInsets = NSEdgeInsets()
        scrollerStyle = .overlay
        allowsMagnification = isZoomEnabled
        minMagnification = 1
        maxMagnification = FixedPageZoom.maximumScale
        NotificationCenter.default.addObserver(
            self, selector: #selector(zoomed), name: NSScrollView.didEndLiveMagnifyNotification, object: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func zoomed() { onZoomSettled?(magnification) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.makeFirstResponder(self)
    }

    override func keyDown(with event: NSEvent) {
        if onKey?(event) != true { super.keyDown(with: event) }
    }

    override func scrollWheel(with event: NSEvent) {
        if let onSwipe, !FixedPageZoom.isZoomedIn(magnification) {
            onSwipe(event)
        } else {
            super.scrollWheel(with: event)
        }
    }

    /// Two fingers tapped twice: in to twice the size at the pointer, or back out.
    override func smartMagnify(with event: NSEvent) {
        guard allowsMagnification else { return }
        let isZoomedIn = FixedPageZoom.isZoomedIn(magnification)
        zoom(to: isZoomedIn ? 1 : FixedPageZoom.doubleTapScale,
             at: contentView.convert(event.locationInWindow, from: nil))
    }

    /// The next size up or down from this one, about the middle of what shows.
    func zoom(by step: Int) {
        guard allowsMagnification else { return }
        let target = step > 0
            ? Self.zoomSteps.first { $0 > magnification + 0.01 }
            : Self.zoomSteps.last { $0 < magnification - 0.01 }
        guard let target else { return }
        zoom(to: target, at: CGPoint(x: contentView.bounds.midX, y: contentView.bounds.midY))
    }

    func resetZoom(animated: Bool = true) {
        guard magnification != 1 else { return }
        if animated {
            zoom(to: 1, at: CGPoint(x: contentView.bounds.midX, y: contentView.bounds.midY))
        } else {
            magnification = 1
            onZoomSettled?(1)
        }
    }

    private func zoom(to scale: CGFloat, at point: CGPoint) {
        guard !PlatformAccessibility.isReduceMotionEnabled else {
            setMagnification(scale, centeredAt: point)
            onZoomSettled?(scale)
            return
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.25
            animator().setMagnification(scale, centeredAt: point)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.onZoomSettled?(self.magnification)
            }
        }
    }
}
