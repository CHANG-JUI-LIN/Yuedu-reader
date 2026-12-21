import CoreText
import Foundation
import Testing
import UIKit
@testable import yuedu_app

@Suite("Reader translation layout")
struct ReaderTranslationLayoutTests {

    @Test("indentation and attachments are not part of the text a translation is stored under")
    func paragraphKeys() {
        let paragraphs = ReaderTranslationText.paragraphs(in: "\u{3000}\u{3000}他笑了。\n\u{FFFC}\n……\n")
        #expect(paragraphs.map(\.key) == ["他笑了。"])
        #expect(ReaderTranslationText.storageKey("他笑了。") == ReaderTranslationText.storageKey("他笑了。"))
        #expect(ReaderTranslationText.storageKey("他笑了。").count == 32)
    }
}
