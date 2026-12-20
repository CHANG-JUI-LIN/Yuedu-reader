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

    /// The class of a title set from a 進階樣式 template (`ChapterTitleArt.template`): the
    /// template's own HTML, its 1em the title's 大小, as the legacy engine set it.
    static let templateClass = "yd-chapter-title-template"
    /// The class of a title drawn from a design of layers (`ChapterTitleArt.design`): its text
    /// stays the chapter's and shows nothing, and the design is the picture of `artClass` it
    /// starts with.
    static let designedClass = "yd-chapter-title-designed"
    static let artClass = "yd-chapter-title-art"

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
    /// 進階樣式 (`ChapterTitleArt`), whichever the chapter's text stage wrote:
    /// - a template: 上距 and 下距 as above, its 1em 大小, no 段首縮排, and between its own blocks
    ///   only the template's margins, as the legacy engine set one with no 段距. The text stage
    ///   puts the template in a block of its own inside the title, so 段距 always falls on a
    ///   block inside it, which takes it back, whether the template is lines of text or blocks;
    ///   the title's own 下距 then collapses with that margin.
    /// - a design: the picture first, on a block of its own; the title's text at no size and no
    ///   line height, drawn in no colour, so the title takes the picture's room and nothing more.
    static func readerTitleCSS(for settings: ReaderRenderSettings) -> String {
        let style = settings.chapterTitleStyle
        let title = "h1.\(titleClass)"
        let template = "div.\(templateClass)"
        guard style.visible else { return "\(title), \(template) { display: none !important; }" }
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
        rules.append("\(template) " + block([
            "display: block",
            "font-size: \(ReaderStyleSheet.number(style.size))px",
            "text-indent: 0",
            "margin-block-start: \(ReaderStyleSheet.number(style.topSpacing))px",
            "margin-block-end: \(ReaderStyleSheet.number(style.bottomSpacing))px",
            "margin-inline: 0",
            "padding: 0",
        ]))
        // Not important: a margin the template sets on its own element stands.
        rules.append("\(template) * { margin-block-end: \(ReaderStyleSheet.number(-paragraphSpacing))px; }")
        let designed = "\(title).\(designedClass)"
        rules.append("\(designed) " + block(["font-size: 1px", "line-height: 0", "color: rgba(0, 0, 0, 0)"]))
        rules.append("\(designed) .\(numberClass) " + block(["display: inline", "font-size: 1px", "margin: 0"]))
        rules.append("\(designed) img.\(artClass) " + block(["display: block", "margin: 0"]))
        return rules.joined(separator: "\n")
    }

    private static func block(_ declarations: [String]) -> String {
        "{ " + declarations.map { $0 + " !important;" }.joined(separator: " ") + " }"
    }
}
