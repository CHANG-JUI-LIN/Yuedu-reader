//
//  MacFixedPagePagedViewController.swift
//  Yuedu Mac
//
//  A comic, a PDF or a fixed-layout EPUB turned a page or a spread at a time: with the arrow keys,
//  Page Up and Down, the space bar, a two-finger swipe, or a click on either half of the window.
//  `FixedPageReaderViewController` loads the chapters; its iPhone counterpart is
//  `FixedPagePagedViewController`.
//

import AppKit
import QuartzCore

final class MacFixedPagePagedViewController: NSViewController, MacFixedPageModeReader {
    weak var container: FixedPageReaderContainer?

    private let configuration: FixedPageReaderConfiguration
    private let targetWidth: FixedPageTargetWidth
    private var pages: [FixedPage] = []
    private var displayPages: [FixedPage] = []
    private var spreads: [[FixedPage]] = []
    private var spreadIndex = 0
    private var laidOutSize = CGSize.zero
    private var swipe = MacSwipeTurn()

    private let scrollView: MacFixedPageScrollView
    private let spreadView = MacFixedPageSpreadView()

    init(fixedPageReaderConfiguration: FixedPageReaderConfiguration, targetWidth: FixedPageTargetWidth) {
        configuration = fixedPageReaderConfiguration
        self.targetWidth = targetWidth
        scrollView = MacFixedPageScrollView(isZoomEnabled: fixedPageReaderConfiguration.isZoomEnabled)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func loadView() {
        spreadView.onClick = { [weak self] point in self?.clicked(at: point) }
        scrollView.documentView = spreadView
        scrollView.hasHorizontalScroller = true
        scrollView.hasVerticalScroller = true
        scrollView.onKey = { [weak self] event in self?.keyDown(event) ?? false }
        scrollView.onSwipe = { [weak self] event in self?.swiped(event) }
        scrollView.onZoomSettled = { [weak self] scale in self?.spreadView.refine(forMagnification: scale) }
        view = scrollView
    }

    override func viewDidLayout() {
        super.viewDidLayout()
        let size = view.bounds.size
        guard size.width > 0, size.height > 0, size != laidOutSize else { return }
        let hadTwoPages = FixedPageSpreads.showsTwoPages(configuration, in: laidOutSize)
        laidOutSize = size
        scrollView.resetZoom(animated: false)
        spreadView.frame = CGRect(origin: .zero, size: size)
        guard !displayPages.isEmpty else { return }
        if FixedPageSpreads.showsTwoPages(configuration, in: size) != hadTwoPages {
            let page = currentPageIndex()
            buildSpreads()
            spreadIndex = FixedPageSpreads.index(ofPage: page, in: spreads)
        }
        showSpread()
    }

    // MARK: - FixedPageModeReader

    func setPages(_ newPages: [FixedPage], startPage: Int) {
        pages = newPages
        displayPages = FixedPageSpreads.displayPages(newPages, for: configuration)
        buildSpreads()
        guard !spreads.isEmpty else { return }
        go(to: FixedPageSpreads.index(ofPage: startPage, in: spreads), animated: false)
    }

    func currentPageIndex() -> Int {
        spreads.indices.contains(spreadIndex) ? spreads[spreadIndex].first?.id ?? 0 : 0
    }

    func goToPage(_ index: Int, animated: Bool) {
        go(to: FixedPageSpreads.index(ofPage: index, in: spreads), animated: animated)
    }

    /// Live Text has no button on the Mac: text is selected by dragging over it.
    func setControlsShown(_ shown: Bool) {}

    // MARK: - MacFixedPageModeReader

    func turn(by step: Int) {
        let target = spreadIndex + step
        if target >= spreads.count {
            container?.readerRequestsNextChapter()
        } else if target < 0 {
            container?.readerRequestsPreviousChapter()
        } else {
            go(to: target, animated: true)
        }
    }

    func zoom(by step: Int) { scrollView.zoom(by: step) }
    func resetZoom() { scrollView.resetZoom() }

    // MARK: - Showing a spread

    private func buildSpreads() {
        spreads = FixedPageSpreads.spreads(of: displayPages, for: configuration, in: laidOutSize)
    }

    private func go(to index: Int, animated: Bool) {
        guard spreads.indices.contains(index) else { return }
        let isForward = index > spreadIndex
        let turns = animated && index != spreadIndex && !PlatformAccessibility.isReduceMotionEnabled
        spreadIndex = index
        scrollView.resetZoom(animated: false)
        if turns { spreadView.push(from: edge(forward: isForward)) }
        showSpread()
        container?.reader(didMoveToPage: currentPageIndex(), total: pages.count)
    }

    private func showSpread() {
        // Nothing to draw into before the first layout, which comes back here.
        guard spreads.indices.contains(spreadIndex), laidOutSize.width > 0 else { return }
        spreadView.show(spreads[spreadIndex], targetWidth: targetWidth.value > 0 ? targetWidth.value : laidOutSize.width,
                        configuration: configuration)
    }

    private var isRightToLeft: Bool { configuration.progression == .rightToLeft }
    private var turnsDownwards: Bool { configuration.navigationAxis == .vertical }

    /// The edge the page turned to comes in from. The spread's layer is flipped with its view, so
    /// what comes from below comes from its top.
    private func edge(forward: Bool) -> CATransitionSubtype {
        if turnsDownwards { return forward ? .fromTop : .fromBottom }
        return forward != isRightToLeft ? .fromRight : .fromLeft
    }

    // MARK: - Keys, swipes and clicks

    private func keyDown(_ event: NSEvent) -> Bool {
        let step: Int
        switch event.specialKey {
        case .rightArrow: step = isRightToLeft ? -1 : 1
        case .leftArrow: step = isRightToLeft ? 1 : -1
        case .downArrow, .pageDown: step = 1
        case .upArrow, .pageUp: step = -1
        default:
            guard event.charactersIgnoringModifiers == " " else { return false }
            step = event.modifierFlags.contains(.shift) ? -1 : 1
        }
        // Zoomed in, the arrows move over the page.
        if FixedPageZoom.isZoomedIn(scrollView.magnification), let key = event.specialKey,
           [.leftArrow, .rightArrow, .upArrow, .downArrow].contains(key) { return false }
        turn(by: step)
        return true
    }

    private func swiped(_ event: NSEvent) {
        guard let direction = swipe.turn(for: event, isVertical: turnsDownwards) else { return }
        let isNext = direction == .next
        turn(by: turnsDownwards || !isRightToLeft ? (isNext ? 1 : -1) : (isNext ? -1 : 1))
    }

    private func clicked(at point: CGPoint) {
        let isRight = point.x >= spreadView.bounds.midX
        turn(by: isRight != isRightToLeft ? 1 : -1)
    }
}

/// One page, or two that meet at the spine.
private final class MacFixedPageSpreadView: NSView {
    var onClick: ((CGPoint) -> Void)?

