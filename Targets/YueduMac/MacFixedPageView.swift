//
//  MacFixedPageView.swift
//  Yuedu Mac
//
//  One page of a comic, a PDF or a fixed-layout EPUB: its image fitted into the view, with a
//  spinner while it loads, a retry button when it fails, and Live Text. The scroll view around it
//  does the zooming, and asks it to draw again for the zoom (`refine(forMagnification:)`).
//

import AppKit
import VisionKit

final class MacFixedPageView: NSView {
    /// Where a two-page spread's spine is, seen from this page: the page sits against it, so the
    /// two pages meet.
    enum SpineSide { case none, left, right }

    private(set) var page: FixedPage?
    var spineSide = SpineSide.none {
        didSet { if spineSide != oldValue { needsLayout = true } }
    }
    /// The page's picture came: its height over its width sizes the page in a strip.
    var onImage: ((MacFixedPageView, CGSize) -> Void)?

    private let imageView = NSImageView()
    private let spinner = NSProgressIndicator()
    private lazy var retryButton = NSButton(title: localized("載入失敗，點擊重試"), target: self, action: #selector(retry))
    private var liveText: ImageAnalysisOverlayView?
    private var loadTask: Task<Void, Never>?
    private var refineTask: Task<Void, Never>?
    private var liveTextTask: Task<Void, Never>?

    /// The width the page is drawn for, in points.
    private var targetWidth: CGFloat = 0
    private var cropBorders = false
    private var readsText = false
    /// The picture as it is at the fitted size, kept so zooming back out drops the large one.
    private var baseImage: NSImage?
    /// The width multiple the picture on screen was drawn at.
    private var drawnMultiple: CGFloat = 1

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        imageView.imageScaling = .scaleAxesIndependently
        imageView.wantsLayer = true
        spinner.style = .spinning
        spinner.isDisplayedWhenStopped = false
        spinner.appearance = NSAppearance(named: .darkAqua)
        retryButton.appearance = NSAppearance(named: .darkAqua)
        retryButton.isHidden = true
        for view in [imageView, spinner, retryButton] { addSubview(view) }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// Pixels per point of the screen the page is on.
    private var displayScale: CGFloat {
        window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
    }

    func show(_ newPage: FixedPage, targetWidth newWidth: CGFloat, configuration: FixedPageReaderConfiguration) {
        guard page != newPage || newWidth != targetWidth || configuration.cropBorders != cropBorders
            || configuration.isLiveTextEnabled != readsText else { return }
        page = newPage
        targetWidth = newWidth
        cropBorders = configuration.cropBorders
        readsText = configuration.isLiveTextEnabled
        load()
    }

    /// Lets go of the page: it left the screen.
    func clear() {
        for task in [loadTask, refineTask, liveTextTask] { task?.cancel() }
        page = nil
        baseImage = nil
        drawnMultiple = 1
        imageView.image = nil
        liveText?.analysis = nil
        spinner.stopAnimation(nil)
        retryButton.isHidden = true
    }

    @objc private func retry() { load() }

    private func load() {
        guard let page else { return }
        for task in [loadTask, refineTask, liveTextTask] { task?.cancel() }
        retryButton.isHidden = true
        // One already in memory goes up at once, with no black frame in between.
        if let image = FixedPageImageLoader.cachedImage(for: page, targetWidth: targetWidth, cropBorders: cropBorders) {
            spinner.stopAnimation(nil)
            present(image)
            return
        }
        baseImage = nil
        imageView.image = nil
        spinner.startAnimation(nil)
        let scale = displayScale
        loadTask = Task { [weak self, targetWidth, cropBorders] in
            let image = await FixedPageImageLoader.loadImage(
                for: page, targetWidth: targetWidth, renderScale: scale, cropBorders: cropBorders)
            guard let self, !Task.isCancelled, self.page == page else { return }
            spinner.stopAnimation(nil)
            if let image {
                present(image)
            } else {
                retryButton.isHidden = false
            }
        }
    }

    private func present(_ image: NSImage) {
        baseImage = image
        drawnMultiple = 1
        imageView.image = image
        needsLayout = true
        onImage?(self, image.size)
        readText(in: image)
    }

    override func layout() {
        super.layout()
        spinner.sizeToFit()
        spinner.frame.origin = CGPoint(x: bounds.midX - spinner.frame.width / 2, y: bounds.midY - spinner.frame.height / 2)
        retryButton.sizeToFit()
        retryButton.frame.origin = CGPoint(x: bounds.midX - retryButton.frame.width / 2,
                                           y: bounds.midY - retryButton.frame.height / 2)
        guard let size = baseImage?.size, size.width > 0, size.height > 0, bounds.width > 0, bounds.height > 0 else { return }
        let scale = min(bounds.width / size.width, bounds.height / size.height)
        let fitted = CGSize(width: size.width * scale, height: size.height * scale)
        let x = switch spineSide {
        case .none: (bounds.width - fitted.width) / 2
        case .left: CGFloat(0)
        case .right: bounds.width - fitted.width
        }
        imageView.frame = CGRect(origin: CGPoint(x: x, y: (bounds.height - fitted.height) / 2), size: fitted)
        liveText?.frame = imageView.bounds
    }

    /// Draws a page made on demand (PDF, fixed-layout EPUB) again for the zoom it is seen at, and
    /// goes back to the fitted one once zoomed out. A picture has no more detail than its pixels.
    func refine(forMagnification magnification: CGFloat) {
        guard let page, page.renderSource.isRasterizedOnDemand, targetWidth > 0, baseImage != nil else { return }
        guard FixedPageZoom.isZoomedIn(magnification) else {
            refineTask?.cancel()
            if drawnMultiple > 1 {
                imageView.image = baseImage
                drawnMultiple = 1
            }
            return
        }
        let scale = displayScale
        let width = min(targetWidth * magnification, FixedPageImageLoader.maxRasterPixelWidth / scale)
        guard width > targetWidth * drawnMultiple * 1.2 else { return }
        refineTask?.cancel()
        refineTask = Task { [weak self, cropBorders] in
            let image = await FixedPageImageLoader.loadImage(
                for: page, targetWidth: width, renderScale: scale, cropBorders: cropBorders)
            guard let self, !Task.isCancelled, self.page == page, let image else { return }
            imageView.image = image
            drawnMultiple = width / targetWidth
        }
    }

    /// Another screen has another number of pixels per point.
    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        if page?.renderSource.isRasterizedOnDemand == true, baseImage != nil { load() }
    }

