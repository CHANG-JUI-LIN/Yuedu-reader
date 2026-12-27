import Foundation

/// The Mac shelf's selection (Technotes/MacLayout-2026-12-16.md §4.3), as Finder's: a click
/// picks one book, a ⌘-click adds or removes one, and a ⇧-click picks every book between the
/// last plain or ⌘-click and this one.
struct BookshelfSelection: Equatable, Sendable {
    enum Click: Sendable {
        /// A plain click.
        case only
        /// ⌘-click.
        case toggle
        /// ⇧-click.
        case range
    }

    private(set) var ids: Set<UUID> = []
    /// Where the next ⇧-click's range starts.
    private var anchor: UUID?

    /// A click on `id`, on a shelf showing `order`.
    mutating func click(_ id: UUID, _ click: Click, in order: [UUID]) {
        switch click {
        case .only:
            ids = [id]
            anchor = id
        case .toggle:
            if ids.remove(id) == nil { ids.insert(id) }
            anchor = id
        case .range:
            guard let anchor, let start = order.firstIndex(of: anchor), let end = order.firstIndex(of: id) else {
                self.click(id, .only, in: order)
                return
            }
            ids = Set(order[min(start, end)...max(start, end)])
        }
    }

    /// What the list's own selection became.
    mutating func replace(_ ids: Set<UUID>) {
        self.ids = ids
        if ids.count == 1 { anchor = ids.first } else if let anchor, !ids.contains(anchor) { self.anchor = nil }
    }

    /// An arrow key in a grid: the book `step` places on from the last one picked, alone. Returns
    /// the book it picked, to scroll to; nil past either end.
    mutating func move(by step: Int, in order: [UUID]) -> UUID? {
        guard let current = anchor.flatMap(order.firstIndex(of:)) else {
            guard let first = order.first else { return nil }
            click(first, .only, in: order)
            return first
        }
        guard order.indices.contains(current + step) else { return nil }
        click(order[current + step], .only, in: order)
        return order[current + step]
    }

    /// ⌘A: every book the shelf shows.
    mutating func selectAll(_ order: [UUID]) {
        ids = Set(order)
        anchor = order.first
    }

    mutating func clear() {
        ids = []
        anchor = nil
    }

    /// Keeps only the books the shelf still shows: a deleted book, or one another sidebar row
    /// left out, is not acted on.
    mutating func keep(_ shown: [UUID]) {
        ids.formIntersection(shown)
        if let anchor, !ids.contains(anchor) { self.anchor = nil }
    }

    /// The selected books of `books`, in their order.
    func picked(from books: [ReadingBook]) -> [ReadingBook] {
        books.filter { ids.contains($0.id) }
    }

    /// What a right-click or a book's ••• acts on: the whole selection (`picked`, worked out
    /// once for every book's menu) when the book is in it, otherwise that book `alone`.
    func targets<Targets>(of book: ReadingBook, picked: Targets, alone: (ReadingBook) -> Targets) -> Targets {
        ids.contains(book.id) ? picked : alone(book)
    }
}
