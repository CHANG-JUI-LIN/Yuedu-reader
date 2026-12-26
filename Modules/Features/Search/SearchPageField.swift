import SwiftUI

/// A search field that stands outside the search page: the Mac's, at the top of the sidebar. The
/// page follows what is typed in it, and searches when it is submitted.
@MainActor
@Observable
final class HostedSearchField {
    var text = ""
    /// Counts the times Return was pressed in the field.
    private(set) var submissions = 0

    func submit() { submissions += 1 }
}

extension EnvironmentValues {
    /// The window's search field; nil where the search page has its own (iOS).
    @Entry var hostedSearchField: HostedSearchField?
}

/// The search page's field: its own, or the window's where there is one. Only the root search page
/// takes the window's; a page searching one source has a field of its own on every platform.
struct SearchPageField: ViewModifier {
    @Binding var query: String
    let isRoot: Bool
    let submit: () -> Void
    @Environment(\.hostedSearchField) private var hosted

    func body(content: Content) -> some View {
        if isRoot, let hosted {
            content
                .onChange(of: hosted.text, initial: true) { _, text in
                    if query != text { query = text }
                }
                // 最近搜索 and an emptied search change the page's query themselves.
                .onChange(of: query) { _, query in
                    if hosted.text != query { hosted.text = query }
                }
                .onChange(of: hosted.submissions) { _, _ in submit() }
        } else {
            content
                // At the tab root on iOS 27 the field rises to the top as the bar slides away.
                .searchable(
                    text: $query,
                    placement: .navigationBarDrawer(displayMode: .always),
                    prompt: localized("輸入書名或作者")
                )
                .onSubmit(of: .search, submit)
        }
    }
}
