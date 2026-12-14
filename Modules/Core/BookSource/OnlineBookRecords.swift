import Foundation

// The records of an online book and its chapters as the library stores them
// (`ReadingBook.onlineBook`, `ReadingBook.onlineChapters`); what a source does with
// them stays in BookSource.swift.

struct OnlineBook: Identifiable, Codable, Sendable {
    var id = UUID()
    var name: String
    var author: String
    var intro: String
    var coverUrl: String
    var bookUrl: String
    var tocUrl: String  // TOC page URL (may be identical to bookUrl)
    var wordCount: String
    var lastChapter: String
    var kind: String  // Category / tag
    var sourceId: UUID
    var sourceName: String
    var runtimeVariables: [String: String]? = nil
    /// The page this book was read from when a search or discover page turned out to be the
    /// book's own page (Legado `SearchBook.infoHtml`). The detail stage reads it instead of
    /// requesting `bookUrl` again — which, for a page a POST search answered, is not the same
    /// page. Never stored, as in Legado (`@Ignore`): not encoded, so a cached result has none.
    var infoHtml: String? = nil
    /// The detail page this book was read from, when its TOC URL is that page (Legado
    /// `BaseBook.tocHtml`, which `BookInfo.analyzeBookInfo` sets when `tocUrl == baseUrl`): the
    /// TOC stage reads the chapters from it instead of requesting the page again
    /// (`detailPage`). Never stored, as in Legado (`@Ignore`).
    var tocHtml: String? = nil

    private enum CodingKeys: String, CodingKey {
        case id, name, author, intro, coverUrl, bookUrl, tocUrl, wordCount, lastChapter, kind
        case sourceId, sourceName, runtimeVariables
    }

    /// The detail page to hand this book's TOC stage (`fetchTOCPackage(…detailPage:)`).
    var detailPage: BookDetailPage? {
        guard let tocHtml, !tocHtml.isEmpty else { return nil }
        return BookDetailPage(url: bookUrl, html: tocHtml)
    }

    func withInfoHTML(_ html: String) -> OnlineBook {
        var book = self
        book.infoHtml = html
        return book
    }
}

/// A book's detail page as the detail stage read it: `url` is the book's URL, `html` the page.
/// Legado's `WebBook.getChapterListAwait` reads a TOC whose URL is the book's own from this page
/// (`book.bookUrl == book.tocUrl && tocHtml`), after `preUpdateJs` had its chance to change the
/// TOC URL, so the TOC stage compares the URL it ends up with.
struct BookDetailPage: Sendable {
    let url: String
    let html: String
}

// MARK: - Online Chapter Reference

struct OnlineChapterRef: Identifiable, Codable, Equatable {
    var id: UUID = UUID()
    var index: Int
    var title: String
    var url: String
    var isVolume: Bool = false
    var isVip: Bool = false
    var isPay: Bool = false
    /// What the source's `ruleToc.updateTime` read for this row — legado keeps it as
    /// `BookChapter.tag` — shown verbatim under the title in 目錄. A source writes whatever it
    /// likes there (「2024-05-01」, 「卷一 | 3小時前」), so it stays text. Nil when the source
    /// has no such rule or the rule read nothing, which also keeps a list from a source
    /// without one encoding exactly as before.
    var updateTime: String? = nil
    /// Set by builds up to 3.0.0 (136) whenever a chapter was cached; nothing sets it now,
    /// and nothing decides by it — the cached file is the record (`isChapterCached`). Lists
    /// saved before still carry it, and the refresh carries it over, so no list is written
    /// again just to drop it.
    var cachedFilename: String? = nil
    var runtimeVariables: [String: String]? = nil
    var audioStartSeconds: Double? = nil
    var audioDurationSeconds: Double? = nil
    /// Local PDF books: how many document pages this chapter covers. Books saved
    /// before PDF support leave this unset.
    var pdfPageCount: Int? = nil
}

extension OnlineChapterRef {
    private enum CodingKeys: String, CodingKey {
        case id, index, title, url, isVolume, isVip, isPay, updateTime, cachedFilename
        case runtimeVariables, audioStartSeconds, audioDurationSeconds, pdfPageCount
    }

