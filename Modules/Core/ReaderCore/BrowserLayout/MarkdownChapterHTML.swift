import Foundation

/// A Markdown section as the browser engine reads it (PLAN 4-1): the blocks
/// `MarkdownRenderableNodeConverter` makes of it, the replace rules run over each block's text,
/// written as HTML, then 繁簡, in the order the legacy builder had them (it converted its rendered
/// string). The engine's text is what a position, a bookmark or a highlight counts in, and
/// `LegacyMarkdownText` lines the legacy string up with it from the same blocks.
///
/// The look is the legacy builder's (`stylesheet`); text is escaped, so markup the converter
/// leaves in a block's text shows as the legacy builder showed it, as text.
enum MarkdownChapterHTML {
    /// The class of the section's title.
    static let titleClass = "yd-md-title"

    /// The HTML of `section`: its title, a heading of its own level, then its blocks.
    nonisolated static func html(section: MarkdownSection, rules: [ReplaceRule], conversion: TextConversion) -> String {
        var html = "<!DOCTYPE html><html><head><meta charset=\"utf-8\"></head><body>"
        let title = section.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !title.isEmpty {
            // The title is not rule input, as in the legacy builder: it stays the one the table
            // of contents lists.
            let level = max(1, min(section.headingLevel ?? 1, 6))
            html += "<h\(level) class=\"\(titleClass)\">\(text(section.title, conversion))</h\(level)>"
        }
        var openList: String?
        for node in MarkdownRenderableNodeConverter.convertBody(section.body, rules: rules) {
            if case .listItem(let children, let bullet) = node {
                // The converter gives each item its own marker: `•`, or the number the source
                // wrote. `value` keeps that number on every item, wherever a list restarts.
                let number = bullet.hasSuffix(".") ? Int(bullet.dropLast()) : nil
                let list = number == nil ? "ul" : "ol"
                if openList != list {
                    if let openList { html += "</\(openList)>" }
                    html += "<\(list)>"
                    openList = list
                }
                html += (number.map { "<li value=\"\($0)\">" } ?? "<li>") + inline(children, conversion) + "</li>"
                continue
            }
            if let list = openList {
                html += "</\(list)>"
                openList = nil
            }
            html += block(node, conversion)
        }
        if let openList { html += "</\(openList)>" }
        return html + "</body></html>"
    }

    private static func block(_ node: RenderableNode, _ conversion: TextConversion) -> String {
        switch node {
        case .paragraph(let children, _):
            return "<p>\(inline(children, conversion))</p>"
        case .heading(let children, let level, _):
            let level = max(1, min(level, 6))
            return "<h\(level)>\(inline(children, conversion))</h\(level)>"
        case .blockquote(let children):
            return "<blockquote>" + children.map { block($0, conversion) }.joined() + "</blockquote>"
        case .block(_, let children, _):
            // A fenced code block, its lines as the source wrote them.
            return "<pre>\(inline(children, conversion))</pre>"
        case .horizontalRule:
            return "<hr>"
        default:
            return "<p>\(inline([node], conversion))</p>"
        }
    }

    private static func inline(_ nodes: [RenderableNode], _ conversion: TextConversion) -> String {
        nodes.map { node in
            switch node {
            case .text(let value):
                return text(value, conversion)
            case .inline(let tag, let children, _):
                let tag = tag == "strong" ? "strong" : "em"
                return "<\(tag)>\(inline(children, conversion))</\(tag)>"
            case .anchor(let href, let children):
                return "<a href=\"\(ReaderHTMLUtilities.escapeHTML(href))\">\(inline(children, conversion))</a>"
            default:
                return ""
            }
        }.joined()
    }

    private static func text(_ value: String, _ conversion: TextConversion) -> String {
        ReaderHTMLUtilities.escapeHTML(value.converted(to: conversion))
    }

    // MARK: - The look

    /// The legacy builder's look (`NodeAttributedStringRenderer` with its book spacing always
    /// honoured), as an author sheet over the reader's defaults for a chapter of its own
    /// (`ReaderStyleSheet.defaultsCSS`):
    /// - no 段首縮排 anywhere: the legacy paragraph style has none;
    /// - a level-1 title in 章節標題樣式's size, font (at its 字重) and spacing, hidden with 顯示標題 off,
    ///   always centred; a level-2 or 3 title in the heading scale, bold, centred, 24 pt above the
    ///   text; a heading in the body in the heading scale, bold, 段距 × 0.6 below it;
    /// - a quote 20 pt in, in italics; a code block 12 pt in, in the reading font, its lines and
    ///   spaces kept and wrapped;
    /// - a list without the space above and below it, each item's marker in the margin.
    /// The engine adds 段距 after every block, which each margin below it takes back.
    static func stylesheet(for settings: ReaderRenderSettings) -> String {
        let style = settings.chapterTitleStyle
        let spacing = max(0, settings.paragraphSpacing)
        func px(_ value: CGFloat) -> String { ReaderStyleSheet.number(value) + "px" }
        var title = [
            "font-size: \(px(style.size))",
            "text-align: center",
            "margin-block-start: \(px(style.topSpacing))",
            "margin-block-end: \(px(style.bottomSpacing - spacing))",
        ]
        if style.nameFontName() != nil {
            // The picked font at exactly 字重; in the reading font the title is bold, as every
            // heading the legacy renderer set without a title font.
            title.append("font-family: \"\(ReaderChapterTitleStyleSheet.fontFamily)\"")
            title.append("font-weight: \(style.weight.cssWeight)")
        }
        if !style.visible { title.append("display: none") }
        let scale: [(level: Int, em: String)] = [(1, "2"), (2, "1.5"), (3, "1.25"), (4, "1.1"), (5, "1"), (6, "0.9")]
        var rules = [
            "body { text-indent: 0; }",
            scale.map { "h\($0.level) { font-size: \($0.em)em; }" }.joined(separator: " "),
            "h1, h2, h3, h4, h5, h6 { font-weight: bold; margin-block-start: 0; margin-block-end: \(px(spacing * 0.6 - spacing)); }",
            "h2.\(titleClass), h3.\(titleClass) { text-align: center; margin-block-end: \(px(24 - spacing)); }",
            "h1.\(titleClass) { " + title.map { $0 + ";" }.joined(separator: " ") + " }",
            "blockquote { margin-block: 0; margin-inline: 20px 0; font-style: italic; }",
            "pre { font-family: inherit; font-size: 1em; white-space: pre-wrap; margin-block: 0; margin-inline: 12px 0; }",
            "ul, ol { margin-block: 0; }",
        ]
        if !style.visible {
            // A body heading of level 1 is the chapter title to the legacy renderer too.
            rules.append("h1 { display: none; }")
        }
        return rules.joined(separator: "\n")
    }
}
