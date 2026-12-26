import SwiftUI

/// RSS 訂閱: the iOS app's own pages side by side, the feeds, the open feed's articles and the open
/// article (Technotes/MacLayout-2026-12-16.md §3).
struct MacSubscriptionsPage: View {
    @State private var columns = RSSColumns()

    var body: some View {
        HSplitView {
            RSSListView()
                .frame(minWidth: 180, idealWidth: 260, maxWidth: 360, maxHeight: .infinity)
            Group {
                if let feed = columns.feed {
                    feed.page.id(feed.id)
                } else {
                    ContentUnavailableView(localized("Mac.PickFeed"), systemImage: "dot.radiowaves.up.forward")
                }
            }
            .frame(minWidth: 200, idealWidth: 320, maxWidth: 480, maxHeight: .infinity)
            Group {
                if let article = columns.articleID {
                    RSSArticleReaderView(articleID: article).id(article)
                } else {
                    ContentUnavailableView(localized("Mac.PickArticle"), systemImage: "newspaper")
                }
            }
            .frame(minWidth: 240, maxWidth: .infinity, maxHeight: .infinity)
            .layoutPriority(1)
        }
        .environment(columns)
    }
}

#Preview {
    MacSubscriptionsPage()
        .environmentObject(BookStore(metadataFileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-rss-preview.json")))
        .environmentObject(SubscriptionStore.shared)
        .frame(width: 1000, height: 640)
}
