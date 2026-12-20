import YueduCoreText
import Foundation
import UIKit

/// An online book for the browser engine (`BrowserLayoutResourceProviding`): the chapters a
/// 來源配置 serves, as the legacy builder reads them (`OnlineProviderAttributedStringBuilder`).
///
/// - A chapter is the provider's cached payload, read afresh each time (a refreshed chapter
///   is new text), made into the HTML the package lays out by `OnlineChapterHTML`: the reader's
///   title, 繁簡 and the replace rules written in, each 段評 an added picture. The engine
///   converts nothing again (`preparesChapterText`).
/// - A picture comes from the book's offline copy first, then the network with the source's
///   headers and `imageDecode`, as the legacy builder loads one; a 段評 picture is drawn
///   (`BrowserAddedPicture`).
/// - A `<video>`/`<audio>` goes out with the source's headers under its own, and an `<iframe>`
///   page with the chapter's address as its `Referer` unless it declares one.
///
/// Wrapped by `BrowserChapterAdditions` for a module's comments, like an EPUB.
@MainActor
final class OnlineBrowserLayoutResourceAdapter: BrowserLayoutResourceProviding, LegacyTextRebuilding {
    /// The settings the chapter is laid out with now: 繁簡, the bubble size, and the size and
    /// colours a 段評 picture or a review card is drawn in.
    var settings: () -> ReaderRenderSettings? = { nil }

    private let provider: any BookContentProvider
    private let chapterSourceHrefs: [String?]
    private let replaceRuleScopeURL: String
    /// The replace rules for a source URL (`ReplaceRuleStore.rules(for:)`).
    private let rules: @Sendable (String) -> [ReplaceRule]
    private let resourceAdapter: UniversalBookResourceAdapter
    private let styleResolver: EPUBStyleResolver
    /// Per-source content-image decryptor (Legado `ruleContent.imageDecode`).
    private let imageDecode: (@Sendable (Data, String) async -> Data?)?
    /// The source's request headers, sent with every remote picture and media request.
    private let imageHeaders: [String: String]
    /// Where offline download put this book's illustrations: read before the network.
    private let imageCache: OnlineImageDiskCache?
    private let imageSession: URLSession

    /// The address each chapter was fetched from, as its payload last said.
    private var payloadSourceHrefs: [Int: String] = [:]
    /// The chapters prepared last, most recent last. The engine reads a chapter's HTML twice
    /// for one layout (admission, then layout), and a chapter's 段評 pictures are looked up by
    /// name after its HTML is read.
    private var prepared: [Int: PreparedChapter] = [:]
    private var preparedOrder: [Int] = []
    private var cssInputs: [Int: CSSFrontendInput] = [:]
    /// How often each chapter's text stage ran.
    private(set) var testPreparationCounts: [Int: Int] = [:]
    /// Enough for the chapters the engine keeps (the one read and two on each side) and the
    /// one it lays out next.
    static let preparedCapacity = 8

    private struct PreparedChapter {
        let inputs: PreparationInputs
        /// The replace rules the HTML was made with (`inputs` keeps what tells them apart).
        let rules: [ReplaceRule]
        let html: String
        /// Every picture an HTML of this chapter has named: names come from what a picture
        /// draws, so one HTML's names stay good while another is being laid out.
        var pictures: [String: BrowserAddedPicture]
    }

    /// What a prepared chapter depends on: a change to any of them prepares it again.
    private struct PreparationInputs: Equatable {
        let payload: ChapterContentPayload
        let conversion: TextConversion
        let rules: [RuleKey]
        let bubbleWidthEm: CGFloat
        let titleArt: ChapterTitleArt?
    }

    private struct RuleKey: Equatable {
        let id: String
        let pattern: String
        let replacement: String
        let isRegex: Bool
        let sortOrder: Int

        init(_ rule: ReplaceRule) {
            id = rule.id
            pattern = rule.pattern
            replacement = rule.replacement
            isRegex = rule.isRegex
            sortOrder = rule.sortOrder
        }
    }

