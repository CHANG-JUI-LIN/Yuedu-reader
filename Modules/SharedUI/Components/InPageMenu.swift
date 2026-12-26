import SwiftUI

extension View {
    /// A menu in a page's own content, whose label says all it shows. The Mac would draw it as a grey
    /// button with an arrow of its own; the rows of a list, a form or a bar need no such word.
    func inPageMenu() -> some View {
        #if os(macOS)
        menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        #else
        self
        #endif
    }
}
