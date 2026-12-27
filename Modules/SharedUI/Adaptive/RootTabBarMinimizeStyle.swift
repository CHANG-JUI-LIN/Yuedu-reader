import SwiftUI

/// The root tab bar shrinks to the selected tab while the page scrolls down — iOS 26's
/// `tabBarMinimizeBehavior(.onScrollDown)`, as Apple Music has it. It comes back in full once
/// the page is back at its top, or on a tap on it; scrolling up mid-page, slowly or in a flick,
/// leaves it shrunk (iOS 27.2 simulator, 2026-12-13), though Apple's example says it comes back
/// on a scroll up. The now-playing bar (LNPopupUI, `inheritsBottomBarMetrics` on by default)
/// moves in beside the shrunk bar, its buttons still working. 搜索, as the search tab while it is
/// the last tab (`ContentView.roleTabsTabView`), stays on the right as its own button.
///
/// Before iOS 26 there is no shrunk bar, so the bar stays as it is. Apple supports shrinking on
/// iPhone only: where iPad's `.sidebarAdaptable` puts the bar at the top, it stays in full.
///
/// The `#if compiler` guard is there because the iOS 26 API only exists in the Xcode 26 SDK,
/// and the project still has to compile on older toolchains. A Mac window has no tab bar.
struct RootTabBarMinimizeStyle: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.2) && os(iOS)
        if #available(iOS 26.0, *) {
            content.tabBarMinimizeBehavior(.onScrollDown)
        } else {
            content
        }
        #else
        content
        #endif
    }
}

extension View {
    /// Shrinks the root tab bar while the page scrolls down (iOS 26+).
    func rootTabBarMinimizeStyle() -> some View {
        modifier(RootTabBarMinimizeStyle())
    }
}

#Preview("Root tab bar shrinks on scroll down") {
    TabView {
        NavigationStack {
            List(1...60, id: \.self) { row in
                Text(verbatim: "\(row)")
            }
            .navigationTitle(Text(verbatim: "One"))
            .navigationBarTitleDisplayMode(.inline)
        }
        .tabItem { Label { Text(verbatim: "One") } icon: { Image(systemName: "1.circle") } }

        Text(verbatim: "Two")
            .tabItem { Label { Text(verbatim: "Two") } icon: { Image(systemName: "2.circle") } }
    }
    .rootTabBarMinimizeStyle()
}
