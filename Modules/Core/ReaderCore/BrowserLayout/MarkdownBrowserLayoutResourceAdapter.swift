import Foundation
import YueduCoreText
#if canImport(UIKit)
import UIKit
#endif

/// A Markdown book's sections for the browser engine (PLAN 4-1): each section's HTML
/// (`MarkdownChapterHTML`) with the reader's replace rules and 繁簡 written into its text, and
/// the legacy builder's look as its stylesheet. Its chapters are the reader's own
/// (`preparesChapterText`): the engine converts nothing again and sets the reader's defaults
/// under the stylesheet.
@MainActor
final class MarkdownBrowserLayoutResourceAdapter: BrowserLayoutResourceProviding, LegacyTextRebuilding {
    /// The settings the chapters are laid out with now: 繁簡 and 章節標題樣式 come from them.
    var settings: () -> ReaderRenderSettings? = { nil }

    private let sections: [MarkdownSection]
    private let rules: @Sendable () -> [ReplaceRule]
    /// The HTML of the chapters the engine read last, and the rules each was written with; at
    /// most `OnlineBrowserLayoutResourceAdapter.preparedCapacity` of them, as an online book keeps.
    private var prepared: [Int: Prepared] = [:]
    private var preparedOrder: [Int] = []
    /// How many times each chapter's HTML was written, for tests.
    private(set) var testPreparationCounts: [Int: Int] = [:]

    private struct Prepared {
        let conversion: TextConversion
        let rules: [ReplaceRule]
        let html: String
    }

    enum Failure: Error, Equatable {
        case chapterOutOfRange(Int)
    }

    init(sections: [MarkdownSection], rules: @escaping @Sendable () -> [ReplaceRule] = { ReplaceRuleStore.rules(for: "") }) {
        self.sections = sections
        self.rules = rules
    }

    var preparesChapterText: Bool { true }
    var chapterCount: Int { sections.count }
    var progressBasis: BookReadingProgress.Basis { .chapterSizes }
    /// The section's Markdown body in UTF-8 bytes.
    func chapterDataSize(at index: Int) async -> Int {
        sections.indices.contains(index) ? sections[index].body.lengthOfBytes(using: .utf8) : 0
    }

    func chapterTitle(at index: Int) -> String {
        sections.indices.contains(index) ? sections[index].title : ""
    }

    /// The legacy builder's href, so a link or a place recorded by href finds the same chapter.
    func chapterSourceHref(at index: Int) -> String? {
        sections.indices.contains(index) ? String(index) : nil
    }

    func chapterHTML(at index: Int) async throws -> String {
        guard sections.indices.contains(index) else { throw Failure.chapterOutOfRange(index) }
        let conversion = settings()?.textConversion ?? .original
        let rules = self.rules()
        if let cached = prepared[index], cached.conversion == conversion,
           cached.rules.map(ReplaceRuleKey.init) == rules.map(ReplaceRuleKey.init) {
            remember(index)
            return cached.html
        }
        let html = await Self.write(sections[index], rules: rules, conversion: conversion, spine: index)
        testPreparationCounts[index, default: 0] += 1
        prepared[index] = Prepared(conversion: conversion, rules: rules, html: html)
        remember(index)
        return html
    }

    private func remember(_ index: Int) {
        preparedOrder.removeAll { $0 == index }
        preparedOrder.append(index)
        while preparedOrder.count > OnlineBrowserLayoutResourceAdapter.preparedCapacity {
            prepared[preparedOrder.removeFirst()] = nil
        }
    }

    /// Off the main actor: a file without a heading is one section, and the rules run over each
    /// of its blocks.
    @concurrent
    private nonisolated static func write(_ section: MarkdownSection, rules: [ReplaceRule], conversion: TextConversion,
                                          spine: Int) async -> String {
        SourcePerfTrace.span("markdown.chapterHTML", "spine=\(spine) bytes=\(section.body.utf8.count) rules=\(rules.count)") {
            MarkdownChapterHTML.html(section: section, rules: rules, conversion: conversion)
        }
    }

    /// The legacy engine's string of chapter `index` (`LegacyMarkdownText`), with the rules its
    /// HTML was last written with, which the engine laid out as `engineText`. Nil when the
    /// chapter was not prepared here.
    func legacyText(forChapter index: Int, engineText: String) throws -> LegacyText? {
        guard let chapter = prepared[index], let settings = settings() else { return nil }
        return try SourcePerfTrace.span("reader.legacyMarkdown.text", "spine=\(index) chars=\(engineText.utf16.count)") {
            try LegacyMarkdownText.rebuilt(section: sections[index], rules: chapter.rules, engineText: engineText,
                                           settings: settings)
        }
    }

    // MARK: - CSS, fonts and pictures

    /// The legacy look, from the settings the chapter is laid out with.
    func cssFrontendInput(forChapter index: Int, html: String) async -> CSSFrontendInput {
        let css = settings().map(MarkdownChapterHTML.stylesheet(for:))
        return .currentCompatibility(html: html, cssTexts: css.map { [$0] } ?? [])
    }

    func prepareFonts(requests: Set<BrowserFontRequest>) async {}
    func fontResolver() -> BrowserFontResolver? { nil }

    /// A section has no pictures: the converter keeps an image's markup as text.
    func prefetchImages(forChapter index: Int, html: String, renderWidth: CGFloat) async -> [String: PlatformImage] { [:] }
    func loadImage(forChapter index: Int, source: String, renderWidth: CGFloat) async -> PlatformImage? { nil }
}
