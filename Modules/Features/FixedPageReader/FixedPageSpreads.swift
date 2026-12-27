import CoreGraphics

// MARK: - Pages as the paged reader shows them
//
// One page at a time or two side by side, a wide scan cut into its two halves first. The paged
// readers of both platforms turn through these.

enum FixedPageSpreads {
    /// The chapter's pages in reading order, each one cut in two when 自動切分雙頁大圖 is on.
    static func displayPages(_ pages: [FixedPage], for configuration: FixedPageReaderConfiguration) -> [FixedPage] {
        guard configuration.splitWideImages else { return pages }
        let sides: [FixedPage.SubPageSide] = configuration.progression == .rightToLeft
            ? [.right, .left] : [.left, .right]
        return pages.flatMap { page in
            sides.map { side in
                var half = page
                half.subPageSide = side
                return half
            }
        }
    }

    /// Whether two pages stand side by side in an area of `size`.
    static func showsTwoPages(_ configuration: FixedPageReaderConfiguration, in size: CGSize) -> Bool {
        switch configuration.pageSpreadLayout {
        case .single: return false
        case .double: return true
        case .auto: return size.width > size.height
        }
    }

    /// `pages` (`displayPages`) in the groups shown at once; the cover stands alone when
    /// 封面單頁偏移 is on.
    static func spreads(
        of pages: [FixedPage], for configuration: FixedPageReaderConfiguration, in size: CGSize
    ) -> [[FixedPage]] {
        guard showsTwoPages(configuration, in: size) else { return pages.map { [$0] } }
        var spreads: [[FixedPage]] = []
        var rest = pages[...]
        if configuration.pageOffset, let cover = rest.popFirst() { spreads.append([cover]) }
        while !rest.isEmpty {
            spreads.append(Array(rest.prefix(2)))
            rest = rest.dropFirst(2)
        }
        return spreads
    }

    /// The spread that shows page `pageIndex`.
    static func index(ofPage pageIndex: Int, in spreads: [[FixedPage]]) -> Int {
        spreads.firstIndex { $0.contains { $0.id == pageIndex } }
            ?? min(max(0, pageIndex), max(0, spreads.count - 1))
    }
}
