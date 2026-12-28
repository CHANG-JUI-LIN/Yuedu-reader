import UIKit
import YueduCoreText

/// One text selection over the pages of a chapter, and the handles and menu that work on it.
///
/// A paged page has its own. The scroll host has one for all its tiles: a chapter is cut into
/// tiles about a screen tall, and a selection held by the tile it started on ended at that tile's
/// last line (FB-377). The range, the handle drag and the menu live here, on a view that stays
/// put while tiles are recycled; each page's `BrowserTextInteractionController` finds the text
/// under a point and draws its part of the range.
@MainActor
final class BrowserTextSelectionController: NSObject, @preconcurrency UIEditMenuInteractionDelegate, UIGestureRecognizerDelegate {
    let selection = TextSelectionInteractor()
    /// Takes only touches that land on a handle, so nothing else waits for it.
    let handlePan = UIPanGestureRecognizer()
    private(set) var spineIndex = -1
    /// The text the selected range is counted in.
    var sourceText: String { source.string }
    private(set) var bindingGeneration: UInt64 = 0
    private(set) var menuVisible = false
    var onSearch: ((String) -> Void)?
    var onTranslate: ((String) -> Void)?
    /// Where the finger holding a handle is, in the selection's view; nil once it lifts.
    var onHandleDrag: ((CGPoint?) -> Void)?
    /// The selection went away under a finger that still holds its handle: nothing is left to
    /// scroll for. `onHandleDrag(nil)` still comes when the finger lifts.
    var onHeldSelectionCleared: (() -> Void)?

    private weak var view: UIView?
    /// What is on screen to select in and draw on.
    private let pages: () -> [BrowserTextInteractionController]
    private var source = NSAttributedString(string: "")
    private lazy var editMenu = UIEditMenuInteraction(delegate: self)
    private var fixedDragOffset: Int?
    private var pendingMenuAction: (() -> Void)?

    /// - Parameters:
    ///   - view: holds the menu and the handles' pan: the page, or the scroll view.
    ///   - pages: the pages on screen in `view`.
    init(view: UIView, pages: @escaping () -> [BrowserTextInteractionController]) {
        self.view = view
        self.pages = pages
        super.init()
        view.addInteraction(editMenu)
        handlePan.addTarget(self, action: #selector(dragHandle(_:)))
        handlePan.maximumNumberOfTouches = 1
        handlePan.delegate = self
        view.addGestureRecognizer(handlePan)
        onSearch = { text in
            NotificationCenter.default.post(name: .coreTextSearchSelectionRequested, object: nil, userInfo: ["text": text])
        }
        onTranslate = { text in
            NotificationCenter.default.post(name: .coreTextTranslateSelectionRequested, object: nil, userInfo: ["text": text])
        }
    }

    // MARK: - Range

    /// Selects the paragraph around `index` of the page's chapter.
    func begin(at index: Int, on page: BrowserTextInteractionController) {
        adopt(page)
        selection.beginSelection(at: index, in: source, spineIndex: spineIndex, maxLength: source.length,
                                 paragraphRange: page.paragraphRanges.first { NSLocationInRange(index, $0) })
        draw(including: page)
    }

    /// Selects a mark the reader tapped, with the menu that edits it.
    func select(_ annotation: CoreTextTextAnnotation, on page: BrowserTextInteractionController) {
        adopt(page)
        selection.selectionManager.setSelection(range: annotation.range, maxLength: source.length)
        selection.tappedAnnotation = annotation
        draw(including: page)
        finish()
    }

    private func adopt(_ page: BrowserTextInteractionController) {
        source = page.source
        spineIndex = page.spineIndex
        selection.textAnnotations = page.annotations
    }

    func finish() {
        selection.finalizeSelection(in: source)
        guard selection.hasSelection, let rect = visibleSelectionRect else { return }
        editMenu.presentEditMenu(with: UIEditMenuConfiguration(
            identifier: NSNumber(value: bindingGeneration), sourcePoint: CGPoint(x: rect.midX, y: rect.minY)))
    }

    func clear() {
        editMenu.dismissMenu()
        selection.clear()
        if fixedDragOffset != nil {
            fixedDragOffset = nil
            onHeldSelectionCleared?()
        }
        draw()
    }

    /// The text selected in is going away: what an open menu could still do is off with it.
    func invalidate() {
        bindingGeneration &+= 1
        pendingMenuAction = nil
        menuVisible = false
        clear()
        source = NSAttributedString(string: "")
        spineIndex = -1
    }

    func acceptsMenuAction(generation: UInt64) -> Bool {
        generation == bindingGeneration
    }

    // MARK: - Drawing

    /// Draws the selection on every page on screen, and on `page`, which may only be arriving.
    func draw(including page: BrowserTextInteractionController? = nil) {
        var shown = pages()
        if let page, !shown.contains(where: { $0 === page }) { shown.append(page) }
        let start = handlePoint(isStart: true, on: shown), end = handlePoint(isStart: false, on: shown)
        for page in shown {
            page.drawSelection(selection.selectedRange, spineIndex: spineIndex, start: start, end: end, in: view)
        }
    }

    /// A page's own marks or text changed. Without a selection there is nothing to ask the others.
    func pageChanged(_ page: BrowserTextInteractionController) {
        if selection.hasSelection { draw(including: page) }
        else { page.drawSelection(nil, spineIndex: spineIndex, start: nil, end: nil, in: view) }
    }

    private func handlePoint(isStart: Bool, on pages: [BrowserTextInteractionController]) -> CGPoint? {
        guard let range = selection.selectedRange, let view else { return nil }
        for page in pages where page.spineIndex == spineIndex {
            if let point = page.caret(at: isStart ? range.location : NSMaxRange(range), isEnd: !isStart, in: view) { return point }
        }
        return nil
    }

    /// What of the selection is on screen, in the selection's view.
    private var visibleSelectionRect: CGRect? {
        guard let range = selection.selectedRange, let view else { return nil }
        let union = pages().filter { $0.spineIndex == spineIndex }.flatMap { $0.selectionRects(for: range, in: view) }
            .reduce(CGRect.null) { $0.union($1) }
        let visible = union.intersection(view.bounds)
        return visible.isEmpty ? nil : visible
    }

    // MARK: - Handles

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let view else { return false }
        return handle(at: touch.location(in: view)) != nil
    }

