import Foundation

/// A chapter's text for whole-book work — 全書搜尋, the AI index, 人物卡 — straight from the
/// book's own content, with no layout and no network.
///
/// Whole-book work cannot read the laid-out text: the layout cache holds a few chapters, so a
/// reader 94% of the way through a novel was indexing five chapters of it. Kept apart from the
/// layout engines, so it stays when the legacy engine goes. Every format the browser engine
/// lays out reads it here.
@MainActor
protocol ChapterTextSource: AnyObject {
    /// `applyingReplaceRules: false` is the text before 替換規則, for 全書搜尋's switch. A book
    /// whose text no rule ever touches (EPUB) returns the same either way.
    func localChapterText(at index: Int, applyingReplaceRules: Bool) async -> AILocalChapterText
    /// Whether 替換規則 change this book's text on screen, so a search can offer to skip them.
    var appliesReplaceRules: Bool { get }
}

/// An EPUB chapter's XHTML as plain text, read from the archive.
@MainActor
final class EPUBChapterTextSource: ChapterTextSource {
    private let session: PublicationSession

    init(session: PublicationSession) {
        self.session = session
    }

    var appliesReplaceRules: Bool { false }

    func localChapterText(at index: Int, applyingReplaceRules: Bool) async -> AILocalChapterText {
        // Remote publication reads can issue HTTP requests; local AI coverage must never trigger them.
        guard session.sourceURL.isFileURL else { return .init(text: nil, status: .notDownloaded) }
        do {
            let html = try await session.chapterHTML(at: index)
            let text = await Task.detached(priority: .utility) { ChapterPlainText.fromHTML(html) }.value
            return .extracted(text)
        } catch {
            AppLogger.error("AI local EPUB extraction failed",
                            context: ["chapter": "\(index)", "error": String(describing: error)])
            return .init(text: nil, status: .extractionFailed)
        }
    }
}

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

    func localChapterText(at index: Int, applyingReplaceRules: Bool) async -> AILocalChapterText {
        do {
            // OnlineBookContentProvider uses cacheOnly. No AI-specific network loader.
            let payload = try await provider.contentForChapter(index: index)
            let text: String
            switch payload.body {
            case let .plainText(plain): text = plain
            case let .html(html):
                text = await Task.detached(priority: .utility) { ChapterPlainText.fromHTML(html) }.value
            }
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

/// The text a legacy builder extracts. Goes with the legacy engine (PLAN phase 5).
@MainActor
final class BuilderChapterTextSource: ChapterTextSource {
    private let builder: any AttributedStringBuilding

    init(builder: any AttributedStringBuilding) {
        self.builder = builder
    }

    var appliesReplaceRules: Bool { builder.appliesReplaceRules }

    func localChapterText(at index: Int, applyingReplaceRules: Bool) async -> AILocalChapterText {
        await builder.localChapterText(at: index, applyingReplaceRules: applyingReplaceRules)
    }
}