    private let pageViews = [MacFixedPageView(), MacFixedPageView()]
    private var shownCount = 0
    private var pressed: CGPoint?

    override var isFlipped: Bool { true }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        pageViews.forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func show(_ pages: [FixedPage], targetWidth: CGFloat, configuration: FixedPageReaderConfiguration) {
        // Right to left, the first page of a pair stands on the right.
        let ordered = configuration.progression == .rightToLeft ? pages.reversed() : pages
        shownCount = ordered.count
        for (index, view) in pageViews.enumerated() {
            guard ordered.indices.contains(index) else {
                view.isHidden = true
                view.clear()
                continue
            }
            view.isHidden = false
            view.spineSide = ordered.count < 2 ? .none : index == 0 ? .right : .left
            view.show(ordered[index], targetWidth: targetWidth / CGFloat(ordered.count), configuration: configuration)
        }
        needsLayout = true
    }

    override func layout() {
        super.layout()
        let width = bounds.width / CGFloat(max(shownCount, 1))
        for (index, view) in pageViews.enumerated() {
            view.frame = CGRect(x: CGFloat(index) * width, y: 0, width: width, height: bounds.height)
        }
    }

    func refine(forMagnification magnification: CGFloat) {
        for view in pageViews where !view.isHidden { view.refine(forMagnification: magnification) }
    }

    func push(from edge: CATransitionSubtype) {
        let transition = CATransition()
        transition.type = .push
        transition.subtype = edge
        transition.duration = 0.22
        transition.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer?.add(transition, forKey: "turn")
    }

    /// A click turns the page; a press that moves away does not.
    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(enclosingScrollView)
        pressed = convert(event.locationInWindow, from: nil)
    }

    override func mouseUp(with event: NSEvent) {
        defer { pressed = nil }
        let point = convert(event.locationInWindow, from: nil)
        guard let pressed, hypot(point.x - pressed.x, point.y - pressed.y) < 4, bounds.contains(point) else { return }
        onClick?(point)
    }
}