    init(
        provider: any BookContentProvider,
        chapterSourceHrefs: [String?] = [],
        customScheme: String = "reader-online",
        fontRegistrationService: any FontRegistrationServicing = CoreTextFontRegistrationService(),
        imageDecode: (@Sendable (Data, String) async -> Data?)? = nil,
        imageHeaders: [String: String] = [:],
        imageCacheDirectory: URL? = nil,
        imageSession: URLSession = .sourceSites,
        rules: @escaping @Sendable (String) -> [ReplaceRule] = { ReplaceRuleStore.rules(for: $0) }
    ) {
        self.rules = rules
        self.provider = provider
        self.chapterSourceHrefs = chapterSourceHrefs.count == provider.totalChapters
            ? chapterSourceHrefs : Array(repeating: nil, count: provider.totalChapters)
        self.replaceRuleScopeURL = (provider as? OnlineBookContentProvider)?.replaceRuleScopeURL ?? ""
        self.resourceAdapter = UniversalBookResourceAdapter(
            contentProvider: provider, chapterSourceHrefs: chapterSourceHrefs, customScheme: customScheme
        )
        self.styleResolver = EPUBStyleResolver(
            resourceProvider: resourceAdapter, fontRegistrationService: fontRegistrationService
        )
        self.imageDecode = imageDecode
        self.imageHeaders = imageHeaders
        self.imageCache = imageCacheDirectory.map { OnlineImageDiskCache(directory: $0) }
        self.imageSession = imageSession
    }

    deinit {
        styleResolver.cleanupFontFiles()
    }

    var preparesChapterText: Bool { true }
    var chapterCount: Int { provider.totalChapters }

    func chapterTitle(at index: Int) -> String {
        provider.chapterTitle(at: index)
    }

    func chapterSourceHref(at index: Int) -> String? {
        guard (0..<chapterCount).contains(index) else { return nil }
        return payloadSourceHrefs[index] ?? chapterSourceHrefs[index]
    }

    // MARK: - Chapters

    /// Throws `BrowserChapterContentPending` while the chapter is not downloaded.
    func chapterHTML(at index: Int) async throws -> String {
        let payload: ChapterContentPayload
        do {
            payload = try await provider.contentForChapter(index: index)
        } catch BookContentProviderError.contentNotCached {
            throw BrowserChapterContentPending(spineIndex: index)
        }
        let sourceHref = (payload.sourceHref ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if !sourceHref.isEmpty { payloadSourceHrefs[index] = sourceHref }

        let current = settings()
        let rules = self.rules(replaceRuleScopeURL)
        let inputs = PreparationInputs(
            payload: payload, conversion: current?.textConversion ?? .original,
            rules: rules.map(RuleKey.init), bubbleWidthEm: BrowserAddedPicture.bubbleWidthEm,
            titleArt: await titleArt(for: payload.title, settings: current)
        )
        if let cached = prepared[index], cached.inputs == inputs {
            remember(index)
            return cached.html
        }
        let result = try await Self.prepare(
            payload.body, title: payload.title, conversion: inputs.conversion, rules: rules,
            bubbleWidthEm: inputs.bubbleWidthEm, titleArt: inputs.titleArt, spine: index
        )
        testPreparationCounts[index, default: 0] += 1
        let pictures = (prepared[index]?.pictures ?? [:]).merging(result.pictures) { _, new in new }
        prepared[index] = PreparedChapter(inputs: inputs, rules: rules, html: result.html, pictures: pictures)
        remember(index)
        return result.html
    }

    /// Off the main actor: the parse and the rules grow with the chapter (3-0: 250–290 ms for
    /// a 100 KB chapter with the default rules, simulator).
    @concurrent
    private nonisolated static func prepare(
        _ body: ChapterRenderBody, title: String, conversion: TextConversion, rules: [ReplaceRule],
        bubbleWidthEm: CGFloat, titleArt: ChapterTitleArt?, spine: Int
    ) async throws -> OnlineChapterHTML.Prepared {
        try SourcePerfTrace.span("online.chapterText", "spine=\(spine) bytes=\(body.byteCount) rules=\(rules.count)") {
            try OnlineChapterHTML.prepared(
                body, title: title, conversion: conversion, rules: rules, bubbleWidthEm: bubbleWidthEm,
                titleArt: titleArt
            )
        }
    }

    /// The title's 進階樣式 for the chapter titled `title`. A design that does not draw (an
    /// asset gone, a version this build does not read) leaves the title plain, as the legacy
    /// engine set it (`ChapterTitleAttributedBuilder.append`): the design is drawn when the
    /// chapter is laid out, and a heading that kept its text hidden would show nothing.
    private func titleArt(for title: String, settings: ReaderRenderSettings?) async -> ChapterTitleArt? {
        guard let settings, let art = ChapterTitleArt.resolve(settings) else { return nil }
        guard art == .design else { return art }
        let converted = title.converted(to: settings.textConversion)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            _ = try await ChapterTitleArt.plan(title: converted, settings: settings, renderWidth: 1)
            return art
        } catch {
            AppLogger.render("Chapter title design does not draw; the title is plain",
                             context: ["error": String(describing: error), "title": converted])
            return nil
        }
    }

