import Foundation

struct ReaderBarVisibility: Equatable, Sendable {
    var showsHeader: Bool
    var showsFooter: Bool
}

enum ReaderOverlayPresentationPolicy {

    /// Whether each bar is drawn — and, by the same call, whether the paginator
    /// reserves space for it.
    ///
    /// **There is deliberately no `isScrolling` parameter.** The bars used to be
    /// free-positioned components that only paged mode drew, which is why scroll
    /// mode had no header or footer at all. Bars are structural: the text area is
    /// inset by their height in both modes, exactly as legado's
    /// `view_book_page.xml` constrains its `ContentTextView` between the two
    /// dividers and then scrolls only the content.
    ///
    /// Both the renderer and `ReaderLayoutMetrics` must ask this one function. If
    /// they ever disagree, the text either slides under a bar or leaves a blank
    /// strip where one was reserved but never drawn.
    static func visibility(
        layout: ReaderBarLayout,
        headerEnabled: Bool,
        footerEnabled: Bool,
        isChapterOpeningPage: Bool
    ) -> ReaderBarVisibility {
        let layout = layout.resolved(isChapterOpening: isChapterOpeningPage)
        return ReaderBarVisibility(
            showsHeader: headerEnabled
                && layout.hasContent(in: .header),
            showsFooter: footerEnabled && layout.hasContent(in: .footer)
        )
    }

    /// The status bar leaves with the reading menu, unless 顯示狀態列
    /// (`showsWhileReading`) keeps it up for the page. The overlay editor hides it
    /// either way: it draws the bars where the status bar would stand.
    static func hidesStatusBar(
        showsReaderChrome: Bool,
        isEditing: Bool,
        showsWhileReading: Bool
    ) -> Bool {
        isEditing || !(showsReaderChrome || showsWhileReading)
    }

    /// The home indicator clears out of the immersive reading page and comes back
    /// with the reader's own bars. 顯示狀態列 is about the status bar alone, so this
    /// is its own rule rather than `hidesStatusBar`'s.
    static func hidesHomeIndicator(
        showsReaderChrome: Bool,
        isEditing: Bool
    ) -> Bool {
        isEditing || !showsReaderChrome
    }
}
