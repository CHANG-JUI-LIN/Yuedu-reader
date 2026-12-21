import YueduCoreText
import Foundation
import UIKit

struct MarkdownAttributedStringBuilder: AttributedStringBuilding {
    /// The book's sections: its chapters, for the browser engine too (`MarkdownBrowserLayoutResourceAdapter`).
    let sections: [MarkdownSection]
    private let replaceRules: [ReplaceRule]
    /// The column this book is laid out in, told by the engine (`RenderSizeAware…`): the
    /// renderer sizes everything that is not text against it.
    private let renderSize = BuilderRenderSize()

    /// Replace rules are not applied to `markdown` here: they run on each block's text inside
    /// `MarkdownRenderableNodeConverter`, so the syntax that delimits blocks is never their
    /// input. Run over the source, the preset 清除全形空格開頭 (`^[\u3000\s]+`, line-anchored)
    /// deleted every blank line and joined each section into a single paragraph.
    init(
        markdown: String,
        fallbackTitle: String,
        replaceRules: [ReplaceRule] = ReplaceRuleStore.rules(for: "")
    ) {
        self.sections = MarkdownSectionParser.sections(from: markdown, fallbackTitle: fallbackTitle)
        self.replaceRules = replaceRules
    }

    var chapterCount: Int { sections.count }

    var unifiedChapters: [UnifiedChapter] {
        MarkdownRenderableNodeConverter.unifiedChapters(sections, rules: replaceRules)
    }

    func chapterTitle(at index: Int) -> String {
        guard sections.indices.contains(index) else { return "" }
        return sections[index].title
    }

    func chapterSourceHref(at index: Int) -> String? {
        guard sections.indices.contains(index) else { return nil }
        return String(index)
    }

    func chapterDataSize(at index: Int) async -> Int {
        guard sections.indices.contains(index) else { return 0 }
        let section = sections[index]
        return section.body.lengthOfBytes(using: .utf8)
    }

    func chapterIndex(for href: String) -> Int? {
        guard let index = Int(href), sections.indices.contains(index) else { return nil }
        return index
    }

    /// Through the node converter rather than the raw body, so `**` and `#` do not end up in
    /// the retrieval index as if they were words.
    var appliesReplaceRules: Bool { true }

    func localChapterText(at index: Int, applyingReplaceRules: Bool) async -> AILocalChapterText {
        .extracted(plainText(at: index, rules: applyingReplaceRules ? replaceRules : []))
    }

    func chapterPlainText(at index: Int) async -> String? {
        plainText(at: index, rules: replaceRules)
    }

    private func plainText(at index: Int, rules: [ReplaceRule]) -> String? {
        guard sections.indices.contains(index) else { return nil }
        let nodes = MarkdownRenderableNodeConverter.convertBody(sections[index].body, rules: rules)
        let text = MarkdownRenderableNodeConverter.plainParagraphs(from: nodes)
            .joined(separator: "\n")
        return text.isEmpty ? nil : text
    }

    func buildChapter(
        at index: Int,
        settings: ReaderRenderSettings,
        themeTextColor: UIColor,
        themeBackgroundColor: UIColor
    ) async throws -> AttributedChapterBuildResult {
        _ = themeBackgroundColor
        guard sections.indices.contains(index) else {
            throw AttributedStringBuildingError.chapterOutOfRange(index)
        }

        let nodes = MarkdownRenderableNodeConverter.convert(section: sections[index], rules: replaceRules)
        let size = renderSize.value
        let renderer = NodeAttributedStringRenderer(
            config: NodeAttributedStringRenderer.Config(
                from: settings,
                textColor: themeTextColor,
                renderWidth: max(0, size.width - settings.contentInsets.left - settings.contentInsets.right),
                // The page's text area: what a picture has to fit (`resolvedImageMetrics`).
                renderHeight: max(1, size.height - settings.contentInsets.top - settings.contentInsets.bottom)
            )
        )

        return AttributedChapterBuildResult(
            attributedString: await renderer.render(nodes),
            imagePage: nil,
            pageBackgroundImage: nil,
            anchorOffsets: [:]
        )
    }
}

extension MarkdownAttributedStringBuilder: RenderSizeAwareAttributedStringBuilding {
    // Declared in an extension so the main-actor protocol does not make the whole builder
    // main-actor: chapters are built off it.
    nonisolated func updateRenderSize(_ size: CGSize) {
        renderSize.value = size
    }
}
