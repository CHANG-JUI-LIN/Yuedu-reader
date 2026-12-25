import Foundation

// The chapter text of the formats other than EPUB (`EPUBChapterTextSource`).

/// An online chapter's text from the chapter cache, 替換規則 applied on the way out as on screen.
///
/// `OnlineBookContentProvider` asks with `.cacheOnly`, so this reads downloaded chapters and
/// reports the rest not downloaded: a whole-book gather must never pull a novel over the network
/// behind the reader's back.
@MainActor
final class OnlineChapterTextSource: ChapterTextSource {
    private let provider: any BookContentProvider

    init(provider: any BookContentProvider) {
        self.provider = provider
    }

    var appliesReplaceRules: Bool { true }

    private var replaceRuleScopeURL: String {
        (provider as? OnlineBookContentProvider)?.replaceRuleScopeURL ?? ""
    }

    /// The chapter's text before 替換規則; 匯出 TXT writes it too (`BookTXTExport`).
    nonisolated static func plainText(of payload: ChapterContentPayload) -> String {
        switch payload.body {
        case let .plainText(plain): plain
        case let .html(html): ChapterPlainText.fromHTML(html)
        }
    }

    func localChapterText(at index: Int, applyingReplaceRules: Bool) async -> AILocalChapterText {
        do {
            // OnlineBookContentProvider uses cacheOnly. No AI-specific network loader.
            let payload = try await provider.contentForChapter(index: index)
            let text = await Task.detached(priority: .utility) { Self.plainText(of: payload) }.value
            // The cache holds the source's text; rules apply on the way out, here as on
            // screen, so AI reads what the reader shows.
            let rules = applyingReplaceRules ? ReplaceRuleStore.rules(for: replaceRuleScopeURL) : []
            return .extracted(rules.isEmpty ? text : await ReplaceRuleEngine.applyingOffMain(rules, to: text))
        } catch BookContentProviderError.contentNotCached {
            return .init(text: nil, status: .notDownloaded)
        } catch BookContentProviderError.unsupportedChapterContent {
            return .init(text: nil, status: .unsupported)
        } catch {
            AppLogger.error("AI local chapter extraction failed",
                            context: ["chapter": "\(index)", "error": String(describing: error)])
            return .init(text: nil, status: .extractionFailed)
        }
    }
}

/// A Markdown section's text: its blocks as `MarkdownRenderableNodeConverter` reads them, one
/// per line, so `**` and `#` do not reach a search or the AI's index as words; 替換規則 run over
/// each block's text as on screen (`MarkdownChapterHTML`).
@MainActor
final class MarkdownChapterTextSource: ChapterTextSource {
    private let sections: [MarkdownSection]
    private let rules: () -> [ReplaceRule]

    init(sections: [MarkdownSection], rules: @escaping () -> [ReplaceRule] = { ReplaceRuleStore.rules(for: "") }) {
        self.sections = sections
        self.rules = rules
    }

    var appliesReplaceRules: Bool { true }

    func localChapterText(at index: Int, applyingReplaceRules: Bool) async -> AILocalChapterText {
        guard sections.indices.contains(index) else { return .extracted(nil) }
        let nodes = MarkdownRenderableNodeConverter.convertBody(
            sections[index].body, rules: applyingReplaceRules ? rules() : [])
        let text = MarkdownRenderableNodeConverter.plainParagraphs(from: nodes).joined(separator: "\n")
        return .extracted(text.isEmpty ? nil : text)
    }
}

/// A TXT chapter's text, 青空文庫 markup read as on screen (a note hidden, a ruby's base without
/// its reading); 替換規則 run over the chapter's text as on screen (`TXTBookChapters`).
@MainActor
final class TXTChapterTextSource: ChapterTextSource {
    private let chapters: TXTBookChapters
    private let rules: () -> [ReplaceRule]

    init(chapters: TXTBookChapters, rules: @escaping () -> [ReplaceRule] = { ReplaceRuleStore.rules(for: "") }) {
        self.chapters = chapters
        self.rules = rules
    }

    var appliesReplaceRules: Bool { true }

    func localChapterText(at index: Int, applyingReplaceRules: Bool) async -> AILocalChapterText {
        guard let text = chapters.text(at: index, conversion: .original, rules: applyingReplaceRules ? rules() : []),
              !text.isEmpty else { return .extracted(nil) }
        return .extracted(AozoraMarkupParser.parse(text).plainText)
    }
}
