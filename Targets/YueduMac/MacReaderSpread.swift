import AppKit
import YueduCoreText

/// How a book window's area is shared by its pages: one page across it, or two side by side when
/// 雙頁 is on and the window is large enough for them (`ReaderSpreadPolicy`, the rule iPad windows
/// go by). The pages reach the window's top edge: the toolbar lies over their top margin, so it can
/// hide without moving them.
struct MacPageArrangement: Equatable {
    /// The margins around a page's text. The toolbar shows over the top one, and the page number
    /// is drawn in the bottom one.
    static let pageMargins = NSEdgeInsets(top: 64, left: 40, bottom: 64, right: 40)
    /// Beside each page of a spread, on its outer side only: the outer margins are the wide ones.
    private static let spreadOuterMargin = DSSpacing.xxl

    let viewport: CGSize
    let showsTwoPages: Bool

    init(viewport: CGSize, allowsTwoPages: Bool) {
        self.viewport = viewport
        showsTwoPages = allowsTwoPages && Self.holdsTwoPages(viewport)
    }

    /// Whether a window of this size has room for two pages.
    static func holdsTwoPages(_ viewport: CGSize) -> Bool {
        ReaderSpreadPolicy.effectiveMode(preferredMode: .doublePage, viewportSize: viewport,
                                         horizontalSizeClassIsRegular: true, isScrollMode: false) == .doublePage
    }

    /// What the engine lays every page out at.
    var pageSize: CGSize {
        guard showsTwoPages else { return viewport }
        let shared = viewport.width - 2 * Self.spreadOuterMargin - DSLayout.readerSpreadGutter
        return CGSize(width: (shared / 2).rounded(.down), height: viewport.height)
    }

    /// Where the spread's page `index`, in reading order, sits in the window: the first on the
    /// left, or on the right in a book that reads right to left.
    func frame(ofPage index: Int, readsRightToLeft: Bool) -> CGRect {
        guard showsTwoPages else { return CGRect(origin: .zero, size: viewport) }
        let size = pageSize
        let isLeft = (index == 0) != readsRightToLeft
        let x = isLeft ? Self.spreadOuterMargin : viewport.width - Self.spreadOuterMargin - size.width
        return CGRect(origin: CGPoint(x: x, y: 0), size: size)
    }

    /// The row the page number is drawn in, in the middle of the page's bottom margin.
    static func footerFrame(inPage page: CGRect) -> CGRect {
        let height = ReaderBarRenderer.rowHeight(fontSize: ReaderBarLayout.macReader.style.fontSize)
        return CGRect(x: page.minX, y: page.maxY - (pageMargins.bottom + height) / 2, width: page.width, height: height)
    }
}

/// What a book window shows at once: one page, or two facing ones, with the colours they were
/// drawn in and where they sit. One value, so a relayout replaces all of it together.
struct MacReaderSpread {
    struct Page {
        let content: BrowserPageContent
        /// The page's text, for VoiceOver.
        let text: String
        /// The page number and the place in the book; nil while the page or its chapter is still
        /// being laid out.
        let footer: ReaderBarRenderModel?
        /// The text the page holds, for the bookmarks and notes on it; nil without the book's text.
        let range: ReaderPageBookmarkRange?
    }

    /// Rises with every spread shown, for the view to tell a new one.
    let revision: Int
    let arrangement: MacPageArrangement
    let readsRightToLeft: Bool
    /// In reading order. One in a spread its chapter ends on: the other half stays blank.
    let pages: [Page]
    let colors: Colors
    /// The chapter the pages are from, for selecting its text and finding marks on them. Nil while
    /// the pages hold none of it.
    let chapter: MacReaderChapterText?

    /// The colours of what is not the book's own text: the area around the pages, the page numbers
    /// and the toolbar over them.
    struct Colors: Equatable {
        let text: NSColor
        let background: NSColor
        let isDark: Bool

        /// The reader's 閱讀背景.
        init(_ theme: ReaderTheme) {
            text = theme.builtInTextColor
            background = theme.builtInBackgroundColor
            isDark = theme == .night
        }

        /// The colour `pages` paint themselves when the book gives its pages one, which it keeps in
        /// every 閱讀背景 as on iOS; the reader's 閱讀背景 otherwise.
        init(of pages: [BrowserPageContent], in theme: ReaderTheme) {
            let own = pages.lazy.compactMap(\.ownPageColor).first
            background = own ?? theme.builtInBackgroundColor
            isDark = own.map {
                ReaderBackgroundTone.isDark(red: $0.redComponent, green: $0.greenComponent, blue: $0.blueComponent)
            } ?? (theme == .night)
            text = (own == nil ? theme : isDark ? .night : .white).builtInTextColor
        }
    }
}

private extension BrowserPageContent {
    /// The book's own colour for the whole page, in sRGB. Nil without one, or with one the 閱讀背景
    /// shows through.
    var ownPageColor: NSColor? {
        guard case .page(let list, _) = self else { return nil }
        for case .fill(let fill) in list.items where fill.isBackgroundPaint {
            guard let color = fill.color.usingColorSpace(.sRGB), color.alphaComponent == 1 else { return nil }
            return color
        }
        return nil
    }
}

extension ReaderBarLayout {
    /// The Mac reader's 頁首頁尾: the page number and the book's percentage in the middle of the
    /// footer (Technotes/MacLayout-2026-12-16.md §4.4).
    static let macReader = ReaderBarLayout(fields: [
        ReaderBarField(kind: .chapterPage, slot: .footerCenter),
        ReaderBarField(kind: .totalProgressText, slot: .footerCenter),
    ])
}