    private func remember(_ index: Int) {
        preparedOrder.removeAll { $0 == index }
        preparedOrder.append(index)
        while preparedOrder.count > Self.preparedCapacity {
            let dropped = preparedOrder.removeFirst()
            prepared[dropped] = nil
            cssInputs[dropped] = nil
        }
    }

    /// The legacy engine's string of chapter `index` (`LegacyOnlineText`), from the HTML this
    /// adapter prepared for it last, which the engine laid out as `engineText`: what moves a
    /// place saved in the legacy engine's offsets. Built from this adapter's HTML, not the one a
    /// module's comments were added to (`BrowserChapterAdditions`): the legacy engine laid those
    /// out beside the chapter's text, owning none of its characters, as the browser engine lays
    /// out every added picture. Nil when the chapter was not prepared here.
    func legacyText(forChapter index: Int, engineText: String) throws -> LegacyText? {
        guard let chapter = prepared[index], let settings = settings() else { return nil }
        return try SourcePerfTrace.span("reader.legacyOnline.text", "spine=\(index) chars=\(engineText.utf16.count)") {
            try LegacyOnlineText.rebuilt(html: chapter.html, engineText: engineText, settings: settings, rules: chapter.rules)
        }
    }

    /// True when a picture of the chapter is drawn in the theme's colours: a 段評 bubble, a
    /// review card the image loader draws for the page (`ReviewCardRaster`) or the title's
    /// design; or when its title is a template, whose light or dark version the page picks.
    func drawsInThemeColors(forChapter index: Int) -> Bool {
        guard let chapter = prepared[index] else { return false }
        return !chapter.pictures.isEmpty || chapter.html.contains(OnlineChapterHTML.reviewImageClass)
            || chapter.inputs.titleArt != nil
    }

    // MARK: - CSS and fonts

    func cssFrontendInput(forChapter index: Int, html: String) async -> CSSFrontendInput {
        if let cached = cssInputs[index], cached.html == html { return cached }
        let input = await EPUBStylesheetIngestion.collect(
            html: html, chapterHref: chapterHref(at: index),
            resourceProvider: resourceAdapter, styleResolver: styleResolver
        )
        // Kept only while the chapter's prepared HTML is.
        if prepared[index] != nil { cssInputs[index] = input }
        return input
    }

    func prepareFonts(requests: Set<BrowserFontRequest>) async {
        await styleResolver.registerFontFaces(requests: Set(requests.map {
            ResolvedFontRequest(family: $0.family, weight: $0.weight, italic: $0.italic)
        }))
    }

    func fontResolver() -> BrowserFontResolver? {
        let registered = styleResolver.registeredFonts
        let documentResolver = BrowserDocumentFontResolver { @Sendable families, weight, italic, size in
            registered.resolve(families: families, weight: weight, italic: italic, size: size)
        }
        return { @Sendable families, weight, italic, size in
            documentResolver.resolve(families: families, weight: weight, italic: italic, size: size)
        }
    }

    /// What a relative stylesheet or font resolves against: the chapter's address, else the
    /// legacy builder's stand-in (`fallbackChapterHref`).
    private func chapterHref(at index: Int) -> String {
        chapterSourceHref(at: index) ?? "chapter/\(index).xhtml"
    }

    /// The chapter's address when it is a web page: what a relative picture or media URL
    /// resolves against, and the `Referer` of its `<iframe>` pages.
    private func webAddress(ofChapter index: Int) -> String? {
        guard let href = chapterSourceHref(at: index) else { return nil }
        let lowercased = href.lowercased()
        return lowercased.hasPrefix("http://") || lowercased.hasPrefix("https://") ? href : nil
    }

    /// `src` made absolute against the chapter's address (Legado's `HtmlFormatter.formatKeepImg`),
    /// keeping the headers it carries. Unchanged when it is absolute or `data:`, or the chapter
    /// has no web address.
    private func absolute(_ src: String, inChapter index: Int) -> String {
        let decoded = OnlineImageRequestOptions.decode(src)
        let trimmed = decoded.src.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("://"), !trimmed.lowercased().hasPrefix("data:"),
              let base = webAddress(ofChapter: index),
              let resolved = AnalyzeUrl.javaAbsoluteURL(trimmed, base: base)
        else { return src }
        return OnlineImageRequestOptions.encoding(src: resolved, headers: decoded.headers)
    }

    // MARK: - Media

