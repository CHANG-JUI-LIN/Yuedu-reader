import Foundation
import Testing
@testable import yuedu_app

/// The Mac shelf's Finder-style selection (Technotes/MacLayout-2026-12-16.md §4.3).
struct BookshelfSelectionTests {
    private let order = (0..<5).map { _ in UUID() }

    @Test("a plain click picks only that book")
    func plainClickPicksOne() {
        var selection = BookshelfSelection()
        selection.click(order[1], .only, in: order)
        selection.click(order[3], .only, in: order)
        #expect(selection.ids == [order[3]])
    }

    @Test("a ⌘-click adds a book, and a second one takes it out again")
    func commandClickToggles() {
        var selection = BookshelfSelection()
        selection.click(order[0], .only, in: order)
        selection.click(order[2], .toggle, in: order)
        #expect(selection.ids == [order[0], order[2]])
        selection.click(order[0], .toggle, in: order)
        #expect(selection.ids == [order[2]])
    }

    @Test("a ⇧-click picks the books between the last click and this one, either way")
    func shiftClickPicksARange() {
        var selection = BookshelfSelection()
        selection.click(order[1], .only, in: order)
        selection.click(order[3], .range, in: order)
        #expect(selection.ids == Set(order[1...3]))
        // The range starts from the same book again, so a ⇧-click above it reaches upward.
        selection.click(order[0], .range, in: order)
        #expect(selection.ids == Set(order[0...1]))
    }

    @Test("a ⇧-click starts from the last ⌘-click")
    func shiftClickStartsFromTheLastToggle() {
        var selection = BookshelfSelection()
        selection.click(order[0], .only, in: order)
        selection.click(order[3], .toggle, in: order)
        selection.click(order[4], .range, in: order)
        #expect(selection.ids == Set(order[3...4]))
    }

    @Test("a ⇧-click with nothing picked before picks just that book")
    func shiftClickWithoutAStart() {
        var selection = BookshelfSelection()
        selection.click(order[2], .range, in: order)
        #expect(selection.ids == [order[2]])
    }

    @Test("⌘A picks every book shown; clearing picks none")
    func selectAllAndClear() {
        var selection = BookshelfSelection()
        selection.selectAll(order)
        #expect(selection.ids == Set(order))
        selection.clear()
        #expect(selection.ids.isEmpty)
    }

    @Test("books the shelf no longer shows leave the selection, and the range starts over")
    func hiddenBooksLeaveTheSelection() {
        var selection = BookshelfSelection()
        selection.click(order[1], .only, in: order)
        selection.click(order[2], .toggle, in: order)
        let shown = [order[0], order[1], order[3]]
        selection.keep(shown)
        #expect(selection.ids == [order[1]])
        // The anchor (order[2]) went, so a ⇧-click picks just its own book.
        selection.click(order[3], .range, in: shown)
        #expect(selection.ids == [order[3]])
    }

    @Test("a right-click acts on the whole selection when its book is in it, in shelf order")
    func menuTargets() {
        let books = order.enumerated().map { index, id in
            ReadingBook(id: id, title: "Book \(index)", contentFilename: "\(index).epub")
        }
        var selection = BookshelfSelection()
        selection.click(order[3], .only, in: order)
        selection.click(order[1], .toggle, in: order)
        let picked = selection.picked(from: books)
        #expect(picked.map(\.id) == [order[1], order[3]])
        #expect(selection.targets(of: books[3], picked: picked) { [$0] }.map(\.id) == [order[1], order[3]])
        #expect(selection.targets(of: books[4], picked: picked) { [$0] }.map(\.id) == [order[4]])
    }
}
