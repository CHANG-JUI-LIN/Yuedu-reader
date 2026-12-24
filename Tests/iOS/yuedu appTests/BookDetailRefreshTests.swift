import Testing
@testable import yuedu_app

/// 下拉刷新 on a detail page (feedback #229).
@MainActor
@Suite("Book detail refresh")
struct BookDetailRefreshTests {
    @Test("the refresh finishes although SwiftUI cancels its action when the page updates")
    func finishesWhenCancelled() async {
        var finished = false
        let action = Task { @MainActor in
            await BookDetailRefreshModifier.finishing {
                await Task.yield()
                finished = !Task.isCancelled
            }
        }
        action.cancel()
        await action.value
        #expect(finished)
    }
}