    // MARK: - Live Text

    /// Text on the picture that can be selected, when 原文字選取與識別 is on.
    private func readText(in image: NSImage) {
        guard readsText, ImageAnalyzer.isSupported else {
            liveText?.removeFromSuperview()
            liveText = nil
            return
        }
        let overlay = liveText ?? ImageAnalysisOverlayView()
        if liveText == nil {
            overlay.preferredInteractionTypes = .automatic
            overlay.isSupplementaryInterfaceHidden = true
            overlay.trackingImageView = imageView
            imageView.addSubview(overlay)
            liveText = overlay
        }
        overlay.frame = imageView.bounds
        overlay.analysis = nil
        let page = page
        liveTextTask = Task { [weak self] in
            do {
                let analysis = try await ImageAnalyzer().analyze(
                    image, orientation: .up, configuration: ImageAnalyzer.Configuration([.text]))
                guard let self, !Task.isCancelled, self.page == page else { return }
                liveText?.analysis = analysis
            } catch {
                guard !Task.isCancelled else { return }
                AppLogger.render("Live Text could not read a page", error: error)
            }
        }
    }

    /// Clicks reach the reader, except on the retry button and on text Live Text found.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        if hit === retryButton || hit.isDescendant(of: retryButton) { return hit }
        if let liveText, liveText.hasInteractiveItem(at: liveText.convert(point, from: superview)) { return hit }
        return superview
    }

    // MARK: - VoiceOver

    override func isAccessibilityElement() -> Bool { page != nil }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? {
        page.map { String(format: localized("第 %d 頁"), $0.id + 1) }
    }
}
