import Foundation
import YueduCoreText
#if canImport(UIKit)
import UIKit
#endif

/// A TXT book's chapters for the browser engine (PLAN 4-2): each chapter's HTML
/// (`TXTChapterHTML`) with the reader's title, 繁簡 and replace rules written in. Its chapters
/// are the reader's own (`preparesChapterText`): the engine converts nothing again and sets the
/// reader's defaults under the stylesheet, as for an online chapter. A title's 進階樣式 design
/// is the one picture a chapter has (`BrowserAddedPicture.chapterTitle`).
@MainActor
final class TXTBrowserLayoutResourceAdapter: BrowserLayoutResourceProviding, LegacyTextRebuilding {
    /// The settings the chapters are laid out with now: 繁簡 and 章節標題樣式 come from them.
    var settings: () -> ReaderRenderSettings? = { nil }

    let chapters: TXTBookChapters
    private let rules: @Sendable () -> [ReplaceRule]
    /// The chapters the engine read last; at most `OnlineBrowserLayoutResourceAdapter.preparedCapacity`,
    /// as an online book keeps.
    private var prepared: [Int: Prepared] = [:]
    private var preparedOrder: [Int] = []
    /// How many times each chapter's HTML was written, for tests.
    private(set) var testPreparationCounts: [Int: Int] = [:]

    private struct Prepared {
        let inputs: Inputs
        let titleHTML: String
        let paragraphs: [[RenderableNode]]
        let html: String
    }

    /// What a prepared chapter depends on: a change to any of them writes it again.
    private struct Inputs: Equatable {
        let conversion: TextConversion
        let rules: [ReplaceRuleKey]
        let titleArt: ChapterTitleArt?
    }

    enum Failure: Error, Equatable {
        case chapterOutOfRange(Int)
    }

    init(chapters: TXTBookChapters, rules: @escaping @Sendable () -> [ReplaceRule] = { ReplaceRuleStore.rules(for: "") }) {
        self.chapters = chapters
        self.rules = rules
    }

    var preparesChapterText: Bool { true }
    var honorsPageBreaks: Bool { true }
    var chapterCount: Int { chapters.count }
    var progressBasis: BookReadingProgress.Basis { .chapterSizes }
    /// The chapter's bytes in the file.
    func chapterDataSize(at index: Int) async -> Int { chapters.dataSize(at: index) }

    func chapterTitle(at index: Int) -> String { chapters.title(at: index) }

    /// The legacy builder's href, so a link or a place recorded by href finds the same chapter.
    func chapterSourceHref(at index: Int) -> String? { chapters.sourceHref(at: index) }

    func chapterHTML(at index: Int) async throws -> String {
        guard (0..<chapters.count).contains(index) else { throw Failure.chapterOutOfRange(index) }
        let current = settings()
        let rules = self.rules()
        let title = try await TXTChapterHTML.title(chapters.title(at: index), settings: current)
        let inputs = Inputs(conversion: current?.textConversion ?? .original, rules: rules.map(ReplaceRuleKey.init),
                            titleArt: title.art)
        if let cached = prepared[index], cached.inputs == inputs, cached.titleHTML == title.html {
            remember(index)
            return cached.html
        }
        let body = try await Self.write(chapters, index: index, conversion: inputs.conversion, rules: rules)
        let html = TXTChapterHTML.html(titleHTML: title.html, paragraphs: body)
        testPreparationCounts[index, default: 0] += 1
        prepared[index] = Prepared(inputs: inputs, titleHTML: title.html, paragraphs: body, html: html)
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

    /// Off the main actor: the file's text is decoded, and the rules run over the chapter's text,
    /// both growing with the chapter (100 KB at most, `TXTChapterParser`).
    @concurrent
    private nonisolated static func write(_ chapters: TXTBookChapters, index: Int, conversion: TextConversion,
                                          rules: [ReplaceRule]) async throws -> [[RenderableNode]] {
        try SourcePerfTrace.span("txt.chapterHTML", "spine=\(index) bytes=\(chapters.dataSize(at: index)) rules=\(rules.count)") {
            guard let text = chapters.text(at: index, conversion: conversion, rules: rules) else {
                throw Failure.chapterOutOfRange(index)
            }
            return TXTChapterHTML.paragraphs(of: text)
        }
    }

    /// The legacy engine's string of chapter `index` (`LegacyTXTText`), from what its HTML was
    /// last written from, which the engine laid out as `engineText`. Nil when the chapter was not
    /// prepared here.
    func legacyText(forChapter index: Int, engineText: String) throws -> LegacyText? {
        guard let chapter = prepared[index], let settings = settings() else { return nil }
        return try SourcePerfTrace.span("reader.legacyTXT.text", "spine=\(index) chars=\(engineText.utf16.count)") {
            try LegacyTXTText.rebuilt(titleHTML: chapter.titleHTML, paragraphs: chapter.paragraphs,
                                      engineText: engineText, settings: settings,
                                      titleIsDesigned: chapter.inputs.titleArt == .design)
        }
    }

    /// A title's design is drawn in the theme's colours, and a template's light or dark version
    /// is the page's.
    func drawsInThemeColors(forChapter index: Int) -> Bool {
        prepared[index]?.inputs.titleArt != nil
    }

    // MARK: - CSS, fonts and pictures

    func cssFrontendInput(forChapter index: Int, html: String) async -> CSSFrontendInput {
        .currentCompatibility(html: html, cssTexts: [TXTChapterHTML.stylesheet])
    }

    func fontResolver() -> BrowserFontResolver? { nil }

    func prefetchImages(forChapter index: Int, html: String, renderWidth: CGFloat) async -> [String: PlatformImage] {
        guard prepared[index]?.inputs.titleArt == .design,
              let image = await loadImage(forChapter: index, source: BrowserAddedPicture.chapterTitleName,
                                          renderWidth: renderWidth) else { return [:] }
        return [BrowserAddedPicture.chapterTitleName: image]
    }

    /// The title's design, the one picture a TXT chapter names.
    func loadImage(forChapter index: Int, source: String, renderWidth: CGFloat) async -> PlatformImage? {
        guard source == BrowserAddedPicture.chapterTitleName else {
            AppLogger.render("TXT chapter names a picture it does not have",
                             context: ["spine": "\(index)", "source": String(source.prefix(80))])
            return nil
        }
        guard let settings = settings() else {
            AppLogger.render("TXT chapter title design asked for before the reader's settings are set",
                             context: ["spine": "\(index)"])
            return nil
        }
        let title = chapters.title(at: index).trimmingCharacters(in: .whitespacesAndNewlines)
        return await BrowserAddedPicture.chapterTitle(title).image(settings: settings, renderWidth: renderWidth) { _ in nil }
    }
}
