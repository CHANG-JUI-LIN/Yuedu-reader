import Foundation

/// 章節標題樣式 for the EPUB engine that cascades CSS, where a book's `<h1>` is its chapter title.
///
/// - 顯示標題 off hides every `<h1>`, whatever the book says. Its text leaves the chapter's
///   text as the legacy engine's did, so it is neither read aloud nor found by search.
/// - Size, 上距, 下距 and a title font the user picked (跟隨閱讀字體 off) put the reader's title
///   over the book's only while 套用書本間距 is off; with it on, the publisher's heading design
///   stands. The legacy engine applied size and spacing to every EPUB `<h1>` either way
///   (`NodeAttributedStringRenderer`, heading case); tying them to the switch was decided on
///   2026-12-19.
enum ReaderChapterTitleStyleSheet {
    /// The family the sheet names for a title font the user picked; the configuration's font
    /// resolver answers it with that font (`BrowserLayoutConfigInputs`). Lowercase, as the `font`
    /// shorthand reads families.
    static let fontFamily = "yd-chapter-title"

    /// The family the reader's own titles name for their number line (拆分標題); the font
    /// resolver answers it with the number's font.
    static let numberFontFamily = "yd-chapter-title-number"

    /// The class of the title a chapter's text stage writes into a chapter whose title the
    /// reader sets (`OnlineChapterHTML`).
    static let titleClass = "yd-chapter-title"
    /// The classes of that title's number (第1章), what stands between number and name, and
    /// its name, when it has both (`ChapterTitleSplitter`).
    static let numberClass = "yd-title-number"
    static let separatorClass = "yd-title-separator"
    static let nameClass = "yd-title-name"

    /// Nil while the book's titles are left alone.
    static func css(for settings: ReaderRenderSettings) -> String? {
        let style = settings.chapterTitleStyle
        guard style.visible else { return "h1 { display: none !important; }" }
        guard !settings.usesBookSpacing else { return nil }
        var declarations = [
            "font-size: \(ReaderStyleSheet.number(style.size))px",
            "margin-block-start: \(ReaderStyleSheet.number(style.topSpacing))px",
            "margin-block-end: \(ReaderStyleSheet.number(style.bottomSpacing))px",
        ]
        if style.nameFontName() != nil {
            declarations.append("font-family: \"\(fontFamily)\"")
            declarations.append("font-weight: \(style.weight.cssWeight)")
        }
        return "h1 { " + declarations.map { $0 + " !important;" }.joined(separator: " ") + " }"
    }

    /// 章節標題樣式 for a chapter whose title the reader writes itself (`titleClass`), as the
    /// legacy engine drew an online or TXT chapter's title (`ChapterTitleAttributedBuilder`):
    /// always, whatever 套用書本間距 says, since such a chapter never had a title of its own.
    ///
    /// - The title's font at exactly 字重, in the picked font or the reader's (`fontFamily`).
    /// - 上距 before it; 下距 between it and the text, which the engine's 段距 after every block
    ///   would otherwise add to, so the margin takes it back.
    /// - The font's own line height, not 行距, and no 段首縮排.
    /// - 拆分標題: the number on a line of its own at 數字大小, size × 0.1 above the name, in its
    ///   own font (`numberFontFamily`); what stood between the two is not shown.
    ///
    /// 進階樣式 (a designed title) is not drawn here: the title stays plain until the host draws
    /// designs for this engine.
    static func readerTitleCSS(for settings: ReaderRenderSettings) -> String {
        let style = settings.chapterTitleStyle
        let title = "h1.\(titleClass)"
        guard style.visible else { return "\(title) { display: none !important; }" }
        let paragraphSpacing = max(0, settings.paragraphSpacing)
        let alignment = switch style.alignment {
        case .left: "start"
        case .center: "center"
        case .right: "end"
        }
        var rules = [
            "\(title) " + block([
                "display: block",
                "font-family: \"\(fontFamily)\"",
                "font-size: \(ReaderStyleSheet.number(style.size))px",
                "font-weight: \(style.weight.cssWeight)",
                "font-style: normal",
                "line-height: normal",
                "text-align: \(alignment)",
                "text-indent: 0",
                "margin-block-start: \(ReaderStyleSheet.number(style.topSpacing))px",
                "margin-block-end: \(ReaderStyleSheet.number(style.bottomSpacing - paragraphSpacing))px",
                "margin-inline: 0",
                "padding: 0",
            ]),
        ]
        if style.splitEnabled {
            rules.append("\(title) .\(numberClass) " + block([
                "display: block",
                "font-family: \"\(numberFontFamily)\"",
                "font-size: \(ReaderStyleSheet.number(max(1, style.size * style.numberRelativeSize)))px",
                "margin-block-end: \(ReaderStyleSheet.number(style.size * 0.1 - paragraphSpacing))px",
            ]))
            rules.append("\(title) .\(separatorClass) " + block(["display: none"]))
        }
        return rules.joined(separator: "\n")
    }

    private static func block(_ declarations: [String]) -> String {
        "{ " + declarations.map { $0 + " !important;" }.joined(separator: " ") + " }"
    }
}
