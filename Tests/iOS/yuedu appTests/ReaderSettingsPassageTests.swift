import Testing
@testable import yuedu_app

/// What 閱讀設定's preview shows of the open book: paragraphs from its middle.
@Suite("Reading settings preview passage")
struct ReaderSettingsPassageTests {
    private static func chapter(_ index: Int) -> String {
        (0..<30).map { "第\(index)章的第\($0)段，" + String(repeating: "霧", count: $0 == 17 ? 20 : 90) }.joined(separator: "\n")
    }

    @Test("the middle chapter's middle, starting at a short paragraph close by")
    func middleOfTheBook() async throws {
        var read: [Int] = []
        let passage = try #require(await ReaderSettingsPassage.find(chapterCount: 9) { read.append($0); return Self.chapter($0) })
        #expect(read == [4])
        #expect(passage.hasPrefix("第4章的第17段，"))
        #expect(passage.contains("\n第4章的第18段，"))
        #expect(passage.count <= ReaderSettingsPassage.maximumLength + 10)
    }

    @Test("a chapter not downloaded or without prose gives way to the nearest one with it")
    func nearestChapterWithProse() async throws {
        let passage = await ReaderSettingsPassage.find(chapterCount: 9) { index in
            switch index {
            case 4: nil
            case 5: "第二部"
            case 3, 7: Self.chapter(index)
            default: nil
            }
        }
        #expect(try #require(passage).hasPrefix("第3章"))
    }

    @Test("a book of short pieces shows the longest; one without text shows none")
    func booksWithoutProse() async {
        #expect(await ReaderSettingsPassage.find(chapterCount: 3) { ["短", "稍微長一點", "中等"][$0] } == "稍微長一點")
        #expect(await ReaderSettingsPassage.find(chapterCount: 3) { _ in " \n＊＊＊\n<img src=\"a.jpg\">" } == nil)
        #expect(await ReaderSettingsPassage.find(chapterCount: 0) { _ in "字" } == nil)
    }

    @Test("every chapter is reached once, outwards from the middle", arguments: [1, 2, 5, 6])
    func order(count: Int) {
        let order = ReaderSettingsPassage.chaptersFromTheMiddle(count)
        #expect(order.first == count / 2)
        #expect(order.sorted() == Array(0..<count))
    }
}