    /// True for the start handle, false for the end one.
    private func handle(at point: CGPoint) -> Bool? {
        guard selection.hasSelection else { return nil }
        let shown = pages()
        return [true, false].first { isStart in
            handlePoint(isStart: isStart, on: shown).map {
                CGRect(x: $0.x - 22, y: $0.y - 22, width: 44, height: 44).contains(point)
            } ?? false
        }
    }

    @objc private func dragHandle(_ recognizer: UIPanGestureRecognizer) {
        // The finger lifting ends the drag whatever became of the selection.
        if recognizer.state == .ended || recognizer.state == .cancelled {
            onHandleDrag?(nil)
            fixedDragOffset = nil
            if selection.hasSelection { finish() }
            return
        }
        guard let view, let range = selection.selectedRange else { return }
        let point = recognizer.location(in: view)
        switch recognizer.state {
        case .began:
            editMenu.dismissMenu()
            // The pan begins some way from where the finger took the handle.
            let moved = recognizer.translation(in: view)
            let taken = CGPoint(x: point.x - moved.x, y: point.y - moved.y)
            fixedDragOffset = handle(at: taken) == true ? NSMaxRange(range) : range.location
            moveHandle(to: point)
            onHandleDrag?(point)
        // A selection made since the finger took a handle of the last one is not the finger's.
        case .changed where fixedDragOffset != nil:
            moveHandle(to: point)
            onHandleDrag?(point)
        default: break
        }
    }

    /// Moves the held handle to the text at `point`, in the selection's view: also what the scroll
    /// host calls when the text moves under a finger that keeps still.
    func moveHandle(to point: CGPoint) {
        guard let fixedDragOffset, let hit = text(nearest: point) else { return }
        let moving = hit.location < fixedDragOffset ? hit.location : NSMaxRange(hit)
        let selected = NSRange(location: min(moving, fixedDragOffset), length: abs(moving - fixedDragOffset))
        guard selected != selection.selectedRange else { return }
        selection.selectionManager.setSelection(range: selected, maxLength: source.length)
        draw()
    }

