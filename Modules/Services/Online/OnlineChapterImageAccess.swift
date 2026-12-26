import Foundation

/// How the pictures in an online book's chapters are fetched: its source's headers and image
/// decryption, and the folder an offline download put them in.
struct OnlineChapterImageAccess {
    /// Legado `ruleContent.imageDecode`: only sources declaring the rule pay anything; it runs the
    /// source's JS over downloaded image bytes.
    let decode: (@Sendable (Data, String) async -> Data?)?
    /// In-chapter illustrations belong to the source's own CDN, which gates on the source's
    /// headers exactly like its cover art does — same header map the cover and comic-page
    /// loaders build, so an online book has one answer for "how do I fetch this source's
    /// images". Without it 幻梦轻小说's 插图 chapters came back 403 and rendered blank.
    let headers: [String: String]
    /// Illustrations offline download already fetched. Keyed by book id, not by the
    /// provider's bookIdentifier, because that is what the downloader writes under.
    let cacheDirectory: URL

    @MainActor
    init(book: ReadingBook) {
        cacheDirectory = OfflineStorageRoots.live.textImagesDirectory(bookId: book.id)
        guard let source = book.bookSourceId.flatMap({ BookSourceStore.shared.source(id: $0) }) else {
            decode = nil
            headers = [:]
            return
        }
        headers = BookCoverLoader.headers(sourceBaseURL: source.bookSourceUrl, sourceHeaders: source.parsedHeaders)
        let rule = source.ruleContent.imageDecode
        guard !rule.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            decode = nil
            return
        }
        decode = { data, src in
            await SourceImageDecoder.decode(data, src: src, ruleJs: rule, source: source)
        }
    }
}
