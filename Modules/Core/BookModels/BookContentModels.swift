import Foundation

// Values a book's content is made of: what parsing a book produces and the kinds the
// library and the reader route it by. They live in Core, apart from the library's own
// records, so the parsers and the reader can use them without the library store.

// MARK: - Book Chapter

struct BookChapter: Identifiable, Codable {
    var id = UUID()
    var index: Int
    var title: String
    var content: String
    var href: String = ""  // EPUB chapter path, used as the rendering baseURL
    var level: Int = 0  // TOC indentation level (0 = top, 1 = sub-chapter, …)
    var fragment: String? = nil  // EPUB TOC anchor within the spine file (the part after '#')
    var updateTime: String? = nil  // Online books: `OnlineChapterRef.updateTime`, the TOC row's second line
}

enum BookPipelineKind: String, Codable {
    case epub
    case txt
    case html
    case manga
    case fixedPage
    case audio
    /// An online book from a video source (`OnlineBookContentKind.video`). A build that
    /// predates it decodes the raw value as unknown and falls back to inference (`.html`).
    case video

    var allowsUserSelectedReaderFont: Bool {
        switch self {
        case .txt, .epub:
            return true
        case .html, .manga, .fixedPage, .audio, .video:
            return false
        }
    }

    /// Short label for the 格式 chip in the reader's book card. File-format names stay
    /// untranslated; the two content kinds that aren't a file extension are localized.
    var displayFormat: String {
        switch self {
        case .epub: return "EPUB"
        case .txt: return "TXT"
        case .html: return "HTML"
        case .fixedPage: return "PDF"
        case .manga: return localized("漫畫")
        case .audio: return localized("有聲書")
        case .video: return localized("影片")
        }
    }
}

enum BookRendererPreference: String, Codable {
    case defaultWeb
    case forcedLegacy
    case forcedWeb
}

enum BookCompatibilityState: String, Codable {
    case defaultWeb
    case autoFallback
    case forcedLegacy
    case quarantined

    /// Written by this device's own failures, not chosen: kept off sync
    /// (`ReadingBook.withDeviceLocalState(of:)`).
    var isAutomatic: Bool { self == .autoFallback || self == .quarantined }
}

enum BookOfflineDownloadState: String, Codable, Sendable {
    case none
    case downloading
    case available
    case partial
    case failed
    case paused
}

enum BookResourceRole: String, Codable {
    case content
    case stylesheet
    case font
    case image
    case cover
    case unknown
}

enum PageRenderState: Equatable {
    case missing
    case loading
    case thumbnail
    case full
    case failed
}

struct BookResource: Codable, Equatable {
    let href: String
    let mediaType: String
    let role: BookResourceRole
}

struct BookSpineItem: Codable, Equatable {
    let href: String
    let title: String
    let mediaType: String
}

struct BookManifest: Codable, Equatable {
    let title: String
    let author: String
    let pipelineKind: BookPipelineKind
    let spine: [BookSpineItem]
    let resources: [BookResource]
    let toc: [EPUBTocEntry]
}

struct EPUBCSSResource {
    let content: String
    let baseDir: URL
}

struct EPUBChapterRaw {
    let href: String
    let title: String
    let html: String
    let cssEntries: [EPUBCSSResource]
    let baseURL: URL
    let mediaType: String

    init(
        href: String,
        title: String,
        html: String,
        cssEntries: [EPUBCSSResource] = [],
        baseURL: URL,
        mediaType: String = "application/xhtml+xml"
    ) {
        self.href = href
        self.title = title
        self.html = html
        self.cssEntries = cssEntries
        self.baseURL = baseURL
        self.mediaType = mediaType
    }
}

/// The original of a book converted from an Aozora Bunko text (`ReadingBook.aozora`).
struct AozoraBookSource: Codable, Equatable, Sendable {
    /// The original `.txt` or `.zip`, in the book files' folder next to the EPUB.
    var originalFilename: String
    /// `String.Encoding.rawValue` of the encoding the text was read with.
    var sourceEncoding: UInt
    var catalogWorkID: String?

    init(originalFilename: String, sourceEncoding: UInt, catalogWorkID: String? = nil) {
        self.originalFilename = originalFilename
        self.sourceEncoding = sourceEncoding
        self.catalogWorkID = catalogWorkID
    }

    private enum CodingKeys: String, CodingKey { case originalFilename, sourceEncoding, catalogWorkID }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        originalFilename = try values.decode(String.self, forKey: .originalFilename)
        sourceEncoding = try values.decode(UInt.self, forKey: .sourceEncoding)
        catalogWorkID = try values.decodeIfPresent(String.self, forKey: .catalogWorkID)
    }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(originalFilename, forKey: .originalFilename)
        try values.encode(sourceEncoding, forKey: .sourceEncoding)
        // A missing ID must not change old books' stable hashes during sync.
        try values.encodeIfPresent(catalogWorkID, forKey: .catalogWorkID)
    }
}

struct EPUBTocEntry: Codable, Equatable {
    let href: String
    let title: String
    let level: Int
}

struct EPUBParsedBook {
    let title: String
    let author: String
    let chapters: [EPUBChapterRaw]
    let basePath: URL
    let coverImageURL: URL?
    let tocEntries: [EPUBTocEntry]

    static func placeholder(title: String, author: String, basePath: URL) -> EPUBParsedBook {
        EPUBParsedBook(
            title: title,
            author: author,
            chapters: [],
            basePath: basePath,
            coverImageURL: nil,
            tocEntries: []
        )
    }

    func makePackage(
        pipelineKind: BookPipelineKind,
        originalSourceURL: URL?
    ) -> BookPackage {
        let manifest = BookManifest(
            title: title,
            author: author,
            pipelineKind: pipelineKind,
            spine: chapters.map { chapter in
                BookSpineItem(
                    href: chapter.href,
                    title: chapter.title,
                    mediaType: chapter.mediaType
                )
            },
            resources: [],
            toc: tocEntries
        )

        return BookPackage(
            title: title,
            author: author,
            pipelineKind: pipelineKind,
            basePath: basePath,
            originalSourceURL: originalSourceURL,
            manifest: manifest,
            parsedBook: self
        )
    }
}

struct BookPackage {
    let title: String
    let author: String
    let pipelineKind: BookPipelineKind
    let basePath: URL
    let originalSourceURL: URL?
    let manifest: BookManifest
    let parsedBook: EPUBParsedBook
}
