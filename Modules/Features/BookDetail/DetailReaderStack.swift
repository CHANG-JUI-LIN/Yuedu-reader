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
struct DetailReaderStack: Equatable {
    /// The reader opened, at which depth, and what its page does once it is left.
    final class OpenReader {
        fileprivate var reader: (depth: Int, onClose: () -> Void)?
        /// A page is above the reader, so taking both away does not make the reader disappear again.
        fileprivate var isCovered = false
        /// The detail page at each depth of the path.
        fileprivate var pages: [Int: UUID] = [:]
    }

    let path: Binding<NavigationPath>
    /// The tab's own. Weak: `onClose` captures its page, and the page has this value.
    private weak var open: OpenReader?
    private let tab: ObjectIdentifier?

    init(path: Binding<NavigationPath>, open: OpenReader?) {
        self.path = path
        self.open = open
        tab = open.map(ObjectIdentifier.init)
    }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool { lhs.tab == rhs.tab }

    /// `page` is the asking page's own state, made the first time it appears.
    func pageAppeared(_ page: Binding<DetailReaderPage?>) {
        let shown = page.wrappedValue ?? DetailReaderPage(path: path.wrappedValue)
        if page.wrappedValue == nil { page.wrappedValue = shown }
        open?.pages[shown.path.count] = shown.id
    }

    /// Opening waits for the chapter's place or a download: a page left meanwhile opens nothing,
    /// the same work's page opened again included.
    func push(_ route: DetailReaderPathRoute, from page: DetailReaderPage?, onClose: @escaping () -> Void) {
        guard let open, let page else { return }
        // A second tap while the first reader is on its way.
        if let reader = open.reader, path.wrappedValue.count >= reader.depth { return }
        guard path.wrappedValue == page.path, open.pages[page.path.count] == page.id else { return }
        path.wrappedValue.append(route)
        open.reader = (path.wrappedValue.count, onClose)
        open.isCovered = false
    }

    func readerAppeared() { open?.isCovered = false }

    /// The reader's page left the screen. A page opened above it does that too; only a reader
    /// gone from the path is closed.
    func readerDisappeared() {
        guard let open, let reader = open.reader else { return }
        guard path.wrappedValue.count < reader.depth else {
            open.isCovered = true
            return
        }
        open.reader = nil
        reader.onClose()
    }

    /// Back past a covered reader (a long press on Back, a tap on the tab): it is closed too.
    func pathChanged() {
        guard let open else { return }
        let depth = path.wrappedValue.count
        open.pages = open.pages.filter { $0.key <= depth }
        if open.isCovered { readerDisappeared() }
    }
}

/// One opening of a 作品詳情: the path it is the end of, and which opening it is.
struct DetailReaderPage {
    let id = UUID()
    let path: NavigationPath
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
        let stack = DetailReaderStack(path: path, open: open)
        content
            .environment(\.detailReaderStack, stack)
            .onChange(of: path.wrappedValue.count) { stack.pathChanged() }
    }
}

private struct DetailReaderDestinations: ViewModifier {
    private var pages = StackPageEnvironment()

    func body(content: Content) -> some View {
        content.navigationDestination(for: DetailReaderPathRoute.self) { DetailReaderPathPage(route: $0).stackPage(pages) }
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
        .onAppear { stack?.readerAppeared() }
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
