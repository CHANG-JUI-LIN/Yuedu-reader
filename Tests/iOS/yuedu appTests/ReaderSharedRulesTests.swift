import CoreGraphics
import Foundation
import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

/// The reader rules the iOS app and the Mac app share. The Mac target has no tests of its own, so
/// what its book windows go by is covered here.
@Suite("Reader rules shared with the Mac", .serialized)
@MainActor
struct ReaderSharedRulesTests {
    /// A book whose chapters have these numbers of pages. Pairing asks it only where a page is.
    private final class Book: StablePositionResolving {
        let chapters: [Int]
        var pageCount: Int { chapters.reduce(0, +) }

        init(chapters: [Int]) { self.chapters = chapters }

        func localPosition(for globalPage: Int) -> (spineIndex: Int, localPage: Int) {
            var page = globalPage
            for (spine, count) in chapters.enumerated() {
                if page < count { return (spine, page) }
                page -= count
            }
            return (chapters.count - 1, page + (chapters.last ?? 0))
        }

        func pageIndex(forSpine spineIndex: Int, charOffset: Int) -> Int { 0 }
        func pageIndex(for position: CoreTextReadingPosition) -> Int? { nil }
        func estimatedGlobalPage(for position: CoreTextReadingPosition) -> Int? { nil }
        func readingPosition(forPage page: Int) -> CoreTextReadingPosition? { nil }
        func charOffset(forPage page: Int) -> (spineIndex: Int, charOffset: Int) { (0, 0) }
        func charOffset(forSpine spineIndex: Int, fragment: String) -> Int? { nil }
        func lastPageIndex(ofChapter spineIndex: Int) -> Int? { nil }
        func chapterPagination(forSpine spineIndex: Int, charOffset: Int) -> ChapterPagination? { nil }
        func chapterText(forSpine spineIndex: Int) -> String? { nil }
        func chapterTranslationText(forSpine spineIndex: Int, readingOffset: Int) -> (text: String, readingOffset: Int)? { nil }
        func chapterPronunciationHints(forSpine spineIndex: Int) -> [TTSPronunciationHint] { [] }
        func chapterParagraphRanges(forSpine spineIndex: Int) -> [NSRange] { [] }
        func chapterAnchorOffsets(forSpine spineIndex: Int) -> [String: Int]? { nil }
    }

    @Test("turning by spreads shows every page once, and never faces two chapters")
    func spreadsWalkTheBook() {
        // Chapters ending on a spread's first page, on its second, and one page long.
        let book = Book(chapters: [3, 4, 1, 2])
        var starts = [0]
        while let next = book.nextSpreadStart(after: starts.last!, pageCount: book.pageCount) { starts.append(next) }
        #expect(starts == [0, 2, 3, 5, 7, 8])

        let shown = starts.flatMap { [$0] + (book.spreadPartner(of: $0, pageCount: book.pageCount).map { [$0] } ?? []) }
        #expect(shown == Array(0..<book.pageCount))

        var back = [starts.last!]
        while let previous = book.previousSpreadStart(before: back.last!) { back.append(previous) }
        #expect(back == starts.reversed())
    }

    @Test("a turn from a spread's second page goes where one from its first page goes")
    func spreadTurnsFromEitherPage() {
        let book = Book(chapters: [4, 4])
        #expect(book.nextSpreadStart(after: 3, pageCount: 8) == book.nextSpreadStart(after: 2, pageCount: 8))
        #expect(book.previousSpreadStart(before: 3) == book.previousSpreadStart(before: 2))
        #expect(book.nextSpreadStart(after: 7, pageCount: 8) == nil)
        #expect(book.previousSpreadStart(before: 1) == nil)
    }

    @Test("字體大小 steps in whole points and stops at the ends of its range")
    func fontSizeSteps() {
        #expect(ReaderFontSizeSetting.stepped(18, by: 1) == 19)
        #expect(ReaderFontSizeSetting.stepped(18.4, by: -1) == 17)
        #expect(ReaderFontSizeSetting.stepped(60, by: 1) == 60)
        #expect(ReaderFontSizeSetting.stepped(10, by: -1) == 10)
    }

    @Test("雙頁 takes each app's own default only until the reader sets it")
    func spreadModeDefault() {
        let defaults = UserDefaults.standard
        let kept = defaults.object(forKey: ReaderSpreadMode.defaultsKey)
        defer { defaults.set(kept, forKey: ReaderSpreadMode.defaultsKey) }

        defaults.removeObject(forKey: ReaderSpreadMode.defaultsKey)
        #expect(ReaderSpreadMode.stored(default: .doublePage) == .doublePage)
        #expect(ReaderSpreadMode.stored(default: .singlePage) == .singlePage)
        ReaderSpreadMode.singlePage.persist()
        #expect(ReaderSpreadMode.stored(default: .doublePage) == .singlePage)
    }

    @Test("a mode set against the device stays until the device comes round to it")
    func modeFollowsTheDevice() {
        var mode = ReaderMode(isDark: false, followsDevice: true)
        mode.align(deviceIsDark: true)
        #expect(mode == ReaderMode(isDark: true, followsDevice: true))

        mode.set(dark: false, deviceIsDark: true)
        #expect(mode == ReaderMode(isDark: false, followsDevice: false))
        mode.align(deviceIsDark: true)
        #expect(!mode.isDark)

        mode.align(deviceIsDark: false)
        #expect(mode.followsDevice)
        mode.align(deviceIsDark: true)
        #expect(mode.isDark)
    }

    @Test("the footer says the page's number in its chapter and the place in the book")
    func footerTexts() {
        let layout = ReaderBarLayout(fields: [
            ReaderBarField(kind: .chapterPage, slot: .footerCenter),
            ReaderBarField(kind: .totalProgressText, slot: .footerCenter),
        ])
        let model = ReaderBarModelResolver.model(
            for: .footer, layout: layout,
            content: ReaderOverlayContentSnapshot(
                bookTitle: "", chapterTitle: "", chapterPage: 3, chapterPageCount: 14, pageScope: .chapterBody,
                totalProgress: 0.099, now: Date(timeIntervalSince1970: 0), batteryLevel: nil, isCharging: false,
                readingDuration: 0, estimatedRemainingTime: nil),
            readerTextColor: ReaderTheme.sepia.builtInTextColor, horizontalPadding: 40,
            userInterfaceStyle: .light, bodyFontPostScriptName: nil)
        let texts = model.slots.flatMap { $0 }.map { field in
            if case .text(let text, _) = field { text } else { "" }
        }
        // Written as the simulator's region writes a percentage.
        let percentage = 0.099.formatted(.percent.precision(.fractionLength(0...1)))
        #expect(texts == ["3/14", percentage])
        #expect(model.accessibilityValue.contains("3/14"))
        #expect(model.accessibilityValue.contains(percentage))
    }
}
