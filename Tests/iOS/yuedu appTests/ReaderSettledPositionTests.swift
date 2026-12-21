import Foundation
import Testing
import UIKit
@testable import yuedu_app

/// 回饋中心 #247: a book with a module's 段評 reopened on 6/16 after being left on 7/16. The
/// reopen lays the chapter out before the comments are in; the page holding the saved place
/// starts earlier than it, and that start, once the comments arrive, is on the page before.
@MainActor
@Suite("Reader settled position", .serialized)
struct ReaderSettledPositionTests {
    /// A chapter's pages as the positions they start at, in reading order; the page a position
    /// is on is the last one starting at or before it.
    ///
    /// The layouts this suite needs, written out: the legacy paginator that used to lay them out
    /// is gone, and `ReaderSettledPosition` only reads a layout through `pageIndex`.
    private struct Pages {
        let starts: [CoreTextReadingPosition]

        var count: Int { starts.count }

        /// A page of comment cards shares its offset with the text page after it and comes
        /// before it (`translationOffset`). A layout without such pages reads a place among
        /// the cards as its source character.
        func page(of position: CoreTextReadingPosition) -> Int? {
            guard position.spineIndex == 0 else { return nil }
            let hasCards = starts.contains { $0.translationOffset != nil }
            func key(_ place: CoreTextReadingPosition) -> (Int, Int) {
                (place.charOffset, hasCards ? (place.translationOffset ?? .max) : .max)
            }
            return starts.lastIndex { key($0) <= key(position) }
        }

        func start(_ page: Int) -> CoreTextReadingPosition { starts[page] }
    }

    /// The chapter laid out before its comments are in: sixteen pages of 100 characters.
    private static let plain = Pages(starts: (0..<16).map { CoreTextReadingPosition(spineIndex: 0, charOffset: $0 * 100) })

    /// The same chapter with the comments in: a bubble and a 熱評 card after every paragraph
    /// leave 60 characters of text a page, and the cards after the paragraph ending at 600 fill
    /// a page of their own.
    private static let decorated: Pages = {
        var starts = (0..<27).map { CoreTextReadingPosition(spineIndex: 0, charOffset: $0 * 60) }
        starts.insert(CoreTextReadingPosition(spineIndex: 0, charOffset: 600, translationOffset: 0), at: 10)
        return Pages(starts: starts)
    }()

    private static func page(of position: CoreTextReadingPosition, in pages: Pages) -> Int? {
        pages.page(of: position)
    }

    private static func pageStart(_ page: Int, in pages: Pages) -> CoreTextReadingPosition {
        pages.start(page)
    }

