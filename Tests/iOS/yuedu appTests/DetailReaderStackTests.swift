import Combine
import SwiftUI
import UIKit
import XCTest
@testable import yuedu_app

@MainActor
private final class DetailStackState: ObservableObject {
    @Published var path = NavigationPath()
    @Published var reader: DetailReaderRoute?
    @Published var showsDetail = false
    @Published var revision = 0
    var onAppear: (String, UUID?) -> Void = { _, _ in }
}

private struct StackAppearanceProbe: UIViewControllerRepresentable {
    let appeared: () -> Void
    func makeUIViewController(context: Context) -> Controller { Controller(appeared: appeared) }
    func updateUIViewController(_ controller: Controller, context: Context) { controller.appeared = appeared }
    final class Controller: UIViewController {
        var appeared: () -> Void
        init(appeared: @escaping () -> Void) { self.appeared = appeared; super.init(nibName: nil, bundle: nil) }
        required init?(coder: NSCoder) { fatalError("unused") }
        override func viewDidAppear(_ animated: Bool) { super.viewDidAppear(animated); appeared() }
    }
}

private struct StackReaderFixture: View {
    @ObservedObject var state: DetailStackState
    @State private var identity = UUID()

    var body: some View {
        ReaderNavigationContainer {
            Text("Reader \(state.revision)")
                .background(StackAppearanceProbe { state.onAppear("reader", identity) }.frame(width: 0, height: 0))
                .onChange(of: state.revision) { _, _ in state.onAppear("refresh", identity) }
                .navigationDestination(isPresented: $state.showsDetail) {
                    Text("Reader detail")
                        .background(StackAppearanceProbe { state.onAppear("readerDetail", nil) }.frame(width: 0, height: 0))
                }
        }
    }
}

private struct DetailStackFixture: View {
    @ObservedObject var state: DetailStackState

    var body: some View {
        NavigationStack(path: $state.path) {
            Text("Explore")
                .background(StackAppearanceProbe { state.onAppear("explore", nil) }.frame(width: 0, height: 0))
                .navigationDestination(for: ExploreNavigationRoute.self) { _ in
                    Text("Book detail \(state.revision)")
                        .background(StackAppearanceProbe { state.onAppear("bookDetail", nil) }.frame(width: 0, height: 0))
                        .navigationDestination(item: $state.reader) { _ in
                            StackReaderFixture(state: state)
                                .environment(\.readerUsesParentNavigationStack, true)
                                .reservingNavigationBackSwipe()
                        }
                }
        }
    }
}

/// The fixed-page (manga) reader where OnlineBookView and RemoteLibraryBookDetailView
/// put it: a destination of the detail's own stack, with no card navigator.
private struct FixedPageDetailStackFixture: View {
    @ObservedObject var state: DetailStackState
    let store: BookStore

    var body: some View {
        NavigationStack(path: $state.path) {
            Text("Explore")
                .background(StackAppearanceProbe { state.onAppear("explore", nil) }.frame(width: 0, height: 0))
                .navigationDestination(for: ExploreNavigationRoute.self) { _ in
                    Text("Book detail")
                        .background(StackAppearanceProbe { state.onAppear("bookDetail", nil) }.frame(width: 0, height: 0))
                        .navigationDestination(item: $state.reader) { route in
                            FixedPageReaderView(bookId: route.id)
                                .environmentObject(store)
                                .environment(\.readerNavigator, nil)
                                .environment(\.readerUsesParentNavigationStack, true)
                                .background(StackAppearanceProbe { state.onAppear("reader", nil) }.frame(width: 0, height: 0))
                        }
                }
        }
    }
}

