import AppKit
import YueduCoreText

/// How a book window's area is shared by its pages: one page across it, or two side by side when
/// 雙頁 is on and the window is large enough for them (`ReaderSpreadPolicy`, the rule iPad windows
/// go by). The pages reach the window's top edge: the toolbar lies over their top margin, so it can
/// hide without moving them.
struct MacPageArrangement: Equatable {
    /// How far down the window its toolbar reaches.
    static let toolbarHeight: CGFloat = 52
    /// Beside each page of a spread, on its outer side only: the outer margins are the wide ones.
    private static let spreadOuterMargin = DSSpacing.xxl

    let viewport: CGSize
    let showsTwoPages: Bool
    /// 頁首頁尾 and 邊距, which take their room from each page.
    let bars: MacReaderBars
    /// Vertical writing, whose columns are as long as the page is high.
    let isVertical: Bool

    init(viewport: CGSize, style: MacReaderStyle, isVertical: Bool) {
        self.viewport = viewport
        showsTwoPages = style.allowsTwoPages && Self.holdsTwoPages(viewport)
        bars = style.bars
        self.isVertical = isVertical
    }

    /// The margins around a page's text. The toolbar shows over the top one.
    var contentInsets: NSEdgeInsets {
        bars.contentInsets(pageWidth: pageSize.width, isOnlyPage: !showsTwoPages, isVertical: isVertical, scrolls: false)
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
}

/// What a book window shows at once: one page, or two facing ones, with the colours they were
/// drawn in and where they sit. One value, so a relayout replaces all of it together.
struct MacReaderSpread {
    struct Page {
        let content: BrowserPageContent
        /// The page's text, for VoiceOver.
        let text: String
        /// The page's number in the book as laid out so far.
        let index: Int
        /// The text the page holds, for the bookmarks and notes on it; nil without the book's text.
        let range: ReaderPageBookmarkRange?
        var links = LinkInteractionRegionSet.empty
        /// The videos, sounds and web pages of its chapter.
        var media: [Int: EPUBMediaAttachment] = [:]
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

    /// The colours of what is not the book's own text: the area around the pages, 頁首頁尾 and the
    /// toolbar over them.
    struct Colors: Equatable {
        let text: NSColor
        let background: NSColor
        /// A saved background's picture, over `background`.
        let picture: URL?
        let isDark: Bool

        /// The reader's 閱讀背景.
        init(_ style: MacReaderStyle) {
            text = style.input.textColor
            background = style.input.backgroundColor
            picture = style.input.readerBackgroundImageURL
            isDark = Self.isDark(background) ?? (style.theme == .night)
        }

        /// The colour `pages` paint themselves when the book gives its pages one, which it keeps in
        /// every 閱讀背景 but a picture, as on iOS; the reader's 閱讀背景 otherwise.
        init(of pages: [BrowserPageContent], in style: MacReaderStyle) {
            self.init(bookColor: pages.lazy.compactMap(\.ownPageColor).first, in: style)
        }

        /// The same for a chapter that scrolls, which the book gives `bookColor`.
        init(bookColor: NSColor?, in style: MacReaderStyle) {
            let worn = Self(style)
            guard worn.picture == nil, let own = bookColor else {
                self = worn
                return
            }
            background = own
            picture = nil
            isDark = Self.isDark(own) ?? false
            text = (isDark ? ReaderTheme.night : .white).builtInTextColor
        }

        private static func isDark(_ color: NSColor) -> Bool? {
            color.usingColorSpace(.sRGB).map {
                ReaderBackgroundTone.isDark(red: $0.redComponent, green: $0.greenComponent, blue: $0.blueComponent)
            }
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
