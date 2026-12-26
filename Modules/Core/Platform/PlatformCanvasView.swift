//
//  PlatformCanvasView.swift
//  yuedu app
//
//  A clear view that draws its content with CoreGraphics, for the previews that go through the
//  page's own drawing code: top-left, y-down coordinates on both platforms, redrawn rather than
//  stretched when its size changes.
//

#if canImport(UIKit)
import UIKit

class PlatformCanvasView: UIView {
    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        contentMode = .redraw
        isAccessibilityElement = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Draws the whole of `bounds`; the current context is `context`.
    func drawContent(in context: CGContext) {}

    func redraw() { setNeedsDisplay() }

    override func draw(_ rect: CGRect) {
        guard let context = UIGraphicsGetCurrentContext() else { return }
        drawContent(in: context)
    }
}
#elseif canImport(AppKit)
import AppKit

class PlatformCanvasView: NSView {
    override init(frame: NSRect) {
        super.init(frame: frame)
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    /// Draws the whole of `bounds`; the current context is `context`.
    func drawContent(in context: CGContext) {}

    func redraw() { needsDisplay = true }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        drawContent(in: context)
    }
}
#endif
