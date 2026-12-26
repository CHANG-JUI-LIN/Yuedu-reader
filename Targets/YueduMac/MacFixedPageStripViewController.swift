//
//  MacFixedPageStripViewController.swift
//  Yuedu Mac
//
//  A 條漫: its chapters as one strip that scrolls down without a break. It loads the next chapter
//  as its end comes near and the one before as its top does, and lets go of those far behind, as on
//  iOS (`FixedPageWebtoonViewController`). `FixedPageReaderViewController` loads the chapters.
//

import AppKit

final class MacFixedPageStripViewController: NSViewController, MacFixedPageModeReader {
    weak var container: FixedPageReaderContainer?

    private var configuration: FixedPageReaderConfiguration
    private let targetWidth: FixedPageTargetWidth
    private var currentIndex = 0
    private var isLoadingNext = false
    private var isLoadingPrevious = false
    private var autoScroll: CADisplayLink?

    private let scrollView: MacFixedPageScrollView
    private let strip: MacFixedPageStripView

    init(fixedPageReaderConfiguration: FixedPageReaderConfiguration, targetWidth: FixedPageTargetWidth) {
        configuration = fixedPageReaderConfiguration
        self.targetWidth = targetWidth
        scrollView = MacFixedPageScrollView(isZoomEnabled: fixedPageReaderConfiguration.isZoomEnabled)
        strip = MacFixedPageStripView(configuration: fixedPageReaderConfiguration)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        scrollView.documentView = strip
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.onKey = { [weak self] event in self?.keyDown(event) ?? false }
        scrollView.onZoomSettled = { [weak self] _ in self?.strip.refineVisiblePages() }
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        NotificationCenter.default.addObserver(
            self, selector: #selector(readerScrolled), name: NSScrollView.willStartLiveScrollNotification, object: scrollView)
        view = scrollView
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        strip.fit(width: scrollView.bounds.width)
    }

    override func viewWillDisappear() {
        super.viewWillDisappear()
        stopAutoScroll()
    }

    // MARK: - FixedPageModeReader

    func setPages(_ pages: [FixedPage], startPage: Int) {
        isLoadingNext = false
        isLoadingPrevious = false
        scrollView.resetZoom(animated: false)
        strip.replacePages(pages)
        currentIndex = max(0, min(startPage, pages.count - 1))
        strip.scrollToPage(currentIndex)
        container?.reader(didMoveToPage: currentIndex, total: pages.count)
    }

    func currentPageIndex() -> Int { currentIndex }

    func goToPage(_ index: Int, animated: Bool) {
        guard strip.pages.indices.contains(index) else { return }
        strip.scrollToPage(index)
    }

    /// Live Text has no button on the Mac: text is selected by dragging over it.
    func setControlsShown(_ shown: Bool) {}

    // MARK: - MacFixedPageModeReader

    /// Most of a screenful, with a little of the last one kept in sight.
    func turn(by step: Int) {
        strip.scroll(by: CGFloat(step) * scrollView.contentView.bounds.height * 0.85, animated: true)
    }

    func zoom(by step: Int) { scrollView.zoom(by: step) }
    func resetZoom() { scrollView.resetZoom() }

    // MARK: - Auto-scroll

    var isAutoScrolling: Bool { autoScroll != nil }

    func toggleAutoScroll() {
        if isAutoScrolling { stopAutoScroll() } else { startAutoScroll() }
    }

    func setAutoScrollSpeed(_ speed: Int) { configuration.autoScrollSpeed = speed }

    private func startAutoScroll() {
        guard autoScroll == nil else { return }
        let link = view.displayLink(target: self, selector: #selector(autoScrollTick))
        link.add(to: .main, forMode: .common)
        autoScroll = link
        container?.readerAutoScrollStateChanged(true)
        container?.readerContentScrollingChanged(true)
    }

    func stopAutoScroll() {
        guard let autoScroll else { return }
        autoScroll.invalidate()
        self.autoScroll = nil
        container?.readerAutoScrollStateChanged(false)
        container?.readerContentScrollingChanged(false)
    }

    @objc private func autoScrollTick(_ link: CADisplayLink) {
        let step = FixedPageAutoScroll.step(
            speedSetting: configuration.autoScrollSpeed, frameInterval: link.targetTimestamp - link.timestamp)
        if !strip.scroll(by: step, animated: false) {
            stopAutoScroll()
            container?.readerRequestsNextChapter()
        }
    }

    // MARK: - Keys and scrolling

    private func keyDown(_ event: NSEvent) -> Bool {
        switch event.specialKey {
        case .downArrow: strip.scroll(by: Self.lineStep, animated: true)
        case .upArrow: strip.scroll(by: -Self.lineStep, animated: true)
        case .pageDown, .rightArrow: turn(by: 1)
        case .pageUp, .leftArrow: turn(by: -1)
        default:
            guard event.charactersIgnoringModifiers == " " else { return false }
            turn(by: event.modifierFlags.contains(.shift) ? -1 : 1)
        }
        return true
    }

    /// How far an arrow key scrolls.
    private static let lineStep: CGFloat = 120

    /// A scroll by hand takes over from auto-scroll.
    @objc private func readerScrolled() { stopAutoScroll() }

    @objc private func scrolled() {
        strip.showVisiblePages()
        guard let middle = strip.pageInMiddle else { return }
        if middle != currentIndex {
            currentIndex = middle
            container?.reader(didMoveToPage: middle, total: strip.pages.count)
        }
        loadNeighbours()
    }

    // MARK: - Chapters coming and going

    private func loadNeighbours() {
        let visible = scrollView.contentView.bounds
        guard !strip.pages.isEmpty, strip.frame.height > visible.height else { return }
        if strip.frame.maxY - visible.maxY < 1200, !isLoadingNext {
            isLoadingNext = true
            Task { [weak self] in
                if let pages = await self?.container?.readerAppendNextChapter() {
                    self?.strip.append(pages)
                    self?.dropSurplus(atStart: true)
                }
                self?.isLoadingNext = false
            }
        }
        if visible.minY < 300, currentIndex < 3, !isLoadingPrevious {
            isLoadingPrevious = true
            Task { [weak self] in
                if let pages = await self?.container?.readerPrependPreviousChapter(), let self {
                    currentIndex += pages.count
                    strip.prepend(pages)
                    dropSurplus(atStart: false)
                }
                self?.isLoadingPrevious = false
            }
        }
    }

    /// Lets go of the chapter at one end while the strip holds more than it keeps
    /// (`FixedPageHeldChapters.retainedLimit`) and that chapter is off screen.
    private func dropSurplus(atStart: Bool) {
        // A chapter loading at that end was asked for as the neighbour of the one that would go.
        guard !(atStart ? isLoadingPrevious : isLoadingNext) else { return }
        while let count = container?.readerSurplusChapterPageCount(atStart: atStart),
              count > 0, count < strip.pages.count,
              strip.isOffScreen(atStart ? 0..<count : (strip.pages.count - count)..<strip.pages.count) {
            if atStart { currentIndex -= count }
            // The container numbers held pages as the strip does, so it lets go first.
            container?.readerDidDropChapter(atStart: atStart)
            strip.drop(count, atStart: atStart)
        }
    }
}

/// The strip itself: every page's place, and views for the pages near the screen.
private final class MacFixedPageStripView: NSView {
    private(set) var pages: [FixedPage] = []
    /// Each page's height over its width, once its picture has come.
    private var ratios: [CGFloat?] = []
    /// Where each page starts, and where the last one ends.
    private var tops: [CGFloat] = [0]
    /// The pages with a view, by the page's place in the strip.
    private var shown: [Int: MacFixedPageView] = [:]
    private var spare: [MacFixedPageView] = []
    private let configuration: FixedPageReaderConfiguration
    private var pressed: CGPoint?

    /// A page not yet loaded is taken for this tall.
    private static let unknownRatio: CGFloat = 1.435
    /// The widest a strip is drawn before it is zoomed: drawn for a phone, it fills no Mac window.
    private static let widest: CGFloat = 800

    override var isFlipped: Bool { true }

    init(configuration: FixedPageReaderConfiguration) {
        self.configuration = configuration
        super.init(frame: .zero)
        wantsLayer = true
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: - Places

    private var pageWidth: CGFloat {
        let width = min(frame.width, Self.widest)
        return configuration.pillarbox ? min(width, max(200, width * configuration.pillarboxAmount)) : width
    }

    private func frame(ofPage index: Int) -> CGRect {
        CGRect(x: (frame.width - pageWidth) / 2, y: tops[index], width: pageWidth,
               height: tops[index + 1] - tops[index] - (index + 1 < pages.count ? configuration.pageSpacing : 0))
    }

    private var visible: CGRect { enclosingScrollView?.contentView.bounds ?? .zero }

    /// The page at `y`, or the nearest one.
    private func page(at y: CGFloat) -> Int? {
        guard !pages.isEmpty else { return nil }
        var low = 0, high = pages.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if tops[middle] <= y { low = middle } else { high = middle - 1 }
        }
        return low
    }

    var pageInMiddle: Int? { page(at: visible.midY) }

    /// Works out every page's place again. The page at the top of the screen stays where it is seen:
    /// what changed above it grows upwards, out of view.
    private func placePages(anchor: Int? = nil, distance: CGFloat = 0) {
        var top: CGFloat = 0
        tops = [0]
        for index in pages.indices {
            top += (pageWidth * (ratios[index] ?? Self.unknownRatio)).rounded()
            if index + 1 < pages.count { top += configuration.pageSpacing }
            tops.append(top)
        }
        setFrameSize(CGSize(width: frame.width, height: max(top, 1)))
        for (index, view) in shown { view.frame = frame(ofPage: index) }
        if let anchor, tops.indices.contains(anchor) { scroll(to: tops[anchor] + distance) }
        showVisiblePages()
    }

    /// The page at the top of the screen, and how far the screen starts below its top.
    private var anchor: (page: Int, distance: CGFloat)? {
        page(at: visible.minY).map { ($0, visible.minY - tops[$0]) }
    }

    /// The window's width, unzoomed.
    func fit(width: CGFloat) {
        guard width > 0, width != frame.width else { return }
        let anchor = anchor
        let scale = anchor.map { anchor in
            let height = tops[anchor.page + 1] - tops[anchor.page]
            return height > 0 ? anchor.distance / height : 0
        }
        setFrameSize(CGSize(width: width, height: frame.height))
        guard !pages.isEmpty else { return }
        placePages()
        if let anchor, let scale { scroll(to: tops[anchor.page] + scale * (tops[anchor.page + 1] - tops[anchor.page])) }
        showVisiblePages()
    }

    // MARK: - Pages coming and going

    func replacePages(_ newPages: [FixedPage]) {
        for view in shown.values { putAway(view) }
        shown = [:]
        pages = newPages
        ratios = Array(repeating: nil, count: newPages.count)
        placePages()
    }

    func append(_ newPages: [FixedPage]) {
        pages += newPages
        ratios += Array(repeating: nil, count: newPages.count)
        placePages()
    }

    func prepend(_ newPages: [FixedPage]) {
        let anchor = anchor
        pages.insert(contentsOf: newPages, at: 0)
        ratios.insert(contentsOf: Array(repeating: nil, count: newPages.count), at: 0)
        shown = Dictionary(uniqueKeysWithValues: shown.map { ($0.key + newPages.count, $0.value) })
        placePages(anchor: anchor.map { $0.page + newPages.count }, distance: anchor?.distance ?? 0)
    }

    func drop(_ count: Int, atStart: Bool) {
        let anchor = anchor
        let dropped = atStart ? 0..<count : (pages.count - count)..<pages.count
        for index in dropped {
            if let view = shown.removeValue(forKey: index) { putAway(view) }
        }
        pages.removeSubrange(dropped)
        ratios.removeSubrange(dropped)
        let shift = atStart ? count : 0
        shown = Dictionary(uniqueKeysWithValues: shown.map { ($0.key - shift, $0.value) })
        placePages(anchor: anchor.map { max(0, $0.page - shift) }, distance: anchor?.distance ?? 0)
    }

    func isOffScreen(_ range: Range<Int>) -> Bool {
        tops[range.upperBound] <= visible.minY || tops[range.lowerBound] >= visible.maxY
    }

    // MARK: - Views for what is near the screen

    func showVisiblePages() {
        guard !pages.isEmpty, visible.height > 0 else { return }
        // Half a screen either way is made ready before it shows.
        let near = visible.insetBy(dx: 0, dy: -visible.height / 2)
        guard let first = page(at: near.minY), let last = page(at: near.maxY) else { return }
        for index in shown.keys where !(first...last).contains(index) {
            if let view = shown.removeValue(forKey: index) { putAway(view) }
        }
        for index in first...last where shown[index] == nil {
            let view = spare.popLast() ?? MacFixedPageView()
            view.onImage = { [weak self] view, size in self?.pictureCame(in: view, size: size) }
            shown[index] = view
            view.frame = frame(ofPage: index)
            addSubview(view)
            view.show(pages[index], targetWidth: pageWidth, configuration: configuration)
        }
    }

    private func putAway(_ view: MacFixedPageView) {
        view.removeFromSuperview()
        view.clear()
        spare.append(view)
    }

    private func pictureCame(in view: MacFixedPageView, size: CGSize) {
        guard size.width > 0, let index = shown.first(where: { $0.value === view })?.key else { return }
        let ratio = size.height / size.width
        guard ratios[index] != ratio else { return }
        let anchor = anchor
        ratios[index] = ratio
        placePages(anchor: anchor?.page, distance: anchor?.distance ?? 0)
    }

    func refineVisiblePages() {
        guard let magnification = enclosingScrollView?.magnification else { return }
        for view in shown.values { view.refine(forMagnification: magnification) }
    }

    // MARK: - Scrolling

    func scrollToPage(_ index: Int) {
        guard tops.indices.contains(index) else { return }
        scroll(to: tops[index])
        showVisiblePages()
    }

    /// - Returns: false when the strip is already as far as it goes.
    @discardableResult
    func scroll(by distance: CGFloat, animated: Bool) -> Bool {
        guard let clip = enclosingScrollView?.contentView else { return false }
        let end = max(0, frame.height - clip.bounds.height)
        let target = min(max(0, clip.bounds.minY + distance), end)
        guard target != clip.bounds.minY else { return false }
        if animated, !PlatformAccessibility.isReduceMotionEnabled {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.2
                clip.animator().setBoundsOrigin(CGPoint(x: clip.bounds.minX, y: target))
            }
            enclosingScrollView?.reflectScrolledClipView(clip)
        } else {
            scroll(to: target)
        }
        return true
    }

    private func scroll(to y: CGFloat) {
        guard let scrollView = enclosingScrollView else { return }
        let clip = scrollView.contentView
        let end = max(0, frame.height - clip.bounds.height)
        clip.scroll(to: CGPoint(x: clip.bounds.minX, y: min(max(0, y), end)))
        scrollView.reflectScrolledClipView(clip)
    }

    // MARK: - Clicks

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(enclosingScrollView)
        pressed = convert(event.locationInWindow, from: nil)
    }

    /// A click near the bottom of the window scrolls on by most of a screenful, one near the top back.
    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        let point = convert(event.locationInWindow, from: nil)
        guard let pressed, hypot(point.x - pressed.x, point.y - pressed.y) < 4 else { return }
        let height = visible.height
        if point.y > visible.minY + height * 2 / 3 {
            scroll(by: height * 0.85, animated: true)
        } else if point.y < visible.minY + height / 3 {
            scroll(by: -height * 0.85, animated: true)
        }
    }
}
