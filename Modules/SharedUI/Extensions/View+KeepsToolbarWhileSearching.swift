import SwiftUI

extension View {
    /// Keeps the navigation bar — its title and toolbar buttons — on screen while this view's
    /// `searchable` field is active. By default an iPhone puts the bar away for the search, so a
    /// sheet's ✓ could not be reached until the search was ended (FB-329).
    ///
    /// Only for a page whose bar holds an action the search is a step towards, such as a
    /// multi-select sheet's ✓. `keeps` is for a page whose bar holds one only at times, as in
    /// 選取 mode. iOS 17.0 has no such control and keeps the system's behaviour.
    func keepsToolbarWhileSearching(_ keeps: Bool = true) -> some View {
        modifier(KeepsToolbarWhileSearching(keeps: keeps))
    }
}

private struct KeepsToolbarWhileSearching: ViewModifier {
    let keeps: Bool

    func body(content: Content) -> some View {
        if #available(iOS 17.1, macOS 14.1, *) {
            content.searchPresentationToolbarBehavior(keeps ? .avoidHidingContent : .automatic)
        } else {
            content
        }
    }
}
