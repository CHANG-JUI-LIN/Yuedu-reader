import Foundation
import Testing
import UIKit
@testable import yuedu_app

@Suite("CoreText EPUB locator compatibility", .serialized)
struct CoreTextCFIProgressTests {
    @Test func partialCFIRoundTripsStableReadingPosition() {
        let text = Self.longChapterText()
        let charOffset = text.utf16.count / 2
        let cfi = EPUBPartialCFI.make(spineIndex: 4, charOffset: charOffset)
        let locator = ReaderLocator(
            spineHref: "Text/chapter.xhtml",
            chapterIndex: 0,
            pageInChapter: 0,
            totalPagesInChapter: 1,
            globalPage: 0,
            progression: 0,
            generationId: 0,
            partialCFI: cfi
        )

        #expect(locator.cfiReadingPosition() == CoreTextReadingPosition(spineIndex: 4, charOffset: charOffset))
        #expect(locator.cfiReadingPosition(resolvedChapterIndex: 7) == CoreTextReadingPosition(spineIndex: 7, charOffset: charOffset))
    }

    private static func longChapterText() -> String {
        (0..<180).map { index in
            "第\(index)段，這是一段用來測試 EPUB CoreText CFI 進度恢復的正文。版面改變時頁碼會移動，但文字位置應該保持穩定。"
        }.joined(separator: "\n")
    }
}