@MainActor
final class DetailReaderStackTests: XCTestCase {
    func testExploreReaderStaysOnSameStackThroughRefreshAndDetailRoundTrip() async throws {
        let state = DetailStackState()
        let host = UIHostingController(rootView: DetailStackFixture(state: state))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKey()
        }
        var identities: [UUID] = []
        func awaitScreen(_ name: String, line: UInt = #line, action: () -> Void) async {
            let appeared = expectation(description: "\(name) at line \(line)")
            state.onAppear = { screen, identity in
                guard screen == name else { return }
                if let identity { identities.append(identity) }
                appeared.fulfill()
            }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction, action)
            await fulfillment(of: [appeared], timeout: 5)
        }
        await awaitScreen("explore") { window.makeKeyAndVisible() }
        await awaitScreen("bookDetail") { state.path.append(ExploreNavigationRoute.sourceManager) }
        let bookID = UUID()
        await awaitScreen("reader") { state.reader = DetailReaderRoute(id: bookID) }
        let originalIdentity = try XCTUnwrap(identities.first)
        await awaitScreen("refresh") { state.revision += 1 }
        XCTAssertEqual(state.path.count, 1)
        XCTAssertEqual(state.reader?.id, bookID)
        XCTAssertEqual(identities.last, originalIdentity)
        XCTAssertEqual(navigationControllers(in: host).count, 1, "The pushed reader must not create a second SwiftUI NavigationStack")
        let nav = try XCTUnwrap(navigationControllers(in: host).first)
        XCTAssertEqual(nav.viewControllers.count, 3)
        let readerController = nav.topViewController
        XCTAssertTrue(NavigationBackSwipeReservationController.backGesture(in: nav)?.isEnabled == true)
        XCTAssertTrue(NavigationBackSwipeReservationController.backGesture(in: nav)?.delegate is NavigationBackSwipeReservationController)
        await awaitScreen("readerDetail") { state.showsDetail = true }
        XCTAssertEqual(nav.viewControllers.count, 4)
        XCTAssertFalse(NavigationBackSwipeReservationController.backGesture(in: nav)?.delegate is NavigationBackSwipeReservationController)
        await awaitScreen("reader") { state.showsDetail = false }
        XCTAssertEqual(identities.last, originalIdentity)
        XCTAssertTrue(nav.topViewController === readerController)
        XCTAssertTrue(NavigationBackSwipeReservationController.backGesture(in: nav)?.delegate is NavigationBackSwipeReservationController)
        await awaitScreen("bookDetail") { state.reader = nil }
        XCTAssertEqual(state.path.count, 1)
        await awaitScreen("reader") { state.reader = DetailReaderRoute(id: bookID) }
        XCTAssertNotEqual(identities.last, originalIdentity)
    }

    /// The fixed-page reader used to wrap itself in a NavigationStack whenever it
    /// had no card navigator, nesting a second stack inside the detail's
    /// destination; manga stopped opening from a book detail. The reader picks
    /// its stack before it looks the book up, so an empty shelf exercises that
    /// choice without loading any pages.
    func testFixedPageReaderPushedFromDetailJoinsTheDetailStack() async throws {
        let metadataURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("books-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: metadataURL) }
        let state = DetailStackState()
        let host = UIHostingController(rootView: FixedPageDetailStackFixture(
            state: state,
            store: BookStore(metadataFileURL: metadataURL)
        ))
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKey()
        }
        func awaitScreen(_ name: String, line: UInt = #line, action: () -> Void) async {
            let appeared = expectation(description: "\(name) at line \(line)")
            state.onAppear = { screen, _ in
                if screen == name { appeared.fulfill() }
            }
            var transaction = Transaction()
            transaction.disablesAnimations = true
            withTransaction(transaction, action)
            await fulfillment(of: [appeared], timeout: 5)
        }
        await awaitScreen("explore") { window.makeKeyAndVisible() }
        await awaitScreen("bookDetail") { state.path.append(ExploreNavigationRoute.sourceManager) }
        await awaitScreen("reader") { state.reader = DetailReaderRoute(id: UUID()) }
        let stacks = navigationControllers(in: host)
        XCTAssertEqual(stacks.count, 1, "A manga reader pushed from a book detail must not create a second NavigationStack")
        XCTAssertEqual(stacks.first?.viewControllers.count, 3)
    }

    /// The other side of the same choice: a modal fixed-page reader still brings
    /// the NavigationStack its toolbar lives in.
    func testFixedPageReaderPresentedModallyOwnsItsStack() async throws {
        let metadataURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("books-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: metadataURL) }
        let appeared = expectation(description: "modal reader")
        let host = UIHostingController(rootView:
            FixedPageReaderView(bookId: UUID())
                .environmentObject(BookStore(metadataFileURL: metadataURL))
                .background(StackAppearanceProbe { appeared.fulfill() }.frame(width: 0, height: 0))
        )
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKey()
        }
        window.makeKeyAndVisible()
        await fulfillment(of: [appeared], timeout: 5)
        XCTAssertEqual(navigationControllers(in: host).count, 1, "A modal manga reader needs a stack of its own for its toolbar")
    }

    private func navigationControllers(in root: UIViewController) -> [UINavigationController] {
        ((root as? UINavigationController).map { [$0] } ?? []) + root.children.flatMap { navigationControllers(in: $0) }
    }
}