    /// The selected chapter's text nearest `point`: on the page under it, or on the closest one
    /// that has any (a page can be all picture, and the finger can be over the next chapter).
    private func text(nearest point: CGPoint) -> NSRange? {
        guard let view else { return nil }
        let candidates = pages().filter { $0.spineIndex == spineIndex }
            .map { (page: $0, distance: $0.distance(to: point, in: view)) }
            .sorted { $0.distance < $1.distance }
        for candidate in candidates {
            if let hit = candidate.page.text(nearest: point, in: view) { return hit }
        }
        return nil
    }

    // MARK: - Menu

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, targetRectFor configuration: UIEditMenuConfiguration) -> CGRect {
        visibleSelectionRect ?? .null
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, menuFor configuration: UIEditMenuConfiguration, suggestedActions: [UIMenuElement]) -> UIMenu? {
        let generation = (configuration.identifier as? NSNumber)?.uint64Value ?? bindingGeneration
        guard acceptsMenuAction(generation: generation), selection.hasSelection else { return nil }
        var actions: [UIMenuElement] = [UIAction(title: localized("複製"), image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
            guard let self, acceptsMenuAction(generation: generation) else { return }
            UIPasteboard.general.string = self.selection.selectedTextForCopy
            self.clear()
        }]
        if let text = selection.selectedTextForCopy, ReaderDictionaryLookup.isCandidate(text) {
            actions.append(ReaderDictionaryLookup.menuAction { [weak self] in
                guard let self, acceptsMenuAction(generation: generation) else { return }
                afterMenuDismissal { ReaderDictionaryLookup.request(text) }
            })
        }
        let colors: [(AnnotationColor, String)] = [(.yellow, "黃色"), (.green, "綠色"), (.blue, "藍色"), (.pink, "粉色"), (.orange, "橙色")]
        let highlights = colors.map { color, title in
            UIAction(title: localized(title), image: UIImage(systemName: "circle.fill")?.withTintColor(color.uiColor, renderingMode: .alwaysOriginal)) { [weak self] _ in
                guard let self, acceptsMenuAction(generation: generation) else { return }
                self.requestAnnotation(style: .highlight, color: color)
            }
        }
        actions.append(UIMenu(title: localized("重點"), children: highlights + [UIAction(title: localized("下劃線")) { [weak self] _ in
            guard let self, acceptsMenuAction(generation: generation) else { return }
            self.requestAnnotation(style: .underline, color: .yellow)
        }]))
        let premium = ReaderPremiumVisibilityPolicy(isProActive: SubscriptionStore.shared.isProActive)
        actions.append(UIAction(title: localized("筆記"), image: UIImage(systemName: premium.allowsParagraphNoteEditing ? "note.text" : "lock.fill")) { [weak self] _ in
            guard let self, acceptsMenuAction(generation: generation) else { return }
            self.requestNote(self.selection.tappedAnnotation)
        })
        actions.append(UIAction(title: localized("搜尋書籍"), image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in
            guard let self, acceptsMenuAction(generation: generation) else { return }
            guard let text = selection.selectedTextForCopy else { return }; afterMenuDismissal { [weak self] in self?.onSearch?(text) }
        })
        if #available(iOS 17.4, *), onTranslate != nil {
            actions.append(UIAction(title: localized("翻譯")) { [weak self] _ in
                guard let self, acceptsMenuAction(generation: generation) else { return }
                guard let text = selection.selectedTextForCopy else { return }; afterMenuDismissal { [weak self] in self?.onTranslate?(text) }
            })
        }
        // AI items only with Pro (`ReaderPremiumVisibilityPolicy.showsAISelectionActions`).
        for action in premium.showsAISelectionActions ? AIReadingAction.selectionMenu(for: selection.selectedTextForCopy ?? "") : [] {
            actions.append(UIAction(title: action.title, image: UIImage(systemName: "sparkles")) { [weak self] _ in
                guard let self, acceptsMenuAction(generation: generation), let range = selection.selectedRange else { return }
                let request = CoreTextAISelectionRequest(spineIndex: spineIndex, range: range, text: excerpt(range), action: action)
                afterMenuDismissal {
                    NotificationCenter.default.post(name: .coreTextAISelectionRequested, object: nil, userInfo: ["request": request])
                }
            })
        }
        actions.append(UIAction(title: localized("替換")) { [weak self] _ in
            guard let self, acceptsMenuAction(generation: generation) else { return }
            guard let text = selection.selectedTextForCopy else { return }
            afterMenuDismissal {
                NotificationCenter.default.post(name: .coreTextReplaceSelectionRequested, object: nil, userInfo: ["request": CoreTextReplaceSelectionRequest(selectedText: text)])
            }
        })
        if let annotation = selection.tappedAnnotation {
            actions.append(UIAction(title: localized("刪除標註"), attributes: .destructive) { [weak self] _ in
                guard let self, acceptsMenuAction(generation: generation) else { return }
                if let note = annotation.note, !note.isEmpty {
                    let request = CoreTextNoteDeleteRequest(position: .init(spineIndex: spineIndex, charOffset: annotation.startOffset), length: annotation.range.length, excerpt: excerpt(annotation.range), note: note, style: annotation.style, color: annotation.color)
                    afterMenuDismissal {
                        NotificationCenter.default.post(name: .coreTextNoteDeleteRequested, object: nil, userInfo: ["request": request])
                    }
                } else { requestAnnotation(style: annotation.style, color: annotation.color, removes: true) }
            })
        }
        return UIMenu(children: actions)
    }

    func requestAnnotation(style: AnnotationStyle, color: AnnotationColor, removes: Bool = false) {
        guard let range = selection.selectedRange else { return }
        let request = CoreTextUnderlineSelectionRequest(position: .init(spineIndex: spineIndex, charOffset: range.location), length: range.length, excerpt: excerpt(range), removesExistingUnderline: removes, style: style, color: color)
        clear()
        NotificationCenter.default.post(name: .coreTextUnderlineSelectionRequested, object: nil, userInfo: ["request": request])
    }

    /// The note the reader tapped on `page`.
    func requestNote(_ annotation: CoreTextTextAnnotation, on page: BrowserTextInteractionController) {
        adopt(page)
        requestNote(annotation)
    }

    private func requestNote(_ annotation: CoreTextTextAnnotation?) {
        guard let range = annotation?.range ?? selection.selectedRange else { return }
        let request = CoreTextNoteEditRequest(position: .init(spineIndex: spineIndex, charOffset: range.location), length: range.length, excerpt: excerpt(range), existingNote: annotation?.note ?? "", style: annotation?.style, color: annotation?.color)
        afterMenuDismissal {
            NotificationCenter.default.post(name: .coreTextNoteEditRequested, object: nil, userInfo: ["request": request])
        }
    }

    /// UIKit's dismissal completion, not a timed delay, owns modal hand-off.
    private func afterMenuDismissal(_ action: @escaping () -> Void) {
        if menuVisible { pendingMenuAction = action; clear() }
        else { clear(); action() }
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, willPresentMenuFor configuration: UIEditMenuConfiguration, animator: any UIEditMenuInteractionAnimating) {
        let generation = (configuration.identifier as? NSNumber)?.uint64Value ?? bindingGeneration
        guard acceptsMenuAction(generation: generation) else { return }
        menuVisible = true
    }

    func editMenuInteraction(_ interaction: UIEditMenuInteraction, willDismissMenuFor configuration: UIEditMenuConfiguration, animator: any UIEditMenuInteractionAnimating) {
        let generation = (configuration.identifier as? NSNumber)?.uint64Value ?? bindingGeneration
        animator.addCompletion { [weak self] in
            guard let self, acceptsMenuAction(generation: generation) else { return }
            menuVisible = false
            let action = pendingMenuAction
            pendingMenuAction = nil
            action?()
        }
    }

    private func excerpt(_ range: NSRange) -> String {
        guard range.location >= 0, NSMaxRange(range) <= source.length else { return "" }
        return (source.string as NSString).substring(with: range)
    }
}
