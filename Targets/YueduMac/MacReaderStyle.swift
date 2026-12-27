import AppKit
import YueduCoreText

/// What a book window lays its pages out and draws them with: the reader's settings as they stand
/// (`MacReaderAppearance.style`). A value, so a window tells what changed and does only that.
struct MacReaderStyle: Equatable {
    /// The built-in background the pages sit on; 黑色 is dark.
    var theme: ReaderTheme
    /// Everything about the text but where it sits on a page (`renderSettings`).
    var input: ReaderRenderSettingsSnapshotInput
    var bars: MacReaderBars
    /// 頁首頁尾、氣泡 and underline styles, which change a chapter's document.
    var documentStyle: ReaderDocumentStyleFingerprint
    var allowsTwoPages: Bool
    /// 捲動 instead of pages.
    var scrolls: Bool

    /// The settings a page of `arrangement` is laid out with.
    func renderSettings(in arrangement: MacPageArrangement, writingMode: ReaderWritingMode,
                        translation: ReaderTranslationPresentation, bookID: UUID?, displayScale: CGFloat) -> ReaderRenderSettings {
        var input = input
        let insets = arrangement.contentInsets
        input.marginH = insets.left
        input.writingMode = writingMode
        input.translation = translation
        input.bookID = bookID
        input.displayScale = displayScale
        return ReaderRenderSettingsSnapshotBuilder.make(
            input: input, surface: .paged(contentInsets: insets, marginV: insets.top, footerHeight: 0)
        )
    }
}

extension MacReaderStyle {
    /// The settings a scrolling book is laid out with.
    func scrollSettings(in arrangement: MacStripArrangement, writingMode: ReaderWritingMode,
                        translation: ReaderTranslationPresentation, bookID: UUID?, displayScale: CGFloat) -> ReaderRenderSettings {
        var input = input
        input.marginH = arrangement.insets.left
        input.writingMode = writingMode
        input.translation = translation
        input.bookID = bookID
        input.displayScale = displayScale
        return ReaderRenderSettingsSnapshotBuilder.make(
            input: input, surface: .scroll(contentInsets: arrangement.insets, marginV: arrangement.insets.top, footerHeight: 0)
        )
    }
}

/// 頁首頁尾 and 邊距 as the reader set them, and the room they leave the text.
struct MacReaderBars: Equatable {
    var layout: ReaderBarLayout
    var showsHeader: Bool
    var showsFooter: Bool
    var headerTopPadding: CGFloat
    var footerBottomPadding: CGFloat
    var headerHorizontalPadding: CGFloat
    var footerHorizontalPadding: CGFloat
    var marginH: CGFloat
    var marginV: CGFloat
    var marginTop: CGFloat
    var marginBottom: CGFloat

    /// Keeps a bar off the window's rounded corners, as the safe area does on iPhone.
    private static let edge = DSSpacing.md
    /// The text's column in one wide page: a line the width of the window is too long to follow.
    private static let widestColumn: CGFloat = 860

    private var rowHeight: CGFloat { CGFloat(layout.style.normalized.fontSize) }

    private func extent(divider: Bool) -> CGFloat {
        ReaderBarRenderer.extent(fontSize: rowHeight, showsDivider: divider)
    }

    var headerOffset: CGFloat {
        ReaderLayoutMetrics.headerBarTopOffset(safeTop: Self.edge, headerTopPadding: headerTopPadding,
                                               edgeDistance: layout.edgeDistances.header)
    }

    var footerOffset: CGFloat {
        ReaderLayoutMetrics.footerBarBottomOffset(safeBottom: Self.edge, footerBottomPadding: footerBottomPadding,
                                                  edgeDistance: layout.edgeDistances.footer)
    }

    var headerExtent: CGFloat { extent(divider: layout.showsHeaderDivider) }
    var footerExtent: CGFloat { extent(divider: layout.showsFooterDivider) }

    /// What the text keeps clear of on a page `width` wide. The toolbar lies over the top margin, so
    /// the text starts under it whatever the reader's own margin.
    func contentInsets(pageWidth width: CGFloat, isOnlyPage: Bool, isVertical: Bool, scrolls: Bool) -> NSEdgeInsets {
        let bars = ReaderLayoutMetrics.barContentInsets(
            safeTop: Self.edge, safeBottom: Self.edge,
            showsHeader: showsHeader && layout.reservesSpace(in: .header, isScrolling: scrolls),
            showsFooter: showsFooter && layout.reservesSpace(in: .footer, isScrolling: scrolls),
            verticalMargin: marginV, headerTopPadding: headerTopPadding, footerBottomPadding: footerBottomPadding,
            headerExtent: headerExtent, footerExtent: footerExtent, edgeDistances: layout.edgeDistances,
            topMargin: marginTop, bottomMargin: marginBottom,
            headerInnerMargin: CGFloat(layout.headerMargins.inner), footerInnerMargin: CGFloat(layout.footerMargins.inner)
        )
        var side = ReaderReadableWidthPolicy.effectiveMargin(marginH, pageWidth: width)
        if isOnlyPage, !isVertical { side = max(side, ((width - Self.widestColumn) / 2).rounded(.down)) }
        return NSEdgeInsets(top: max(bars.top, MacPageArrangement.toolbarHeight + DSSpacing.md), left: side,
                            bottom: bars.bottom, right: side)
    }

    /// The row the header is drawn in, over `page`.
    func headerFrame(inPage page: CGRect) -> CGRect {
        CGRect(x: page.minX, y: page.minY + headerOffset, width: page.width, height: headerExtent)
    }

    /// The row the footer is drawn in, under `page`'s text.
    func footerFrame(inPage page: CGRect) -> CGRect {
        CGRect(x: page.minX, y: page.maxY - footerOffset - footerExtent, width: page.width, height: footerExtent)
    }
}