@MainActor
final class DetailReaderStackPathTests: XCTestCase {
    private var path = NavigationPath(["detail"])
    private var closed = 0
    private var open: DetailReaderStack.OpenReader? = .init()

    private func makeStack() -> DetailReaderStack {
        DetailReaderStack(path: Binding(get: { self.path }, set: { self.path = $0 }), open: open)
    }

    /// A detail page appearing at the end of the path.
    private func openPage(in stack: DetailReaderStack) -> DetailReaderPage? {
        var page: DetailReaderPage?
        stack.pageAppeared(Binding(get: { page }, set: { page = $0 }))
        return page
    }

    func testBackPastACoveredReaderClosesItAndTheNextOneOpens() {
        let stack = makeStack()
        let page = openPage(in: stack)
        stack.push(.book(UUID()), from: page) { self.closed += 1 }
        XCTAssertEqual(path.count, 2)
        stack.readerDisappeared()
        XCTAssertEqual(closed, 0, "covered, not closed")

        path.removeLast()
        stack.pathChanged()
        XCTAssertEqual(closed, 1)

        stack.push(.book(UUID()), from: page) { self.closed += 1 }
        XCTAssertEqual(path.count, 2)
    }

    func testAReaderInSightClosesOnceItHasLeft() {
        let stack = makeStack()
        stack.push(.book(UUID()), from: openPage(in: stack)) { self.closed += 1 }
        path.removeLast()
        stack.pathChanged()
        XCTAssertEqual(closed, 0)
        stack.readerDisappeared()
        XCTAssertEqual(closed, 1)
    }

    func testAPageLeftMeanwhileOpensNothing() {
        let stack = makeStack()
        let page = openPage(in: stack)
        path = NavigationPath(["another detail"])
        stack.push(.book(UUID()), from: page) {}
        XCTAssertEqual(path, NavigationPath(["another detail"]))
        path = NavigationPath()
        stack.push(.book(UUID()), from: page) {}
        XCTAssertTrue(path.isEmpty)
    }

    func testTheSameWorkOpenedAgainIsAnotherPage() {
        let stack = makeStack()
        let left = openPage(in: stack)
        path.removeLast()
        stack.pathChanged()
        path.append("detail")
        stack.pathChanged()
        stack.push(.book(UUID()), from: left) {}
        XCTAssertEqual(path.count, 1, "before the new page appears")
        let page = openPage(in: stack)
        stack.push(.book(UUID()), from: left) {}
        XCTAssertEqual(path.count, 1)
        stack.push(.book(UUID()), from: page) {}
        XCTAssertEqual(path.count, 2)
    }

    func testASecondTapOpensOneReader() {
        let stack = makeStack()
        let page = openPage(in: stack)
        stack.push(.book(UUID()), from: page) {}
        stack.push(.book(UUID()), from: page) {}
        XCTAssertEqual(path.count, 2)
    }

    /// A tab rebuilt with its reader open lets go of the page the reader was opened from.
    func testAClosureHoldingItsPageGoesWithTheTab() {
        final class PageData {}
        var data: PageData? = PageData()
        weak var released = data
        let stack = makeStack()
        stack.push(.book(UUID()), from: openPage(in: stack)) { [data] in _ = (data, stack) }
        data = nil
        XCTAssertNotNil(released)
        open = nil
        XCTAssertNil(released)
    }
}
