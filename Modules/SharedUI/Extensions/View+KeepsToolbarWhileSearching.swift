import SwiftUI

extension View {
    /// Keeps the navigation bar — its title and toolbar buttons — on screen while this view's
    /// `searchable` field is active. By default an iPhone puts the bar away for the search, so a
    /// sheet's ✓ could not be reached until the search was ended (FB-329).
    ///
    /// Only for a page whose bar holds an action the search is a step towards, such as a
    /// multi-select sheet's ✓. iOS 17.0 has no such control and keeps the system's behaviour.
    func keepsToolbarWhileSearching() -> some View {
        modifier(KeepsToolbarWhileSearching())
    }
}

private struct KeepsToolbarWhileSearching: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 17.1, macOS 14.1, *) {
            content.searchPresentationToolbarBehavior(.avoidHidingContent)
        } else {
            content
        }
    }
}