    func resolveMediaAttachment(forChapter index: Int, media: EPUBMediaAttachment) -> EPUBMediaAttachment {
        let headers: [String: String]
        switch media.kind {
        case .video, .audio:
            headers = imageHeaders
        case .webPage:
            // The legacy renderer's `webEmbedReferer`: the page loads as if from the chapter.
            headers = webAddress(ofChapter: index).map { ["Referer": $0] } ?? [:]
        }
        func resolve(_ src: String) -> String {
            OnlineImageRequestOptions.carrying(absolute(src, inChapter: index), under: headers)
        }
        return EPUBMediaAttachment(
            kind: media.kind, sourceHref: resolve(media.sourceHref), mediaType: media.mediaType,
            title: media.title, posterHref: media.posterHref.map(resolve)
        )
    }

    // MARK: - Pictures

    func prefetchImages(forChapter index: Int, html: String, renderWidth: CGFloat) async -> [String: UIImage] {
        let sources: Set<String>
        do {
            sources = try HTMLResourceReferences.imageSources(in: html)
        } catch {
            // The chapter's own layout parses the same HTML and reports its failure; this
            // only means no picture is fetched ahead of it.
            AppLogger.parse("Browser image prefetch could not read the online chapter's pictures",
                            context: ["spine": "\(index)", "error": "\(error)"])
            return [:]
        }
        var images: [String: UIImage] = [:]
        // One after another, as the legacy renderer loads them.
        for src in sources {
            if let image = await loadImage(forChapter: index, source: src, renderWidth: renderWidth) {
                images[src] = image
            }
        }
        return images
    }

    func loadImage(forChapter index: Int, source src: String, renderWidth: CGFloat) async -> UIImage? {
        if src.hasPrefix(BrowserAddedPicture.scheme + ":") {
            return await addedPicture(named: src, forChapter: index, renderWidth: renderWidth)
        }
        return await sourcePicture(src, forChapter: index, renderWidth: renderWidth)
    }

    private func addedPicture(named name: String, forChapter index: Int, renderWidth: CGFloat) async -> UIImage? {
        if prepared[index]?.pictures[name] == nil {
            // Let go of with the chapter's prepared HTML while the engine still draws from it:
            // prepare the chapter again, which names the same pictures.
            do {
                _ = try await chapterHTML(at: index)
            } catch {
                AppLogger.render("Online 段評 picture's chapter could not be read again",
                                 context: ["spine": "\(index)", "error": "\(error)"])
                return nil
            }
        }
        guard let picture = prepared[index]?.pictures[name] else {
            AppLogger.render("Online chapter names a 段評 picture it does not have",
                             context: ["spine": "\(index)", "name": String(name.prefix(80))])
            return nil
        }
        guard let settings = settings() else {
            AppLogger.render("Online 段評 picture asked for before the reader's settings are set",
                             context: ["spine": "\(index)"])
            return nil
        }
        return await picture.image(settings: settings, renderWidth: renderWidth) { [weak self] source in
            await self?.sourcePicture(source, forChapter: index, renderWidth: renderWidth)
        }
    }

    /// A picture the chapter names, loaded as the legacy builder loads one (`loadImage`): the
    /// offline copy, then the network.
    ///
    /// The legacy builder then asked the book's resources (`UniversalBookResourceAdapter`)
    /// for it, which for an online book is the same web address again without the source's
    /// headers; that second request is not made here.
    private func sourcePicture(_ src: String, forChapter index: Int, renderWidth: CGFloat) async -> UIImage? {
        let requested = absolute(src, inChapter: index)
        let cleaned = OnlineImageLoader.cleanImageSource(requested)
        guard !cleaned.isEmpty else { return nil }

        // Bytes are stored as the server sent them, so the source's `imageDecode` still runs.
        // A miss, or an SVG (nil from the decoder), goes to the loader.
        if let imageCache, let data = imageCache.data(for: cleaned) {
            let decoded: Data? = if let imageDecode { await imageDecode(data, cleaned) } else { nil }
            if let image = OnlineImageLoader.decodedImage(from: decoded ?? data) {
                return image
            }
        }
        let settings = settings()
        // The raw src, not `cleaned`: it carries the picture's own request headers.
        return await OnlineImageLoader.load(
            src: requested,
            renderWidth: renderWidth,
            bodyPointSize: settings?.fontSize ?? 0,
            themeTextColor: settings?.textColor,
            pageBackground: settings?.backgroundColor,
            headers: imageHeaders,
            session: imageSession,
            decode: imageDecode
        )
    }
}
