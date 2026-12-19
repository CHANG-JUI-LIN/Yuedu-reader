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
}