    /// Stored property defaults do not apply to synthesized Decodable. Older
    /// chapter records predate the volume/payment flags and media metadata, so
    /// decode those missing fields using the same defaults as newly created refs.
    /// Defining this in an extension preserves the existing memberwise initializer.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        index = try values.decode(Int.self, forKey: .index)
        title = try values.decode(String.self, forKey: .title)
        url = try values.decode(String.self, forKey: .url)
        isVolume = try values.decodeIfPresent(Bool.self, forKey: .isVolume) ?? false
        isVip = try values.decodeIfPresent(Bool.self, forKey: .isVip) ?? false
        isPay = try values.decodeIfPresent(Bool.self, forKey: .isPay) ?? false
        updateTime = try values.decodeIfPresent(String.self, forKey: .updateTime)
        cachedFilename = try values.decodeIfPresent(String.self, forKey: .cachedFilename)
        runtimeVariables = try values.decodeIfPresent([String: String].self, forKey: .runtimeVariables)
        audioStartSeconds = try values.decodeIfPresent(Double.self, forKey: .audioStartSeconds)
        audioDurationSeconds = try values.decodeIfPresent(Double.self, forKey: .audioDurationSeconds)
        pdfPageCount = try values.decodeIfPresent(Int.self, forKey: .pdfPageCount)
    }

    var sanitizedContentURL: String {
        OnlineChapterRef.sanitizeExtractedURL(url)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var hasLoadableContentURL: Bool {
        !sanitizedContentURL.isEmpty
    }

    var shouldRenderAsVolumeSeparator: Bool {
        isVolume || hasStrongVolumeSeparatorTitle || (!hasLoadableContentURL && hasVolumeSeparatorTitle)
    }

    var hasVolumeSeparatorTitle: Bool { Self.isVolumeSeparatorTitle(title) }

    /// Whether a chapter title reads as a volume heading rather than a chapter. Shared with
    /// the AI book summaries, which group chapters by volume.
    static func isVolumeSeparatorTitle(_ rawTitle: String) -> Bool {
        let title = ReaderHTMLUtilities.compactTitle(rawTitle)
        guard !title.isEmpty else { return false }
        if Self.strongVolumeSeparatorTitles.contains(title)
            || ["正文", "番外卷", "番外"].contains(title) {
            return true
        }
        // The pattern needs a leading 第 and a 卷; checking both first keeps the two regex
        // compilations below off the ordinary chapter title, asked once per chapter.
        if title.hasPrefix("第"), title.contains("卷"),
           title.range(of: #"^第[0-9一二三四五六七八九十百千万]+卷"#, options: .regularExpression) != nil,
           title.range(of: #"[章节章回][0-9一二三四五六七八九十百千万]*"#, options: .regularExpression) == nil {
            return true
        }
        return false
    }

    private var hasStrongVolumeSeparatorTitle: Bool {
        Self.strongVolumeSeparatorTitles.contains(ReaderHTMLUtilities.compactTitle(title))
    }

    private static var strongVolumeSeparatorTitles: Set<String> {
        ["作品相关", "作品相關", "正文卷"]
    }
}

extension OnlineChapterRef {
    /// Clean extracted URL: if it contains HTML tags (e.g., `<a href="...">Ch1</a>`),
    /// attempt to extract the href attribute. Also handles percent-encoded HTML.
    ///
    /// Not a Legado step — Legado requests a chapter's URL as the rule wrote it — but a guard
    /// from the first version of this app for chapter lists whose URLs were element markup. It
    /// can go once no stored chapter list holds such a URL.
    ///
    /// Markup after a URL's `#` is the URL's own text: 有声骚麦 (YCK1330 #371) writes each
    /// chapter as `book.bookUrl + "#" + String(result)`, the item's element after the play
    /// page, so every chapter has its own URL, and its content rule finds the item's
    /// `data-src` in that page. Read as a link, the fragment's `data-src` made the chapter
    /// fetch the mp3 itself.
    static func sanitizeExtractedURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let hash = trimmed.firstIndex(of: "#"), hash != trimmed.startIndex {
            let address = trimmed[..<hash]
            if !(address.removingPercentEncoding ?? String(address)).contains("<"), !address.contains("<") {
                return trimmed
            }
        }
        // Try percent-decode first, then check
        let decoded = trimmed.removingPercentEncoding ?? trimmed
        let workingStr: String
        let needsDecode: Bool
        if decoded.contains("<") && decoded.contains(">") {
            workingStr = decoded
            needsDecode = true
        } else if trimmed.contains("<") && trimmed.contains(">") {
            workingStr = trimmed
            needsDecode = false
        } else {
            return trimmed
        }

        // Try extracting from href="..." or href='...'
        if let hrefRegex = Self.markupHrefRegex {
            let nsRange = NSRange(workingStr.startIndex..., in: workingStr)
            if let match = hrefRegex.firstMatch(in: workingStr, range: nsRange),
               let urlRange = Range(match.range(at: 1), in: workingStr) {
                let extracted = String(workingStr[urlRange])
                // If the original URL had a base path, preserve it
                if needsDecode, let hrefStart = decoded.range(of: "<") {
                    let basePart = String(decoded[..<hrefStart.lowerBound])
                    if !basePart.isEmpty && extracted.hasPrefix("/") {
                        // href is a relative path, return as-is (resolveURL will handle it)
                        return extracted
                    }
                    if !basePart.isEmpty && !extracted.hasPrefix("http") {
                        return extracted
                    }
                }
                return extracted
            }
        }
        // Try extracting from src="..."
        if let srcRegex = Self.markupSrcRegex {
            let nsRange = NSRange(workingStr.startIndex..., in: workingStr)
            if let match = srcRegex.firstMatch(in: workingStr, range: nsRange),
               let urlRange = Range(match.range(at: 1), in: workingStr) {
                return String(workingStr[urlRange])
            }
        }
        // Strip all HTML tags as a last resort
        let stripped = workingStr.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return stripped.isEmpty ? trimmed : stripped
    }

    private static let markupHrefRegex = markupAttributeRegex(#"href\s*=\s*["']([^"']+)["']"#)
    private static let markupSrcRegex = markupAttributeRegex(#"src\s*=\s*["']([^"']+)["']"#)

    private static func markupAttributeRegex(_ pattern: String) -> NSRegularExpression? {
        do {
            return try NSRegularExpression(pattern: pattern, options: .caseInsensitive)
        } catch {
            AppLogger.parse("Chapter URL markup pattern failed to compile", error: error)
            return nil
        }
    }
}
