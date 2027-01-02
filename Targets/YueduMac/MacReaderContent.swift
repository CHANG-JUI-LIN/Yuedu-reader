import CryptoKit
import Foundation
import YueduCoreText

/// A book opened for the browser engine to lay out, whatever its format: its chapters, the
/// contents list, and the text its search reads. One value, so the reader (`MacReaderSession`)
/// opens every format the same way.
@MainActor
struct MacReaderContent {
    let title: String
    /// 目錄, whose entries can point inside a chapter (`BookChapter.fragment`).
    let contents: [BookChapter]
    let resource: any BrowserLayoutResourceProviding
    let text: any ChapterTextSource
    /// The EPUB, for its links and its anchors.
    let publication: PublicationSession?
    /// An EPUB's own writing modes. Nil for a book laid out in the reader's 排版方向.
    let modes: BookWritingModes?
    /// Hands the engine's settings to a resource that styles its chapters by them.
    let bindSettings: (BrowserLayoutPageEngine) -> Void
    /// The legacy engine's text of the book's chapters, for the marks it saved in them.
    let legacy: (any LegacyTextRebuilding)?

    /// The chapters themselves, for a book's text and a contents list of its own.
    var chapters: [BookChapter] { MacReaderContentLoader.spine(of: resource) }

    var chapterTitles: [String] { (0..<resource.chapterCount).map { resource.chapterTitle(at: $0) } }
}

/// The book is drawn as fixed pages, not text the browser engine lays out.
struct MacFixedLayoutBook: Error {
    let publication: PublicationSession
}

/// Opens a book for `MacReaderSession`, as the iOS reader opens each format
/// (`ReaderView.loadContent`, `EPUBPageRenderer`), and brings its saved place to the text it is
/// about to be laid out in.
@MainActor
struct MacReaderContentLoader {
    let book: ReadingBook
    let library: BookStore
    let dependencies: AppDependencies
    let positions: any ReadingPositionStore
    /// What the pages will be laid out at and with, to count a chapter's text before it is shown.
    let pageSize: CGSize
    let settings: ReaderRenderSettings

    private var key: String { book.id.uuidString }

    func load() async throws -> MacReaderContent {
        if book.isOnline { return try await online() }
        switch book.resolvedPipelineKind {
        case .txt: return book.isMarkdown ? try await markdown() : try await txt()
        default: return try await epub()
        }
    }

    // MARK: - EPUB

    private func epub() async throws -> MacReaderContent {
        let session = try await EPUBBookService.shared.openSession(for: book, using: library, remoteLibrary: dependencies.remoteLibrary)
        // Aozora's converted books declare no writing mode: they follow 排版方向.
        let content = try await Self.content(of: session, readsAsDeclared: book.opensWithDeclaredEPUBFlow)
        // A place saved before YueduCoreText 0.11 counted no picture characters.
        _ = await PictureOffsetMigration.migrateSavedPosition(bookId: key, positions: positions) { spine in
            let engine = BrowserLayoutPageEngine(resource: content.resource, settings: settings, mode: .browserAuto)
            engine.writingModes = content.modes
            return await engine.pictureOffsets(forSpine: spine, renderSize: pageSize)
        }
        return content
    }

    /// An EPUB's content. Throws `MacFixedLayoutBook` for one drawn as fixed pages.
    static func content(of session: PublicationSession, readsAsDeclared: Bool = true) async throws -> MacReaderContent {
        guard session.layoutMode != .prePaginated else { throw MacFixedLayoutBook(publication: session) }
        let resource = EPUBBrowserLayoutResourceAdapter(session: session)
        let modes = readsAsDeclared ? await BookWritingModes.resolve(session: session, resource: resource) : nil
        let listed = ReaderTOCChapterMapper.chapters(from: session.tocEntries, session: session)
        return MacReaderContent(
            title: session.bookTitle,
            contents: listed.isEmpty ? spine(of: resource) : listed,
            resource: resource, text: EPUBChapterTextSource(session: session),
            publication: session, modes: modes, bindSettings: { _ in }, legacy: nil
        )
    }

    /// A contents list of the chapters themselves, for a book without one of its own.
    fileprivate static func spine(of resource: any BrowserLayoutResourceProviding) -> [BookChapter] {
        (0..<resource.chapterCount).map { BookChapter(index: $0, title: resource.chapterTitle(at: $0), content: "") }
    }

    // MARK: - TXT and Markdown

    private func txt() async throws -> MacReaderContent {
        let url = StorageLocations.bookFile(book.contentFilename)
        let (id, title) = (book.id, book.title)
        let preparation = try await Task.detached(priority: .userInitiated) {
            try TXTReaderPreparationService.prepare(url: url, bookId: id, bookTitle: title)
        }.value
        let index = try await TXTReaderIndexMigrationService.complete(preparation, store: library, positions: positions,
                                                                      settings: settings)
        let chapters = TXTBookChapters(mappedTextFile: preparation.mappedTextFile, chapterIndexes: index.indexes)
        // Read once the chapter index it counts in is settled.
        await moveLegacyPlace { TXTBrowserLayoutResourceAdapter(chapters: chapters) }
        let resource = TXTBrowserLayoutResourceAdapter(chapters: chapters)
        return content(resource, text: TXTChapterTextSource(chapters: chapters))
    }

