import SwiftUI

/// RSS 訂閱: the iOS app's own pages side by side, the feeds, the open feed's articles and the open
/// article (Technotes/MacLayout-2026-12-16.md §3).
///
/// Not an `HSplitView`: it gives the columns new widths whenever one of them shows another page, and
/// is wider than its window when their least widths do not fit.
struct MacSubscriptionsPage: View {
    @State private var columns = RSSColumns()
    @AppStorage("macSubscriptionsFeedsWidth") private var feedsWidth = 240.0
    @AppStorage("macSubscriptionsArticlesWidth") private var articlesWidth = 320.0

    var body: some View {
        GeometryReader { page in
            let widths = Self.widths(feeds: feedsWidth, articles: articlesWidth, in: page.size.width)
            HStack(spacing: 0) {
                RSSListView()
                    .frame(width: widths.feeds)
                MacColumnDivider(width: $feedsWidth, shown: widths.feeds, range: DSLayout.macFeedsWidths,
                                 name: localized("訂閱"))
                Group {
                    if let feed = columns.feed {
                        feed.page.id(feed.id)
                    } else {
                        ContentUnavailableView(localized("Mac.PickFeed"), systemImage: "dot.radiowaves.up.forward")
                    }
                }
                .frame(width: widths.articles)
                .frame(maxHeight: .infinity)
                MacColumnDivider(width: $articlesWidth, shown: widths.articles, range: DSLayout.macArticlesWidths,
                                 name: localized("文章"))
                Group {
                    if let article = columns.articleID {
                        RSSArticleReaderView(articleID: article).id(article)
                    } else {
                        ContentUnavailableView(localized("Mac.PickArticle"), systemImage: "newspaper")
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .environment(columns)
    }

    /// The widths asked for, less what the article needs in a narrow window: the articles' column
    /// gives way first.
    private static func widths(feeds: CGFloat, articles: CGFloat, in total: CGFloat) -> (feeds: CGFloat, articles: CGFloat) {
        let (feedsRange, articlesRange) = (DSLayout.macFeedsWidths, DSLayout.macArticlesWidths)
        let room = total - DSLayout.macArticleMinWidth
        let feeds = min(max(feeds, feedsRange.lowerBound), max(feedsRange.lowerBound, room - articlesRange.lowerBound), feedsRange.upperBound)
        let articles = min(max(articles, articlesRange.lowerBound), max(articlesRange.lowerBound, room - feeds), articlesRange.upperBound)
        return (feeds, articles)
    }
}

/// The line after a column, which can be dragged to make the column wider or narrower.
private struct MacColumnDivider: View {
    @Binding var width: Double
    /// The column's width on screen, which a narrow window may keep under `width`.
    let shown: CGFloat
    let range: ClosedRange<CGFloat>
    let name: String
    /// The column's width when the drag began.
    @State private var start: CGFloat?

    var body: some View {
        Divider()
            .overlay {
                Color.clear
                    .frame(width: DSLayout.macColumnDividerReach)
                    .contentShape(Rectangle())
                    .onHover { ($0 ? NSCursor.resizeLeftRight : .arrow).set() }
                    .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { drag in
                            let from = start ?? shown
                            start = from
                            set(from + drag.translation.width)
                        }
                        .onEnded { _ in start = nil })
            }
            // Its reach lies over the columns on both sides.
            .zIndex(1)
            .accessibilityElement()
            .accessibilityLabel(name)
            .accessibilityValue(Int(shown).formatted())
            .accessibilityAdjustableAction { direction in
                set(shown + (direction == .increment ? DSSpacing.xl : -DSSpacing.xl))
            }
    }

    private func set(_ width: CGFloat) {
        self.width = min(max(width, range.lowerBound), range.upperBound)
    }
}

#Preview {
    MacSubscriptionsPage()
        .environmentObject(BookStore(metadataFileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-rss-preview.json")))
        .environmentObject(SubscriptionStore.shared)
        .frame(width: 1000, height: 640)
}