    @Test("a book reopened before its comments arrive is on the saved page once they do")
    func reopenBeforeCommentsArrive() throws {
        let decorated = Self.decorated, plain = Self.plain

        // Left on a later page of the chapter with the comments shown: its start is the saved place.
        let left = try #require((6..<decorated.count - 1).first { page in
            let saved = Self.pageStart(page, in: decorated)
            guard saved.translationOffset == nil, let reopened = Self.page(of: saved, in: plain) else { return false }
            return Self.pageStart(reopened, in: plain) != saved
        })
        let saved = Self.pageStart(left, in: decorated)

        // Reopened: laid out without the comments, on the page that holds the saved place.
        let reopenedPage = try #require(Self.page(of: saved, in: plain))
        let reopenedStart = Self.pageStart(reopenedPage, in: plain)
        #expect(reopenedStart.charOffset < saved.charOffset)
        #expect(Self.page(of: reopenedStart, in: decorated) == left - 1,
                "the page start the reopen settled on is a page earlier once the comments are in")

        // The app put that page up for the saved place: the reader is still at the saved place.
        let settled = ReaderSettledPosition.resolve(
            pageStart: reopenedStart, held: saved, readerDriven: false, isPlaceholder: false,
            pageIndex: { Self.page(of: $0, in: plain) })
        #expect(settled == saved)
        #expect(settled.flatMap { Self.page(of: $0, in: decorated) } == left, "the comments arrive and the page is the one left")

        // Another chapter landing re-publishes the same page: still the saved place.
        let republished = ReaderSettledPosition.resolve(
            pageStart: reopenedStart, held: settled, readerDriven: false, isPlaceholder: false,
            pageIndex: { Self.page(of: $0, in: plain) })
        #expect(republished == saved)

        // The relayout with the comments puts up the saved place's own page, whose start it is.
        let relaid = ReaderSettledPosition.resolve(
            pageStart: Self.pageStart(left, in: decorated), held: republished, readerDriven: false, isPlaceholder: false,
            pageIndex: { Self.page(of: $0, in: decorated) })
        #expect(relaid == saved)
    }

    /// A page of nothing but comment cards shares its offset with the text page after it; the
    /// saved place says which it is (`translationOffset`). At the reopen that page is not there
    /// and the place shows on the text page at its offset; the comments arrive and it is on the
    /// cards' page again.
    @Test("a book left on a page of comment cards is back on it once they arrive")
    func reopenOnPageOfCards() throws {
        let decorated = Self.decorated, plain = Self.plain

        let left = try #require((1..<decorated.count).first { Self.pageStart($0, in: decorated).translationOffset != nil },
                                "the fixture has a page that starts among the cards")
        let saved = Self.pageStart(left, in: decorated)
        let reopenedPage = try #require(Self.page(of: saved, in: plain))
        let reopenedStart = Self.pageStart(reopenedPage, in: plain)
        #expect(reopenedStart != saved)

        let settled = ReaderSettledPosition.resolve(
            pageStart: reopenedStart, held: saved, readerDriven: false, isPlaceholder: false,
            pageIndex: { Self.page(of: $0, in: plain) })
        #expect(settled == saved, "the reopen keeps the place among the cards, not the text page's start")
        #expect(settled.flatMap { Self.page(of: $0, in: decorated) } == left)
    }

    @Test("a turn the reader makes, a page elsewhere, a placeholder and the chapter's end take the page's start")
    func pageStartWhenNotTheSamePlace() throws {
        let plain = Self.plain
        let index: (CoreTextReadingPosition) -> Int? = { Self.page(of: $0, in: plain) }
        let start = Self.pageStart(4, in: plain)
        let midPage = CoreTextReadingPosition(spineIndex: 0, charOffset: start.charOffset + 10)
        #expect(index(midPage) == 4)

        #expect(ReaderSettledPosition.resolve(pageStart: start, held: midPage, readerDriven: true, isPlaceholder: false,
                                              pageIndex: index) == start, "the reader turned: where the page starts")
        #expect(ReaderSettledPosition.resolve(pageStart: start, held: midPage, readerDriven: false, isPlaceholder: true,
                                              pageIndex: index) == start)
        let elsewhere = Self.pageStart(2, in: plain)
        #expect(ReaderSettledPosition.resolve(pageStart: start, held: elsewhere, readerDriven: false, isPlaceholder: false,
                                              pageIndex: index) == start, "held on another page: the page shown")
        let otherChapter = CoreTextReadingPosition(spineIndex: 1, charOffset: start.charOffset + 10)
        #expect(ReaderSettledPosition.resolve(pageStart: start, held: otherChapter, readerDriven: false, isPlaceholder: false,
                                              pageIndex: index) == start)
        let last = Self.pageStart(plain.count - 1, in: plain)
        #expect(ReaderSettledPosition.resolve(pageStart: last, held: .init(spineIndex: 0, charOffset: .max), readerDriven: false,
                                              isPlaceholder: false, pageIndex: index) == last, "the chapter's end is not a place")
        #expect(ReaderSettledPosition.resolve(pageStart: start, held: nil, readerDriven: false, isPlaceholder: false,
                                              pageIndex: index) == start)

        // A spread shows the page after too.
        let onSecond = CoreTextReadingPosition(spineIndex: 0, charOffset: Self.pageStart(5, in: plain).charOffset + 10)
        #expect(ReaderSettledPosition.resolve(pageStart: start, held: onSecond, readerDriven: false, isPlaceholder: false,
                                              pageCount: 2, pageIndex: index) == onSecond)
        #expect(ReaderSettledPosition.resolve(pageStart: start, held: onSecond, readerDriven: false, isPlaceholder: false,
                                              pageIndex: index) == start)
    }
}
