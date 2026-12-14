import Foundation

/// A web page fetched for 網址匯入 and read for what the import sheet shows.
struct WebPageImport: Sendable, Equatable {
    /// The page as fetched: what is stored when no chapter list was found.
    let html: String
    let previewText: String
    /// `previewText.count`, counted here: on a large page it is a walk over a million
    /// characters, too long for the sheet's `body`.
    let previewCharacterCount: Int
    /// Chapter links: non-empty imports the page as an online book.
    let tocRefs: [OnlineChapterRef]
    /// The page's `<title>`, trimmed; nil when it has none.
    let title: String?
}

enum WebPageImportError: Error, Equatable {
    /// The page has under 120 characters of text and no chapter list.
    case tooLittleText
}

/// 網址匯入's one use case: fetch the page, then read its text, chapter links and title
/// off the main actor.
///
/// The import sheet used to do this in a `Task {}` it started itself, which inherits the
/// main actor: a 920 KB page held the main thread for 3.7 s (回饋中心 #322, Crashlytics
/// 0d8ff3e0, `main ⏱ webNovel.content`).
struct WebPageImporter: Sendable {
    let fetcher: any WebContentFetching
    /// What reads a page; tests wrap it to see which thread it runs on.
    var parsePage: @Sendable (_ html: String, _ pageURL: String) -> (content: String, tocRefs: [OnlineChapterRef]) = {
        WebNovelParser.parsePage(html: $0, pageURL: $1)
    }

    @concurrent
    func fetchPage(url: URL) async throws -> WebPageImport {
        let html = try await fetcher.fetchHTML(
            url: url,
            method: "GET",
            body: nil,
            headers: [:],
            baseURL: url.absoluteString,
            charset: nil
        )
        let pageURL = url.absoluteString
        let parsed = parsePage(html, pageURL)
        if parsed.content.count < 120 && parsed.tocRefs.isEmpty {
            throw WebPageImportError.tooLittleText
        }
        let previewText = parsed.content.isEmpty ? html.strippedHTML : parsed.content
        return WebPageImport(
            html: html,
            previewText: previewText,
            previewCharacterCount: previewText.count,
            tocRefs: parsed.tocRefs,
            title: Self.title(of: html)
        )
    }

    static func title(of html: String) -> String? {
        guard let range = html.range(of: "(?<=<title>)[^<]+(?=</title>)", options: .regularExpression)
        else { return nil }
        return String(html[range]).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension AppDependencies {
    var webPageImporter: WebPageImporter { WebPageImporter(fetcher: webContentFetcher) }
}
