import SwiftUI

/// The iPhone's tab bar and the iPad's tab sidebar, which a page asks to step aside: a Mac window
/// has neither.
extension View {
    func hidesRootTabBar(_ hides: Bool = true, hasBottomBar: Bool = false) -> some View { self }
    func keepsRootTabSidebarAway() -> some View { self }
}
