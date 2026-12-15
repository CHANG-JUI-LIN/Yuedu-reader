import Testing
import YueduCoreText
@testable import yuedu_app

/// Reading progress by chapter size, which every engine reads from `BookContentUnits`: the
/// iOS legacy engine and the Mac's engine behind the browser engine must give a place the
/// same percentage.
@Suite("Book progress by chapter size")
struct BookContentUnitsTests {
    @Test("a scanned book counts by its content-unit map")
    func scannedBookCountsByTheMap() throws {
        let units = BookContentUnits(scanned: [100, 300])
        let map = try #require(units.map)
        let metrics = try #require(map.metrics(spineIndex: 1, localCharacterOffset: 50, currentChapterCharacterCount: 100))
        let progress = units.progress(spineIndex: 1, charOffset: 50, chapterCount: 2, characterCount: 100)
        #expect(progress == Double(metrics.currentUnitOffset) / Double(metrics.totalUnitCount))
        #expect(abs(progress - 0.625) < 0.0001)
    }

    @Test("sizes known for only some chapters count by bytes")
    func partlyScannedBookCountsByBytes() {
        var units = BookContentUnits.unscanned(chapterCount: 3)
        units.setSize(100, at: 0, rebuildsMap: false)
        units.setSize(300, at: 1, rebuildsMap: false)
        #expect(units.map == nil)
        let progress = units.progress(spineIndex: 1, charOffset: 50, chapterCount: 3, characterCount: 100)
        #expect(abs(progress - 0.625) < 0.0001)
    }

    @Test("before any size is known, progress counts by chapter, clamped to the book")
    func unscannedBookCountsByChapter() {
        let units = BookContentUnits()
        #expect(units.progress(spineIndex: 2, charOffset: 0, chapterCount: 4, characterCount: nil) == 0.5)
        #expect(abs(units.progress(spineIndex: 999, charOffset: 0, chapterCount: 100, characterCount: nil) - 0.99) < 0.0001)
    }

    @Test("a progress falls on a place by bytes, or on a chapter's start before any size is known")
    func progressFallsOnAPlace() {
        let scanned = BookContentUnits(scanned: [100, 300])
        let place = scanned.place(forProgress: 0.625, chapterCount: 2, characterCount: { _ in nil })
        #expect(place.spineIndex == 1 && place.charOffset == 150)
        let unscanned = BookContentUnits()
        let start = unscanned.place(forProgress: 0.5, chapterCount: 5, characterCount: { _ in nil })
        #expect(start.spineIndex == 2 && start.charOffset == 0)
        let empty = unscanned.place(forProgress: 0.5, chapterCount: 0, characterCount: { _ in nil })
        #expect(empty.spineIndex == 0 && empty.charOffset == 0)
    }
}
