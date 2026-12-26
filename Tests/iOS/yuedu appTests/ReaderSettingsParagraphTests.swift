import Foundation
import Testing
@testable import yuedu_app

/// What 閱讀設定's preview shows of the open book: the first paragraph of the page being read.
@Suite("Reading settings preview paragraph")
struct ReaderSettingsParagraphTests {
    private static let paragraphs = ["第一章", "＊＊＊", "　　清晨的霧還沒散去。", "他推開門，走進院子裡。", "院子裡沒有人。"]
    private static let text = paragraphs.joined()
    private static let ranges: [NSRange] = {
        var location = 0
        return paragraphs.map { paragraph in
            defer { location += paragraph.utf16.count }
            return NSRange(location: location, length: paragraph.utf16.count)
        }
    }()

    private static func words(from start: Int, to end: Int?) -> String? {
        ReaderSettingsParagraph.first(on: ReaderPageBookmarkRange(spineIndex: 2, startOffset: start, endOffset: end),
                                      of: text, paragraphs: ranges, title: "第一章")?.words(in: text)
    }

    @Test("a chapter's first page skips its title and a row of marks")
    func firstPage() {
        #expect(Self.words(from: 0, to: nil) == "清晨的霧還沒散去。")
    }

    @Test("a page starting inside a paragraph shows the first that starts on it")
    func pageStartingMidParagraph() {
        #expect(Self.words(from: Self.ranges[2].location + 4, to: nil) == "他推開門，走進院子裡。")
    }

    @Test("a page inside one long paragraph shows it from the page's top")
    func pageWithinOneParagraph() {
        let start = Self.ranges[3].location + 5
        #expect(Self.words(from: start, to: start + 3) == "走進院子裡。")
    }

    @Test("a page of no words shows none")
    func pageWithoutWords() {
        #expect(Self.words(from: Self.ranges[1].location, to: NSMaxRange(Self.ranges[1])) == nil)
        #expect(Self.words(from: Self.text.utf16.count, to: nil) == nil)
    }

    @Test("繁簡 switched while the settings are open changes the words, not the paragraph")
    func followsConversion() throws {
        let paragraph = try #require(ReaderSettingsParagraph.first(
            on: ReaderPageBookmarkRange(spineIndex: 0, startOffset: 0), of: Self.text, paragraphs: Self.ranges, title: "第一章"))
        #expect(paragraph.words(in: Self.text.converted(to: .toSimplified)) == "清晨的雾还没散去。")
        #expect(paragraph.words(in: "短") == nil)
    }
}
