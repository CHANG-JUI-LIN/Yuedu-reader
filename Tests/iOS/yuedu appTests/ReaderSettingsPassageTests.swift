import Foundation
import Testing
@testable import yuedu_app

/// What 閱讀設定's preview shows of the open book: the page being read from its first paragraph
/// on, and where it may begin instead when that does not fill the panel.
@Suite("Reading settings preview passage")
struct ReaderSettingsPassageTests {
    private static let paragraphs = ["第一章", "＊＊＊", "　　清晨的霧還沒散去。", "他推開門，走進院子裡。", "＊＊＊", "院子裡沒有人。"]
    private static let text = paragraphs.joined()
    private static let ranges = ranges(of: paragraphs)

    private static func ranges(of paragraphs: [String]) -> [NSRange] {
        var location = 0
        return paragraphs.map { paragraph in
            defer { location += paragraph.utf16.count }
            return NSRange(location: location, length: paragraph.utf16.count)
        }
    }

    private static func words(from start: Int, to end: Int?) -> [String]? {
        ReaderSettingsPassage.starting(on: ReaderPageBookmarkRange(spineIndex: 2, startOffset: start, endOffset: end),
                                       of: text, paragraphs: ranges, title: "第一章")?.words(in: text)
    }

    @Test("a chapter's first page skips its title and rows of marks, and goes on past the page")
    func firstPage() {
        #expect(Self.words(from: 0, to: Self.ranges[3].location)
            == ["清晨的霧還沒散去。\n他推開門，走進院子裡。\n院子裡沒有人。"])
    }

    @Test("a page starting inside a paragraph shows from the first that starts on it")
    func pageStartingMidParagraph() {
        #expect(Self.words(from: Self.ranges[2].location + 4, to: nil)?.first == "他推開門，走進院子裡。\n院子裡沒有人。")
    }

    @Test("a page inside one long paragraph shows from the page's top, then from the paragraph's")
    func pageWithinOneParagraph() {
        let start = Self.ranges[3].location + 5
        #expect(Self.words(from: start, to: start + 3) == [
            "走進院子裡。\n院子裡沒有人。",
            "他推開門，走進院子裡。\n院子裡沒有人。",
            "清晨的霧還沒散去。\n他推開門，走進院子裡。\n院子裡沒有人。",
        ])
    }

    @Test("a chapter's last page may begin further back, a paragraph at a time")
    func lastPage() {
        #expect(Self.words(from: Self.ranges[5].location, to: nil) == [
            "院子裡沒有人。",
            "他推開門，走進院子裡。\n院子裡沒有人。",
            "清晨的霧還沒散去。\n他推開門，走進院子裡。\n院子裡沒有人。",
        ])
    }

    @Test("a long chapter is cut off at the most the panel lays out, and begins on the page")
    func longChapter() throws {
        let paragraphs = Array(repeating: String(repeating: "國", count: 500), count: 6)
        let text = paragraphs.joined()
        let words = try #require(ReaderSettingsPassage.starting(
            on: ReaderPageBookmarkRange(spineIndex: 0, startOffset: 500), of: text,
            paragraphs: Self.ranges(of: paragraphs), title: "")?.words(in: text))
        #expect(words.map { $0.split(separator: "\n").map(\.count) } == [[500, 500, 200]])
    }

    @Test("a page of no words shows none")
    func pageWithoutWords() {
        #expect(Self.words(from: Self.ranges[1].location, to: NSMaxRange(Self.ranges[1])) == nil)
        #expect(Self.words(from: Self.text.utf16.count, to: nil) == nil)
    }

    @Test("繁簡 switched while the settings are open changes the words, not the paragraphs")
    func followsConversion() throws {
        let passage = try #require(ReaderSettingsPassage.starting(
            on: ReaderPageBookmarkRange(spineIndex: 0, startOffset: 0), of: Self.text, paragraphs: Self.ranges, title: "第一章"))
        #expect(passage.words(in: Self.text.converted(to: .toSimplified))?.first
            == "清晨的雾还没散去。\n他推开门，走进院子里。\n院子里没有人。")
        #expect(passage.words(in: "短") == nil)
    }
}
