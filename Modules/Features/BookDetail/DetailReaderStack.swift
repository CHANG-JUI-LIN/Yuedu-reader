import SwiftUI

/// The path of the tab a 作品詳情 is on, for a page pushed onto it by value: its reader joins the
/// path too (`WorkDetailView.readerStack`).
///
/// Not an item destination: that asks the stack to update what it shows on every run of its page's
/// body, the stack runs the bodies of the pages below again to do so, and on a busy device the two
/// went round inside one layout pass, the app frozen for tens of seconds
/// (Technotes/iOS17ReaderNavigationWatchdog.md, "A detail's reader on a tab's path").
///
/// A value, not a closure, as `OpenPublicLibraryBooksAction` is.
@MainActor
struct DetailReaderStack {
    /// The reader opened, at which depth, and what its page does once it is left.
    fileprivate final class OpenReader {
        var reader: (depth: Int, onClose: () -> Void)?
    }

    fileprivate let path: Binding<NavigationPath>
    fileprivate let open: OpenReader

    func push(_ route: DetailReaderPathRoute, onClose: @escaping () -> Void) {
        // A second tap while the first reader is on its way.
        if let reader = open.reader, path.wrappedValue.count >= reader.depth { return }
        path.wrappedValue.append(route)
        open.reader = (path.wrappedValue.count, onClose)
    }

    /// The reader's page left the screen. A page opened above it does that too; only a reader
    /// gone from the path is closed.
    fileprivate func readerDisappeared() {
        guard let reader = open.reader, path.wrappedValue.count < reader.depth else { return }
        open.reader = nil
        reader.onClose()
    }
}

/// A 作品詳情's reader on its tab's path.
enum DetailReaderPathRoute: Hashable {
    /// A copy's reader; at a 目錄 entry's anchor when one was picked.
    case book(UUID, ReaderTOCTarget? = nil)
    /// A 青空文庫 work not on the shelf yet (`AozoraReaderEntry`).
    case aozora(AozoraWork)
}

extension EnvironmentValues {
    /// Set on a tab whose stack has a path. Only a destination registered by value reads it.
    @Entry var detailReaderStack: DetailReaderStack?
}

extension View {
    /// On the `NavigationStack` that `path` belongs to; its root registers
    /// `detailReaderDestinations()`.
    func detailReaders(on path: Binding<NavigationPath>) -> some View {
        modifier(DetailReaderStackHost(path: path))
    }

    func detailReaderDestinations() -> some View {
        modifier(DetailReaderDestinations())
    }
}

private struct DetailReaderStackHost: ViewModifier {
    let path: Binding<NavigationPath>
    @State private var open = DetailReaderStack.OpenReader()

    func body(content: Content) -> some View {
        content.environment(\.detailReaderStack, DetailReaderStack(path: path, open: open))
    }
}

private struct DetailReaderDestinations: ViewModifier {
    func body(content: Content) -> some View {
        content.navigationDestination(for: DetailReaderPathRoute.self) { DetailReaderPathPage(route: $0) }
    }
}

private struct DetailReaderPathPage: View {
    let route: DetailReaderPathRoute
    @Environment(\.detailReaderStack) private var stack

    var body: some View {
        Group {
            switch route {
            case .book(let id, let target): BookReaderView(bookId: id, openingTOCTarget: target)
            case .aozora(let work): AozoraReaderEntry(work: work)
            }
        }
        // SwiftUI owns this page and its return path: never the shelf's UIKit card driver.
        .environment(\.readerNavigator, nil)
        .environment(\.readerUsesParentNavigationStack, true)
        .navigationBarBackButtonHidden(true)
        .reservingNavigationBackSwipe()
        .onDisappear { stack?.readerDisappeared() }
    }
}

#Preview {
    @Previewable @State var path = NavigationPath()
    NavigationStack(path: $path) {
        Button("Read") { path.append(DetailReaderPathRoute.book(UUID())) }
            .detailReaderDestinations()
    }
    .detailReaders(on: $path)
    .environmentObject(BookStore())
}
