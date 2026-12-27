import SwiftUI

// What every root of the app wears, on iOS (`ContentView`) and on the Mac (`MacAppRoot`): the
// themes on screen, the page background and the player opened from the now-playing bar.

/// Hands the whole app the themes on screen, and only when they may have changed.
///
/// A modifier of its own, not `.environment(\.appThemes, …)` in `ContentView.body`: that body
/// runs for every tab switch, and for a while after a launch SwiftUI took the equal themes it
/// wrote for new ones (seen in the minute after a simulator's boot). The now-playing host then
/// passed its environment to every page, and the page left and the page shown resolved each of
/// their texts again (~530 ms a switch with 600 groups in 資源庫, against ~135; iOS 27.2
/// simulator, 2026-12-23). This one holds a reference alone, so the root's body running again
/// stops here; its own runs when what it reads changes.
struct AppThemesEnvironment: ViewModifier {
    @ObservedObject var subscriptionStore: SubscriptionStore

    func body(content: Content) -> some View {
        content.environment(\.appThemes, Self.themes(subscriptionStore: subscriptionStore))
    }

    static func themes(subscriptionStore: SubscriptionStore) -> ActiveAppThemes {
        ActiveAppThemes(
            light: theme(for: .light, subscriptionStore: subscriptionStore),
            dark: theme(for: .dark, subscriptionStore: subscriptionStore)
        )
    }

    static func theme(for scheme: ColorScheme, subscriptionStore: SubscriptionStore) -> AppearanceThemePreset? {
        GlobalSettings.shared.appThemeOnScreen(
            for: scheme,
            isProActive: subscriptionStore.hasAccess(.readerThemePacks),
            hasResolvedEntitlements: subscriptionStore.hasResolvedEntitlements
        )
    }
}

/// The book a closed reader is still narrating, reopened full screen from the app root's
/// now-playing bar. An audiobook's player opens out of the bar itself (`NowPlayingPopupHost`).
///
/// Its own view, observing `NowPlayingHub`, so the root does not: the hub publishes on every
/// spoken sentence (`currentSegmentIndex`), and the root observing it re-ran `ContentView.body`
/// — the RSS unread count, every tab's icon — once per sentence for as long as TTS played.
/// Re-running this modifier's body does not re-run `content`.
struct AudiobookPlayerPresentation: ViewModifier {
    @ObservedObject private var hub = NowPlayingHub.shared
    let store: BookStore

    func body(content: Content) -> some View {
        content.fullScreenCover(item: $hub.appRootDestination) { destination in
            NowPlayingArtworkDestinationView(destination: destination)
                .environmentObject(store)
        }
    }
}

/// What the now-playing mini-player's artwork opens (`NowPlayingHub.openFromArtwork`), presented
/// full screen by the mini-player's host: the app root, or the reader the mini-player is in.
struct NowPlayingArtworkDestinationView: View {
    let destination: NowPlayingHub.ArtworkDestination
    @EnvironmentObject private var store: BookStore

    var body: some View {
        switch destination {
        case .narratedBook(let bookID):
            // Its reader takes the narration over as it opens (`ReaderView.init`).
            BookReaderView(bookId: bookID)
        case .audiobookPlayer(let bookID):
            // A 作品詳情 audiobook played without adding it to the shelf has no book for the
            // reader entry to open: its player is all there is.
            if store.books.contains(where: { $0.id == bookID }) {
                BookReaderView(bookId: bookID)
            } else {
                AudiobookReaderView(bookId: bookID)
            }
        }
    }
}

/// Retints scrollable Form/List surfaces to the active app theme by hiding the
/// system background and painting the themed page color behind — plus, when the
/// user configured a page background (Pro), the per-scope gradient/image layer.
/// The default palette resolves to the system grouped background, so default users
/// keep the same appearance while the view structure stays stable across updates.
struct ThemedSurfaceBackground: ViewModifier {
    let scope: AppearancePageBackgroundScope
    let isProActive: Bool
    @Bindable private var gs = GlobalSettings.shared
    @Environment(\.colorScheme) private var colorScheme

    /// Custom page background for this tab, with global fallback. Inactive when
    /// the Pro entitlement lapses so backgrounds degrade like themes do.
    private var pageBackgroundSlice: AppearancePageBackgroundSlice? {
        guard isProActive else { return nil }
        return gs.resolvedPageBackgroundSlice(for: scope, colorScheme: colorScheme)
    }

    /// One structure for every state, on purpose.
    ///
    /// An `if/else` over `content` here returns a different branch of
    /// `_ConditionalContent` per state, which gives the tab's whole subtree a new
    /// identity the moment the state flips — and SwiftUI rebuilds a subtree whose
    /// identity changed. That is what popped every pushed screen back to the tab
    /// root ("閃回設定頁") whenever the theme moved between 默認 (no override) and
    /// any real theme, or a page background appeared. Keep `content` wrapped in
    /// exactly one `.background`; branch *inside* it, where an identity change
    /// only costs a redraw of the backdrop.
    func body(content: Content) -> some View {
        let slice = pageBackgroundSlice
        return content.background {
            ZStack {
                // Keep this node present for every appearance. Changing a
                // conditional child here while a reader is directly pushed onto
                // the shelf navigation stack can make SwiftUI reconcile the
                // tab subtree and detach the reader on foreground resume.
                DSColor.groupedBackground
                AppearancePageBackgroundLayerView(slice: slice)
            }
            .ignoresSafeArea()
        }
    }
}
