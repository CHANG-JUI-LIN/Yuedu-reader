import SwiftUI

/// RSS 訂閱: the iOS app's own pages, pushed as there. A feed opens beside its list on a wide
/// window (Technotes/MacLayout-2026-12-16.md §4.6).
struct MacSubscriptionsPage: View {
    var body: some View {
        NavigationStack {
            RSSListView()
        }
    }
}

#Preview {
    MacSubscriptionsPage()
        .environmentObject(BookStore(metadataFileURL: FileManager.default.temporaryDirectory
            .appendingPathComponent("mac-rss-preview.json")))
        .environmentObject(SubscriptionStore.shared)
}