    private func markdown() async throws -> MacReaderContent {
        let url = StorageLocations.bookFile(book.contentFilename)
        let title = book.title
        let sections = try await Task.detached(priority: .userInitiated) {
            MarkdownSectionParser.sections(from: try TXTFileReader.readTextFile(url: url), fallbackTitle: title)
        }.value
        await moveLegacyPlace { MarkdownBrowserLayoutResourceAdapter(sections: sections) }
        let resource = MarkdownBrowserLayoutResourceAdapter(sections: sections)
        return content(resource, text: MarkdownChapterTextSource(sections: sections))
    }

    // MARK: - Online

    private func online() async throws -> MacReaderContent {
        let book = try await bookWithChapters()
        guard let bundle = BookContentProviderFactory.makeOnlineReaderBundle(book: book, store: library) else {
            throw MacReaderContentError.noChapters
        }
        await moveLegacyPlace {
            OnlineBrowserLayoutResourceAdapter(provider: bundle.provider, chapterSourceHrefs: bundle.chapterSourceHrefs)
        }
        let images = OnlineChapterImageAccess(book: book)
        let resource = OnlineBrowserLayoutResourceAdapter(
            provider: bundle.provider, chapterSourceHrefs: bundle.chapterSourceHrefs, customScheme: "reader-online",
            imageDecode: images.decode, imageHeaders: images.headers, imageCacheDirectory: images.cacheDirectory
        )
        return content(resource, text: OnlineChapterTextSource(provider: bundle.provider),
                       contents: ReaderTOCChapterMapper.chapters(from: book.onlineChapters ?? []))
    }

    /// The book with its 目錄, read from its source when this device has none: a book added on
    /// another device arrives without it (`ReadingBook.withoutTableOfContents`). The whole list, not
    /// its first page: the saved place may be past that.
    private func bookWithChapters() async throws -> ReadingBook {
        guard book.onlineChapters?.isEmpty != false else { return book }
        do {
            _ = try await library.refreshOnlineBookMetadata(
                bookId: book.id, forceInfoRefresh: true, bookSourceFetcher: dependencies.bookSourceFetcher,
                offlineChapterStore: dependencies.offlineChapterStore, positionStore: dependencies.readingPositionStore
            )
        } catch {
            throw MacReaderContentError.chaptersNotRead(error)
        }
        return library.readingBook(id: book.id) ?? book
    }

    // MARK: -

    /// A book whose chapters are the reader's own, laid out in its 排版方向.
    private func content(_ resource: any MacReaderOwnChapters, text: any ChapterTextSource,
                         contents: [BookChapter]? = nil) -> MacReaderContent {
        MacReaderContent(title: book.title, contents: contents ?? Self.spine(of: resource), resource: resource, text: text,
                         publication: nil, modes: nil, bindSettings: resource.follow(_:), legacy: resource)
    }

    /// A place the legacy engine saved moves into the browser engine's text before it is read
    /// (`LegacyPosition`). `adapter` makes a resource of its own to count the chapter in. An online
    /// chapter not at hand leaves its place as saved, as on iOS.
    private func moveLegacyPlace(with adapter: () -> any MacReaderOwnChapters) async {
        guard book.currentOffsetSpace != nil, positions.offsetSpace(for: key) == nil, positions.loadSync(for: key) != nil else { return }
        let resource = adapter()
        _ = await LegacyPosition.convertSavedPosition(bookId: key, positions: positions) { spine in
            await LegacyChapterText.rebuilt(resource: resource, renderSize: pageSize, settings: settings, spine: spine,
                                            bindSettings: resource.follow(_:))?.legacy
        }
    }
}

/// A resource whose chapters are the reader's own: it writes their markup, styled by the engine's
/// settings.
@MainActor
protocol MacReaderOwnChapters: BrowserLayoutResourceProviding, LegacyTextRebuilding {
    var settings: () -> ReaderRenderSettings? { get set }
}

extension MacReaderOwnChapters {
    func follow(_ engine: BrowserLayoutPageEngine) {
        settings = { [weak engine] in engine?.renderSettings }
    }
}

extension TXTBrowserLayoutResourceAdapter: MacReaderOwnChapters {}
extension MarkdownBrowserLayoutResourceAdapter: MacReaderOwnChapters {}
extension OnlineBrowserLayoutResourceAdapter: MacReaderOwnChapters {}

enum MacReaderContentError: LocalizedError {
    /// An online book whose source lists no chapters.
    case noChapters
    /// An online book without a 目錄 here, which its source did not give.
    case chaptersNotRead(any Error)

    var errorDescription: String? {
        switch self {
        case .noChapters: localized("目錄是空的")
        case .chaptersNotRead(let error): error.localizedDescription
        }
    }
}
