import Foundation
import SwiftSoup

// Markup that only online chapters carry: paragraph reviews (段評), Legado click configs,
// request headers riding on media URLs and data-URI payloads.
extension ReaderHTMLUtilities {
    // MARK: - Paragraph review (段評) markers

    /// A tappable paragraph-review target, used to present the source's review web page.
    ///
    /// Most sources encode the review page as a URL we can derive up front. Some instead ship a
    /// jsLib call that builds the URL itself at tap time (同人小说网's `createSvg(bid,cid,pid,…)`
    /// signs it with the user's shared token) — those arrive with an empty `url` and a `sourceJS`
    /// expression for `LegadoReviewActionRunner` to run against `sourceURL`'s session.
    struct ReviewTarget: Identifiable, Hashable {
        struct SourceBrowserPage: Hashable {
            let baseURL: String
            /// nil: open `baseURL` itself (see `LegadoBrowserPageRequest.html`).
            let html: String?
            let injectedJavaScript: String
            let configurationJSON: String
            let sourceURL: String
            let actionContext: LegadoSourceActionContext?
        }

        let url: String
        let title: String
        let sourceJS: String
        let sourceURL: String
        let actionContext: LegadoSourceActionContext?
        let sourceBrowserPage: SourceBrowserPage?
        /// Ephemeral: credentials are resolved on tap, never serialized into chapter markers.
        let browserRequest: URLRequest?
        /// A module's comments (`ModuleCommentTargets`): shown in the app's own list, since a
        /// module has no page of its own to open. Empty for a source's.
        let moduleToken: String

        init(
            url: String,
            title: String,
            sourceJS: String = "",
            sourceURL: String = "",
            actionContext: LegadoSourceActionContext? = nil,
            sourceBrowserPage: SourceBrowserPage? = nil,
            browserRequest: URLRequest? = nil,
            moduleToken: String = ""
        ) {
            self.url = url
            self.title = title
            self.sourceJS = sourceJS
            self.sourceURL = sourceURL
            self.actionContext = actionContext
            self.sourceBrowserPage = sourceBrowserPage
            self.browserRequest = browserRequest
            self.moduleToken = moduleToken
        }

        /// True when the source runtime must prepare the page, including authentication for a known URL.
        var requiresSourceJS: Bool { !sourceJS.isEmpty }

        var id: String {
            if let sourceBrowserPage {
                return "\(sourceBrowserPage.sourceURL)#page#\(sourceBrowserPage.baseURL)"
            }
            if !moduleToken.isEmpty { return "module#\(moduleToken)" }
            return url.isEmpty ? "\(sourceURL)#\(sourceJS)" : url
        }
    }

    /// Immutable v2 snapshot used when an image click action is evaluated later.
    /// It restores the same Legado `result`/`src`, `book`, `chapter`, and rule variables
    /// that existed while the chapter was normalized, instead of trusting whichever
    /// chapter last happened to use the source's shared JS session.
    struct LegadoSourceActionContext: Codable, Hashable {
        static let currentVersion = 2

        struct BookSnapshot: Codable, Hashable {
            let durChapterIndex: Int
            let durChapterTitle: String
            let order: Int
            let type: Int
            let imageStyle: String
            let name: String
            let author: String
            let coverURL: String
            let bookURL: String
            let tocURL: String
            let abstract: String
        }

        struct ChapterSnapshot: Codable, Hashable {
            let index: Int
            let title: String
            let order: Int
            let url: String
            let isVip: Bool
        }

        let version: Int
        let sourceURL: String
        let script: String
        let result: String
        let baseURL: String
        let runtimeVariables: [String: String]
        let book: BookSnapshot
        let chapter: ChapterSnapshot

        func replacingScript(_ script: String) -> LegadoSourceActionContext {
            LegadoSourceActionContext(
                version: version,
                sourceURL: sourceURL,
                script: script,
                result: result,
                baseURL: baseURL,
                runtimeVariables: runtimeVariables,
                book: book,
                chapter: chapter
            )
        }
    }

    /// Minimal source context needed to recover Legado image click-configs into tappable review links.
    struct LegadoReviewContext: Hashable {
        let sourceName: String
        let sourceURL: String
        let sourceVariableJSON: String?
        let runtimeVariables: [String: String]?
        let chapter: LegadoSourceActionContext.ChapterSnapshot?

        init(
            sourceName: String,
            sourceURL: String,
            sourceVariableJSON: String? = nil,
            runtimeVariables: [String: String]? = nil,
            chapter: LegadoSourceActionContext.ChapterSnapshot? = nil
        ) {
            self.sourceName = sourceName
            self.sourceURL = sourceURL
            self.sourceVariableJSON = sourceVariableJSON
            self.runtimeVariables = runtimeVariables
            self.chapter = chapter
        }

        func withRuntimeVariables(_ runtimeVariables: [String: String]?) -> LegadoReviewContext {
            LegadoReviewContext(
                sourceName: sourceName,
                sourceURL: sourceURL,
                sourceVariableJSON: sourceVariableJSON,
                runtimeVariables: runtimeVariables ?? self.runtimeVariables,
                chapter: chapter
            )
        }

        func withChapter(_ ref: OnlineChapterRef) -> LegadoReviewContext {
            LegadoReviewContext(
                sourceName: sourceName,
                sourceURL: sourceURL,
                sourceVariableJSON: sourceVariableJSON,
                runtimeVariables: runtimeVariables,
                chapter: .init(
                    index: ref.index,
                    title: ref.title,
                    order: ref.index,
                    url: ref.url,
                    isVip: ref.isVip
                )
            )
        }

        fileprivate func actionContext(script: String, result: String) -> LegadoSourceActionContext {
            let variables = Self.safeActionVariables(runtimeVariables ?? [:])
            return LegadoSourceActionContext(
                version: LegadoSourceActionContext.currentVersion,
                sourceURL: sourceURL,
                script: script,
                result: result,
                baseURL: chapter?.url ?? variables["book.bookUrl"] ?? sourceURL,
                runtimeVariables: variables,
                book: .init(
                    durChapterIndex: Int(variables["book.durChapterIndex"] ?? "") ?? chapter?.index ?? 0,
                    durChapterTitle: variables["book.durChapterTitle"] ?? chapter?.title ?? "",
                    order: Int(variables["book.order"] ?? "") ?? chapter?.order ?? 0,
                    type: Int(variables["book.type"] ?? "") ?? 0,
                    imageStyle: variables["book.imageStyle"] ?? "",
                    name: variables["book.name"] ?? "",
                    author: variables["book.author"] ?? "",
                    coverURL: variables["book.coverUrl"] ?? "",
                    bookURL: variables["book.bookUrl"] ?? "",
                    tocURL: variables["book.tocUrl"] ?? "",
                    abstract: variables["book.abstract"] ?? ""
                ),
                chapter: chapter ?? .init(index: 0, title: "", order: 0, url: "", isVip: false)
            )
        }

        /// Review hrefs are persisted in normalized chapter HTML. Never freeze credentials
        /// into that artifact: login data is read live from `source` when the action runs.
        private static func safeActionVariables(_ variables: [String: String]) -> [String: String] {
            let sensitive = ["token", "secret", "password", "passwd", "authorization", "cookie", "session", "apikey", "api_key", "密钥", "密碼", "密码"]
            var result: [String: String] = [:]
            var byteCount = 0
            for key in variables.keys.sorted() {
                let lower = key.lowercased()
                guard !sensitive.contains(where: lower.contains),
                      let value = variables[key],
                      value.utf8.count <= 16_384,
                      byteCount + key.utf8.count + value.utf8.count <= 65_536 else { continue }
                result[key] = value
                byteCount += key.utf8.count + value.utf8.count
                if result.count == 128 { break }
            }
            return result
        }
    }

    /// Decoded payload of a `ydreview://` review anchor: comment count + review URL + title.
    /// `sourceJS`/`sourceURL` are set instead of `url` for bubbles whose review page is produced
    /// by the source's own JS — see `ReviewTarget`.
    struct ReviewMarker: Equatable {
        let count: String
        let url: String
        let title: String
        let sourceJS: String
        let sourceURL: String
        let actionContext: LegadoSourceActionContext?
        /// A module's comments, by their token (`ReviewTarget.moduleToken`).
        let moduleToken: String

        init(
            count: String,
            url: String,
            title: String,
            sourceJS: String = "",
            sourceURL: String = "",
            actionContext: LegadoSourceActionContext? = nil,
            moduleToken: String = ""
        ) {
            self.count = count
            self.url = url
            self.title = title
            self.sourceJS = sourceJS
            self.sourceURL = sourceURL
            self.actionContext = actionContext
            self.moduleToken = moduleToken
        }
    }

    /// Custom URL scheme used internally to carry a paragraph-review action through the
    /// existing link/attachment pipeline. Never reaches a real network request.
    static let reviewURLScheme = "ydreview"

    /// Whether a chapter shows paragraph-review bubbles — what 閱讀設定 › 段評氣泡 styles,
    /// and so whether that entry is shown. Four forms, the four the renderer draws:
    /// a review link, a `<comment>` marker, a raw `showCmt(` call, and a bubble SVG with
    /// no link at all.
    ///
    /// The reader asks this of the chapter package's content, which is the source's own
    /// output: `<comment>` markers become review links only in the normalized HTML, so
    /// the raw marker has to be recognized here too. Missing it hid the entry for every
    /// iOS-runtime `<comment>` source (起点 qimo: 11 bubbles on 第2章, entry absent).
    ///
    /// The bubble SVG used to be missing as well: the entry was gated on review *links*,
    /// while the renderer draws any SVG `CommentBubbleSVGRecognizer` accepts as a bubble —
    /// so a source whose tap handler was not one this app runs showed bubbles on every
    /// page and no way to restyle them.
    static func containsParagraphReviewLinks(in content: String) -> Bool {
        content.containsMarker("showcmt(", ignoringCase: true)
            || content.containsMarker("\(reviewURLScheme)://", ignoringCase: true)
            || containsCommentMarker(in: content)
    }

    /// Whether `html` carries a `<comment>` marker `rewriteReviewComments` turns into a bubble.
    private static func containsCommentMarker(in html: String) -> Bool {
        guard html.containsMarker("<comment", ignoringCase: true) else { return false }
        let ns = html as NSString
        var found = false
        commentTagRegex.enumerateMatches(in: html, range: NSRange(location: 0, length: ns.length)) { match, _, stop in
            guard let match, commentMarker(inTag: ns.substring(with: match.range)) != nil else { return }
            found = true
            stop.pointee = true
        }
        return found
    }

    // The markup scanners below run several times per chapter over documents that a 段評 source
    // makes hundreds of KB; compiling them per call was a measurable share of that.
    private static let imageTagRegex = try! NSRegularExpression(pattern: #"<img\b[^>]*>"#, options: [.caseInsensitive])
    private static let commentTagRegex = try! NSRegularExpression(pattern: #"<comment\b[^>]*>"#, options: [.caseInsensitive])
    /// A Legado `,{json}` click-config suffix ending at an attribute boundary.
    private static let clickConfigSuffixRegex = try! NSRegularExpression(
        pattern: #",\{(?:[^{}]|\{[^{}]*\})*\}(?=["'>\s])"#
    )
    private static let useHTMLTagRegex = try! NSRegularExpression(pattern: #"</?usehtml\b[^>]*>"#, options: [.caseInsensitive])
    private static let base64PayloadRegex = try! NSRegularExpression(pattern: #";base64,([A-Za-z0-9+/=]{64,})"#)

    /// Rewrites Legado iOS paragraph-review markers into plain anchors the renderer can carry.
    ///
    /// The `paraForiOS` jsLib emits, per paragraph:
    ///   `<comment count="12" onPress="java.showReadingBrowser('<absolute-url>','番茄段评')">`
    /// Relying on an obscure `<comment>` tag (and non-allowlisted `count`/`onPress` attributes)
    /// surviving SwiftSoup round-trips is fragile, so we convert each marker into:
    ///   `<a href="ydreview://r?d=<base64url(JSON{c,u,t})>" class="yd-review">12</a>`
    /// Anchors and their `href` are always preserved and `href` is in the builder allowlist.
    /// Idempotent: a string with no `<comment …>` markers is returned unchanged.
    static func rewriteReviewComments(_ html: String, reviewContext: LegadoReviewContext? = nil) -> String {
        guard html.containsMarker("<comment", ignoringCase: true) else { return html }

        let ns = html as NSString
        let matches = commentTagRegex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return html }

        var result = ""
        var cursor = 0
        var converted = 0
        var failed = 0
        var firstFailedTag = ""
        for match in matches {
            let range = match.range
            result += ns.substring(with: NSRange(location: cursor, length: range.location - cursor))
            let tag = ns.substring(with: range)
            if let anchor = anchorMarkup(forCommentTag: tag, context: reviewContext) {
                converted += 1
                result += anchor
            } else {
                failed += 1
                if firstFailedTag.isEmpty {
                    firstFailedTag = tag
                }
                result += tag
            }
            cursor = range.location + range.length
        }
        result += ns.substring(from: cursor)
        AppLogger.parse("⟐ reviewRewrite comment", context: [
            "tags": matches.count,
            "converted": converted,
            "failed": failed,
            "outYdreview": result.countMarkers("ydreview://"),
            "failedTag": String(Self.redactedReviewLogSnippet(firstFailedTag).prefix(180))
        ])
        return result
    }

    /// Cleans Legado-specific markup from online chapter HTML *before* it is handed to
    /// SwiftSoup, so the parser doesn't choke on it.
    ///
    /// Legado book sources embed clickable images (illustrations, comment bubbles) as
    /// `<img src="data:image/svg+xml;base64,<B64>,{"type":"img","style":"full"}">`. The
    /// trailing `,{json}` is a Legado convention — a click-config object appended to the URL.
    /// Its inner double-quotes prematurely close the `src` attribute, so an HTML parser
    /// swallows everything up to the next quote as attribute garbage and surfaces the
    /// following tags (`<usehtml>`, `<small>`, body text) as *literal text*. Stripping the
    /// suffix restores a clean data URI and un-breaks parsing of the rest of the chapter.
    ///
    /// Also unwraps `<usehtml>` markers (Legado's "render the inner content as HTML" hint),
    /// which would otherwise survive as unknown elements.
    static func sanitizeOnlineChapterMarkup(
        _ html: String,
        reviewContext: LegadoReviewContext? = nil
    ) -> String {
        var result = rewriteLegadoImageClickConfigs(html, reviewContext: reviewContext)
        result = carryingMediaRequestHeaders(result)

        // Strip `,{…}` click-config suffixes that sit at the very end of an attribute value
        // (immediately followed by a closing quote / tag-end / whitespace). Anchoring on the
        // trailing delimiter keeps prose like "foo,{bar} baz" inside body text untouched.
        if result.containsMarker(",{") {
            let ns = result as NSString
            result = clickConfigSuffixRegex.stringByReplacingMatches(
                in: result,
                range: NSRange(location: 0, length: ns.length),
                withTemplate: ""
            )
        }

        // Unwrap <usehtml>…</usehtml> markers, keeping the inner HTML.
        if result.containsMarker("usehtml", ignoringCase: true) {
            let ns = result as NSString
            result = useHTMLTagRegex.stringByReplacingMatches(
                in: result,
                range: NSRange(location: 0, length: ns.length),
                withTemplate: ""
            )
        }

        return rewriteReviewComments(result, reviewContext: reviewContext)
    }

    /// Replaces long base64 `data:` URI payloads with short placeholder tokens so heavy
    /// whole-document processing runs on a few KB of structure instead of hundreds of KB.
    ///
    /// A 段評-heavy 起点 chapter is ~275KB of inline base64 SVG (96 bubbles); `SwiftSoup.parse`
    /// degrades badly on inputs that size and effectively hangs (`⟐ swiftSoup start` with no
    /// `done`). The payloads are opaque to structural parsing, so we lift them out, parse the
    /// slimmed HTML, then restore. Pair with `restoreDataURIPayloads` AFTER parsing.
    ///
    /// Tokens use `_` (never a base64 char) plus a counter and trailing `__`, so they can't appear
    /// inside any remaining base64, can't prefix-collide with each other, are plain ASCII (SwiftSoup
    /// never escapes them), and won't occur in book prose.
    static func extractDataURIPayloads(_ html: String) -> (slimmed: String, restore: [(token: String, payload: String)]) {
        guard html.containsMarker(";base64,") else { return (html, []) }

        let ns = html as NSString
        let matches = base64PayloadRegex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return (html, []) }

        var restore: [(token: String, payload: String)] = []
        var result = ""
        var cursor = 0
        for (i, match) in matches.enumerated() {
            let payloadRange = match.range(at: 1)
            result += ns.substring(with: NSRange(location: cursor, length: payloadRange.location - cursor))
            let token = "__YD_B64_\(i)__"
            restore.append((token: token, payload: ns.substring(with: payloadRange)))
            result += token
            cursor = payloadRange.location + payloadRange.length
        }
        result += ns.substring(from: cursor)
        return (result, restore)
    }

    /// Restores payloads lifted by `extractDataURIPayloads`.
    ///
    /// One pass over the text: a token is `__YD_B64_<n>__`, so the scan looks for the prefix,
    /// reads the number, and copies that payload in. Replacing token by token instead re-walked
    /// the whole document once per bubble — 120 passes over 450KB on a 光遇 chapter, ~140ms,
    /// and the same again inside the DOM variant below.
    static func restoreDataURIPayloads(_ html: String, restore: [(token: String, payload: String)]) -> String {
        guard !restore.isEmpty else { return html }
        return restoringDataURITokens(in: html, payloads: payloadsByToken(restore))
    }

    private static let dataURITokenPrefix = "__YD_B64_"

    private static func payloadsByToken(_ restore: [(token: String, payload: String)]) -> [String: String] {
        Dictionary(restore.map { ($0.token, $0.payload) }, uniquingKeysWith: { first, _ in first })
    }

    /// `text` with every `__YD_B64_<n>__` token that `payloads` knows replaced by its payload.
    /// Unknown tokens are left as they are.
    private static func restoringDataURITokens(in text: String, payloads: [String: String]) -> String {
        guard var tokenRange = text.rangeOfMarker(dataURITokenPrefix) else { return text }
        var result = ""
        result.reserveCapacity(text.utf8.count + payloads.values.reduce(0) { $0 + $1.utf8.count })
        var cursor = text.startIndex
        repeat {
            // The token ends at the first "__" after its prefix; the number in between is ASCII digits.
            var end = tokenRange.upperBound
            while end < text.endIndex, text[end].isASCII, text[end].isNumber {
                end = text.index(after: end)
            }
            let closing = text.index(end, offsetBy: 2, limitedBy: text.endIndex) ?? text.endIndex
            if end > tokenRange.upperBound, text[end..<closing] == "__",
               let payload = payloads[String(text[tokenRange.lowerBound..<closing])] {
                result += text[cursor..<tokenRange.lowerBound]
                result += payload
                cursor = closing
            } else {
                result += text[cursor..<tokenRange.upperBound]
                cursor = tokenRange.upperBound
            }
            guard let next = text.rangeOfMarker(dataURITokenPrefix, from: cursor) else { break }
            tokenRange = next
        } while true
        result += text[cursor..<text.endIndex]
        return result
    }

    /// Character count of `content` with long base64 data-URI payloads excluded — its "prose"
    /// length. 段評-heavy chapters carry 100s of KB of legitimate inline base64 SVG bubbles (a 起点
    /// 大热章节 is 260KB+, almost all bubbles); that bulk must NOT count toward heuristics that flag
    /// over-long content as a multi-chapter merge, or the chapter gets endlessly re-fetched.
    static func lengthExcludingBase64Payloads(_ content: String) -> Int {
        let ns = content as NSString
        guard content.containsMarker(";base64,") else { return ns.length }
        let matches = base64PayloadRegex.matches(in: content, range: NSRange(location: 0, length: ns.length))
        let payloadChars = matches.reduce(0) { $0 + $1.range(at: 1).length }
        return ns.length - payloadChars
    }

    /// Restores `extractDataURIPayloads` tokens directly inside a parsed SwiftSoup `Document` — used
    /// when the slimmed HTML was parsed (so SwiftSoup didn't choke on the base64) but downstream
    /// consumers read the DOM, not a re-serialized string. Only `src`/`href` attributes carrying a
    /// token are touched, and a quick map keys the lookup by token.
    static func restoreDataURIPayloads(in document: Document, restore: [(token: String, payload: String)]) {
        guard !restore.isEmpty else { return }
        let payloads = payloadsByToken(restore)
        let elements = (try? document.select("[src], [href]").array()) ?? []
        for element in elements {
            for attr in ["src", "href", "xlink:href"] {
                guard let value = try? element.attr(attr),
                      value.containsMarker(dataURITokenPrefix) else { continue }
                _ = try? element.attr(attr, restoringDataURITokens(in: value, payloads: payloads))
            }
        }
    }

    /// Keep the owning source even when a fork emits a ready-made browser URL.
    /// Authentication must be read on tap, not embedded in persisted chapter HTML.
    private static func sourceBrowserTarget(
        url: String, title: String, context: LegadoReviewContext?
    ) -> ReviewTarget {
        guard let context, !context.sourceURL.isEmpty,
              let arguments = try? JSONSerialization.data(withJSONObject: [url, title]),
              let json = String(data: arguments, encoding: .utf8) else {
            return ReviewTarget(url: url, title: title)
        }
        let script = "java.startBrowser.apply(java,\(json))"
        return ReviewTarget(
            url: url, title: title, sourceJS: script, sourceURL: context.sourceURL,
            actionContext: context.actionContext(script: script, result: "")
        )
    }

    /// A `<comment>` marker's count and the page its handler opens, or nil when the tag is
    /// not one the reader can turn into a bubble.
    private static func commentMarker(inTag tag: String) -> (count: String, url: String, title: String)? {
        guard let count = firstCapture(in: tag, pattern: #"count\s*=\s*"([^"]*)""#),
              let args = showReadingBrowserArgs(in: tag)
        else { return nil }
        let url = unescapeHTMLEntities(args.url)
        guard !url.isEmpty else { return nil }
        return (count, url, unescapeHTMLEntities(args.title))
    }

    private static func anchorMarkup(forCommentTag tag: String, context: LegadoReviewContext?) -> String? {
        guard let (count, url, title) = commentMarker(inTag: tag) else { return nil }
        let target = sourceBrowserTarget(url: url, title: title, context: context)
        guard let href = reviewHref(
            count: count, url: target.url, title: target.title,
            sourceJS: target.sourceJS, sourceURL: target.sourceURL,
            actionContext: target.actionContext
        ) else { return nil }
        return "<a href=\"\(href)\" class=\"yd-review\">\(escapeHTML(count))</a>"
    }

    /// Decodes a `ydreview://` href back into its comment count, review URL, and title.
    static func decodeReviewHref(_ href: String) -> ReviewMarker? {
        guard href.hasPrefix("\(reviewURLScheme)://") else { return nil }
        guard let dRange = href.range(of: "d=") else { return nil }
        let encoded = String(href[dRange.upperBound...])
        guard let data = base64URLDecode(encoded),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: String]
        else { return nil }
        let url = obj["u"] ?? ""
        let sourceJS = obj["j"] ?? ""
        let actionContext: LegadoSourceActionContext? = obj["x"].flatMap { encoded in
            guard let contextData = base64URLDecode(encoded) else { return nil }
            return try? JSONDecoder().decode(LegadoSourceActionContext.self, from: contextData)
        }
        let moduleToken = obj["m"] ?? ""
        // A marker is meaningful with a ready URL, a source-JS action to run, or a module's comments.
        guard !url.isEmpty || !sourceJS.isEmpty || !moduleToken.isEmpty else { return nil }
        return ReviewMarker(
            count: obj["c"] ?? "",
            url: url,
            title: obj["t"] ?? "",
            sourceJS: sourceJS,
            sourceURL: obj["s"] ?? "",
            actionContext: actionContext,
            moduleToken: moduleToken
        )
    }

    /// Convenience wrapper producing a `ReviewTarget` for sheet presentation.
    static func reviewTarget(fromHref href: String) -> ReviewTarget? {
        guard let marker = decodeReviewHref(href) else { return nil }
        return ReviewTarget(
            url: marker.url,
            title: marker.title,
            sourceJS: marker.sourceJS,
            sourceURL: marker.sourceURL,
            actionContext: marker.actionContext,
            moduleToken: marker.moduleToken
        )
    }

    /// The href of a bubble or card a module's comments are behind (`BrowserChapterAdditions`): the
    /// same anchor a source's are, naming the comments by `token` in place of a page.
    static func moduleReviewHref(count: String, title: String, token: String) -> String? {
        guard !token.isEmpty,
              let data = try? JSONSerialization.data(withJSONObject: ["c": count, "t": title, "m": token]),
              let encoded = base64URLEncode(data) else { return nil }
        return "\(reviewURLScheme)://r?d=\(encoded)"
    }

    /// Title-level Qidian reviews use the sentinel paragraph ID `-1`. Recognizing the decoded
    /// target lets the chapter normalizer move only that leading bubble into the `<h1>` while
    /// leaving ordinary paragraph and chapter-card images in the body.
    static func isTitleReviewHref(_ href: String) -> Bool {
        guard let marker = decodeReviewHref(href) else { return false }
        if reviewDiagnosticTargetKey(fromAction: marker.sourceJS)?.hasSuffix("/-1") == true {
            return true
        }
        guard let components = URLComponents(string: marker.url) else { return false }
        return components.queryItems?.contains {
            $0.name.caseInsensitiveCompare("paragraphId") == .orderedSame && $0.value == "-1"
        } == true
    }

    /// One source paragraph paired with its optional paragraph-review anchor.
    /// `reviewHref` is the internal `ydreview://` href (decode it for count/title).
    struct ReviewParagraph: Equatable {
        let text: String
        let reviewHref: String?
    }

    /// Parses paragraph-review HTML into an ordered list of `(text, reviewHref)` pairs so the
    /// chapter can render through the normal text layout (indent / spacing / centered title)
    /// instead of re-rendering arbitrary source HTML. Each leaf block (`<div rs-native>` / `<p>`)
    /// becomes one paragraph; the `ydreview://` anchor inside it carries that paragraph's badge.
    ///
    /// Returns an empty array when the HTML has no parseable block structure, letting callers
    /// fall back to plain-text paragraphs.
    static func reviewParagraphs(
        fromHTML html: String,
        excludingLeadingTitle title: String
    ) -> [ReviewParagraph] {
        let rewritten = rewriteReviewComments(html)
        guard let document = try? SwiftSoup.parse(rewritten),
              let body = document.body() else { return [] }

        let container: Element = ((try? body.select("article#reader-content").array())?.first) ?? body
        let blocks = leafParagraphBlocks(in: container)
        guard !blocks.isEmpty else { return [] }

        let titleKey = normalizedTitleKey(title)
        var result: [ReviewParagraph] = []
        for block in blocks {
            // Read the review anchor before stripping it out of the text.
            let reviewHref = firstReviewHref(in: block)
            let text = paragraphText(strippingReviewAnchorsFrom: block)
            if text.isEmpty, reviewHref == nil { continue }
            // Drop a leading heading that merely repeats the chapter title (handled separately).
            if !titleKey.isEmpty, result.count < 6, reviewHref == nil,
               normalizedTitleKey(text) == titleKey {
                continue
            }
            result.append(ReviewParagraph(text: text, reviewHref: reviewHref))
        }
        return result
    }

    /// Block elements that contain no nested block descendant — i.e. the innermost paragraphs.
    private static func leafParagraphBlocks(in container: Element) -> [Element] {
        let blockSelector = "p, div, li, blockquote, h1, h2, h3, h4, h5, h6"
        let candidates = (try? container.select(blockSelector).array()) ?? []
        return candidates.filter { element in
            // SwiftSoup's `select` includes the element itself, so a leaf is a block whose
            // matches are only itself (no other block descendant).
            let nested = (try? element.select(blockSelector).array()) ?? []
            return !nested.contains { $0 !== element }
        }
    }

    private static func firstReviewHref(in element: Element) -> String? {
        let anchors = (try? element.select("a[href]").array()) ?? []
        for anchor in anchors {
            let href = (try? anchor.attr("href")) ?? ""
            if href.hasPrefix("\(reviewURLScheme)://"), decodeReviewHref(href) != nil {
                return href
            }
        }
        return nil
    }

    /// Plain text of a block with its `ydreview://` badge anchors removed (so the count digits
    /// don't leak into the paragraph text). Mutates `element`; callers pass a throwaway parse tree.
    private static func paragraphText(strippingReviewAnchorsFrom element: Element) -> String {
        let anchors = (try? element.select("a[href]").array()) ?? []
        for anchor in anchors {
            let href = (try? anchor.attr("href")) ?? ""
            if href.hasPrefix("\(reviewURLScheme)://") {
                try? anchor.remove()
            }
        }
        return displayText(fromHTMLFragment: (try? element.html()) ?? "")
    }

    // Legado forks use several equivalent browser entry points for paragraph
    // reviews. 书山 v5.33 emits `startBrowser` on iOS and `startBrowserDp`
    // under its QingRead branch; older sources use `showReadingBrowser` or
    // `showCmt`. They all carry the same (url, optional title) payload.
    private static let browserEntryArgsRegex = try! NSRegularExpression(
        pattern: #"(?:showReadingBrowser|showCmt|startBrowser(?:Dp)?)\(\s*'([^']*)'(?:\s*,\s*'([^']*)')?\s*\)"#,
        options: [.caseInsensitive]
    )

    private static func showReadingBrowserArgs(in tag: String) -> (url: String, title: String)? {
        let regex = browserEntryArgsRegex
        let ns = tag as NSString
        guard let m = regex.firstMatch(in: tag, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2
        else { return nil }
        let title = (m.numberOfRanges >= 3 && m.range(at: 2).location != NSNotFound)
            ? ns.substring(with: m.range(at: 2))
            : ""
        return (ns.substring(with: m.range(at: 1)), title)
    }

    private static func rewriteLegadoImageClickConfigs(
        _ html: String,
        reviewContext: LegadoReviewContext?
    ) -> String {
        guard html.containsMarker("<img", ignoringCase: true),
              html.containsMarker(",{")
                || html.containsMarker("onclick", ignoringCase: true)
                || html.containsMarker("onpress", ignoringCase: true)
        else { return html }

        let ns = html as NSString
        let matches = imageTagRegex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return html }

        var result = ""
        var cursor = 0
        var reviewImages = 0
        var cleanedOnly = 0
        for match in matches {
            let range = match.range
            result += ns.substring(with: NSRange(location: cursor, length: range.location - cursor))
            let tag = ns.substring(with: range)
            let rewritten = rewriteLegadoImageTag(tag, reviewContext: reviewContext)
            if rewritten.containsMarker("yd-review-image", ignoringCase: true) {
                reviewImages += 1
            } else if rewritten != tag {
                cleanedOnly += 1
            }
            result += rewritten
            cursor = range.location + range.length
        }
        result += ns.substring(from: cursor)
        if reviewImages > 0 || cleanedOnly > 0 {
            AppLogger.parse("⟐ reviewRewrite image", context: [
                "source": reviewContext?.sourceName ?? "",
                "imgTags": matches.count,
                "reviewImages": reviewImages,
                "cleanedOnly": cleanedOnly,
                "outYdreview": result.countMarkers("ydreview://")
            ])
        }
        return result
    }

    private static func rewriteLegadoImageTag(
        _ tag: String,
        reviewContext: LegadoReviewContext?
    ) -> String {
        guard let configMatch = legadoClickConfigMatch(in: tag) else {
            return rewriteImageHandlerTag(tag, reviewContext: reviewContext)
        }
        let ns = tag as NSString
        let suffix = ns.substring(with: configMatch.range)
        var cleanedTag = tag
        if let range = Range(configMatch.range, in: cleanedTag) {
            cleanedTag.removeSubrange(range)
        }

        let authoredClickStyle = legadoClickStyle(fromConfigSuffix: suffix)
        let clickStyle = authoredClickStyle?.lowercased()
        let imageSource = firstCapture(
            in: tag,
            pattern: #"\bsrc\s*=\s*[\"']([^\"']*)[\"']"#
        ).map(unescapeHTMLEntities) ?? ""

        // Honor the click-config `style:"text"` directive: render the bubble inline at text size
        // (a small icon at the line end) instead of the SVG's intrinsic 180×144. We carry it as a
        // marker attribute the renderer reads — the suffix itself must be stripped so SwiftSoup's
        // `src` parsing doesn't choke on its inner quotes.
        if clickStyle == "text" {
            cleanedTag = markImageStyle(cleanedTag, authoredClickStyle == "TEXT" ? "TEXT" : "text")
        }

        // Same reason, different payload: a Legado `headers` option belongs to the image's own
        // request (a CDN wanting its own Referer), and deleting the suffix threw it away. Move it
        // onto the src as a fragment instead — see `OnlineImageRequestOptions`.
        cleanedTag = carryingImageRequestHeaders(
            cleanedTag,
            headers: OnlineImageRequestOptions.headers(fromOptionSuffix: suffix)
        )

        let isQidianFullReview = clickStyle == "full" && isQidianSource(reviewContext)

        // 起点中文的神评是 a bare `<svg><text>…</text></svg>` with `style:"FULL"`. It has no
        // intrinsic coordinate system, so WebKit falls back to a 240×120 image and the text
        // overflows its line box. Normalize only this source's malformed god-review payload;
        // other sources' FULL SVGs must keep their authored dimensions and layout.
        if isQidianFullReview {
            cleanedTag = normalizeQidianGodReviewImage(cleanedTag)
        }

        guard let action = legadoClickAction(fromConfigSuffix: suffix),
              let target = reviewTarget(
                forLegadoAction: action,
                context: reviewContext,
                sourceResult: imageSource,
                // The original app uses `click`, while compatible Android forks also emit the
                // image tap handler as `js`. Only a single function call is executable here:
                // arbitrary URL-transform snippets remain render-only and never reach the
                // source runtime on tap.
                allowsSourceJSFallback: legadoAllowsSourceActionFallback(
                    configSuffix: suffix,
                    action: action
                )
              ),
              let href = reviewHref(
                count: "",
                url: target.url,
                title: target.title,
                sourceJS: target.sourceJS,
                sourceURL: target.sourceURL,
                actionContext: target.actionContext
            )
        // A FULL picture that opens nothing is still one on a line of its own.
        else { return clickStyle == "full" ? markImageStyle(cleanedTag, "full") : cleanedTag }

        // Keep FULL as inline HTML through newline normalization. Injecting a `<div>` here made
        // newline-based Legado chapters look as if they already had authored block structure, so
        // `wrapNewlineParagraphsIfNeeded` skipped every prose `<p>` as soon as a chapter contained
        // a hot-review, author, or chapter-discussion card. The AST converter consumes this exact
        // marker later and emits a render block, preserving Sigma/MD3's standalone-card behavior
        // without changing how the source's prose structure is detected.
        let reviewStyle = clickStyle == "full" ? " data-yd-review-style=\"full\"" : ""
        return "<a href=\"\(href)\" class=\"yd-review-image\"\(reviewStyle)>\(cleanedTag)</a>"
    }

    /// The iOS-runtime form of the same tap contract: the handler sits on the image itself —
    /// `<img src="data:…svg" onClick="java.startBrowser('<url>','起点段评')"/>` — exactly as it
    /// sits on a `<comment>` marker, instead of in a Legado `,{"click":…}` suffix. 起点 qimo's
    /// `qidianggetCommentsIOS` builds its 熱評 and 本章讨论 cards this way; with no rewrite the
    /// card rendered as a bare picture and a tap opened the image preview.
    ///
    /// The markup carries no `style`. Those cards are what the Android branch of the same
    /// source marks `FULL`, so anything that is not a bubble becomes a block: left inline, a
    /// 熱評 card shares its paragraph's last line box and the line holding that paragraph's
    /// bubble is justified across the column.
    private static func rewriteImageHandlerTag(
        _ tag: String,
        reviewContext: LegadoReviewContext?
    ) -> String {
        guard let handler = firstCapture(
            in: tag,
            pattern: #"\bon(?:click|press)\s*=\s*"([^"]*)""#
        ) ?? firstCapture(
            in: tag,
            pattern: #"\bon(?:click|press)\s*=\s*'([^']*)'"#
        ) else { return tag }
        let action = unescapeHTMLEntities(handler).trimmingCharacters(in: .whitespacesAndNewlines)
        let imageSource = firstCapture(
            in: tag,
            pattern: #"\bsrc\s*=\s*[\"']([^\"']*)[\"']"#
        ).map(unescapeHTMLEntities) ?? ""

        let target: ReviewTarget?
        if let args = showReadingBrowserArgs(in: action) {
            let url = unescapeHTMLEntities(args.url)
            target = url.isEmpty
                ? nil
                : sourceBrowserTarget(url: url, title: unescapeHTMLEntities(args.title), context: reviewContext)
        } else {
            target = reviewTarget(
                forLegadoAction: action,
                context: reviewContext,
                sourceResult: imageSource,
                allowsSourceJSFallback: isSourceFunctionCall(action)
            )
        }
        guard let target,
              let href = reviewHref(
                count: "",
                url: target.url,
                title: target.title,
                sourceJS: target.sourceJS,
                sourceURL: target.sourceURL,
                actionContext: target.actionContext
              )
        else { return tag }

        let isBubble = CommentBubbleSVGRecognizer.recognize(src: imageSource, svgContent: nil) != nil
        let reviewStyle = isBubble ? "" : " data-yd-review-style=\"full\""
        return "<a href=\"\(href)\" class=\"yd-review-image\"\(reviewStyle)>\(tag)</a>"
    }

    private static func isQidianSource(_ context: LegadoReviewContext?) -> Bool {
        guard let context else { return false }
        return context.sourceName.contains("起点")
            || context.sourceName.contains("起點")
            || context.sourceURL.localizedCaseInsensitiveContains("qidian")
    }

    private static func normalizeQidianGodReviewImage(_ tag: String) -> String {
        guard let srcRegex = try? NSRegularExpression(
            pattern: #"\bsrc\s*=\s*[\"']([^\"']*)[\"']"#,
            options: .caseInsensitive
        ) else { return tag }
        let tagNSString = tag as NSString
        guard let srcMatch = srcRegex.firstMatch(
            in: tag,
            range: NSRange(location: 0, length: tagNSString.length)
        ),
        let srcRange = Range(srcMatch.range(at: 1), in: tag) else { return tag }

        let src = String(tag[srcRange])
        let prefix = "data:image/svg+xml;base64,"
        guard src.lowercased().hasPrefix(prefix) else { return tag }
        let payload = String(src.dropFirst(prefix.count))
        guard let data = Data(base64Encoded: payload, options: .ignoreUnknownCharacters),
              let svg = String(data: data, encoding: .utf8),
              let svgTagRange = svg.range(of: #"<svg\b[^>]*>"#, options: .regularExpression),
              let textRegex = try? NSRegularExpression(
                  pattern: #"<text\b[^>]*>(.*?)</text>"#,
                  options: [.caseInsensitive, .dotMatchesLineSeparators]
              ) else { return tag }

        let rootTag = String(svg[svgTagRange])
        let rootAttributes = rootTag.lowercased()
        guard !rootAttributes.contains("width=")
                && !rootAttributes.contains("height=")
                && !rootAttributes.contains("viewbox=") else { return tag }

        let svgNSString = svg as NSString
        let textMatches = textRegex.matches(
            in: svg,
            range: NSRange(location: 0, length: svgNSString.length)
        )
        guard textMatches.count == 1,
              let textRange = Range(textMatches[0].range(at: 1), in: svg) else { return tag }

        let text = String(svg[textRange])
            .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return tag }

        var body = svg
        body.removeSubrange(svgTagRange)
        body = body.replacingOccurrences(of: "</svg>", with: "", options: [.caseInsensitive])
        body = body.replacingOccurrences(of: #"<text\b[^>]*>.*?</text>"#, with: "", options: [.regularExpression, .caseInsensitive])
        guard body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return tag }

        let maxCharsPerLine = 28
        let characters = Array(text)
        var lines: [String] = []
        for start in stride(from: 0, to: characters.count, by: maxCharsPerLine) {
            lines.append(String(characters[start..<min(start + maxCharsPerLine, characters.count)]))
        }

        let width = 720
        let lineHeight = 32
        let height = lines.count * lineHeight + 24
        let textNodes = lines.enumerated().map { index, line in
            let y = 18 + (index + 1) * lineHeight
            return "<text x=\"12\" y=\"\(y)\" font-size=\"24\" fill=\"#666\">\(xmlEscaped(line))</text>"
        }.joined()
        // The card carries no heading, so it names its kind for `ReviewCardContent`.
        let kindHint = "\(ReviewCardContent.kindHintAttribute)=\"\(ReaderCommentCardKind.hotComment.rawValue)\""
        // A comment the source cut keeps its full text (`ReviewCardFullText`) through the rebuild.
        let fullTexts = rootTag.range(of: #"\s\#(ReviewCardFullText.attribute)="[^"]*""#, options: .regularExpression)
            .map { String(rootTag[$0]) } ?? ""
        let normalizedSVG = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(width)\" height=\"\(height)\" viewBox=\"0 0 \(width) \(height)\" \(kindHint)\(fullTexts)>\(textNodes)</svg>"
        let normalizedSource = prefix + Data(normalizedSVG.utf8).base64EncodedString()

        var normalizedTag = tag
        normalizedTag.replaceSubrange(srcRange, with: normalizedSource)
        return normalizedTag
    }

    private static func xmlEscaped(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    /// Extracts the `style` field from a Legado `,{json}` click-config suffix (e.g. "text" / "FULL").
    private static func legadoClickStyle(fromConfigSuffix suffix: String) -> String? {
        guard let object = legadoClickConfigObject(fromConfigSuffix: suffix),
              let value = object["style"] as? String
        else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Parses a Legado `,{json}` click-config suffix into a dictionary, tolerating the
    /// single-quoted keys/values some sources emit. 起點/企點 段評 bubbles use strict JSON
    /// (`{"js":"showCmt('u' )","style":"text"}`), but the 本章说 config wraps `endclick`'s
    /// double-quoted `js` value in single-quoted siblings
    /// (`{'style':'FULL','type':'qd',"js":"showCmt('u','本章说' )"}`), which is invalid strict
    /// JSON — so the tap was silently dropped. GSON (Legado on Android) accepts the lenient
    /// form; we try strict JSON first, then normalize single-quoted tokens and retry.
    static func legadoClickConfigObject(fromConfigSuffix suffix: String) -> [String: Any]? {
        var json = suffix.trimmingCharacters(in: .whitespacesAndNewlines)
        if json.hasPrefix(",") { json.removeFirst() }
        json = json.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = json.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return object
        }
        guard let data = normalizeSingleQuotedJSON(json).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return nil }
        return object
    }

    /// Rewrites a JS-object-literal-ish string into strict JSON by converting single quotes that
    /// *delimit* a token into double quotes. Quotes inside an already double-quoted string are left
    /// untouched (so `showCmt('u','本章说' )` survives intact), and a stray double quote inside a
    /// converted single-quoted token is escaped.
    private static func normalizeSingleQuotedJSON(_ input: String) -> String {
        var out = ""
        out.reserveCapacity(input.count + 8)
        var inDouble = false
        var inSingle = false
        var prevBackslash = false
        for ch in input {
            if inDouble {
                out.append(ch)
                if ch == "\"" && !prevBackslash { inDouble = false }
                prevBackslash = (ch == "\\" && !prevBackslash)
            } else if inSingle {
                if ch == "'" && !prevBackslash {
                    inSingle = false
                    out.append("\"")
                    prevBackslash = false
                } else if ch == "\"" {
                    out.append("\\\"")
                    prevBackslash = false
                } else {
                    out.append(ch)
                    prevBackslash = (ch == "\\" && !prevBackslash)
                }
            } else if ch == "\"" {
                inDouble = true
                out.append(ch)
                prevBackslash = false
            } else if ch == "'" {
                inSingle = true
                out.append("\"")
                prevBackslash = false
            } else {
                out.append(ch)
                prevBackslash = false
            }
        }
        return out
    }

    /// Inserts a `data-yd-imgstyle` marker as the first attribute of an `<img>` tag so the
    /// renderer sizes it as a character of the surrounding text (`TEXT` for legado's wide form,
    /// `text` otherwise) or sets it on a line of its own (`full`). Idempotent.
    private static func markImageStyle(_ tag: String, _ style: String) -> String {
        guard tag.range(of: "data-yd-imgstyle", options: .caseInsensitive) == nil,
              let r = tag.range(of: "<img", options: .caseInsensitive)
        else { return tag }
        var result = tag
        result.replaceSubrange(r, with: "<img data-yd-imgstyle=\"\(style)\"")
        return result
    }

    /// Rewrites the tag's `src` so it carries the image's own request headers. No-op when the
    /// option block declared none, which is every image but a handful across the source packs.
    private static func carryingImageRequestHeaders(
        _ tag: String,
        headers: [String: String]
    ) -> String {
        guard !headers.isEmpty,
              let regex = try? NSRegularExpression(
                pattern: #"(\bsrc\s*=\s*["'])([^"']*)(["'])"#,
                options: .caseInsensitive
              )
        else { return tag }
        let ns = tag as NSString
        guard let match = regex.firstMatch(
            in: tag,
            range: NSRange(location: 0, length: ns.length)
        ), match.numberOfRanges >= 4 else { return tag }

        // Deliberately operating on the RAW attribute text: the fragment we append is base64url,
        // so it needs no escaping and appending it leaves whatever entity escaping the source
        // wrote (`&amp;` in a query string) exactly as it was.
        let source = ns.substring(with: match.range(at: 2))
        let encoded = OnlineImageRequestOptions.encoding(src: source, headers: headers)
        guard encoded != source else { return tag }
        return ns.replacingCharacters(in: match.range(at: 2), with: encoded)
    }

    private static let mediaTagRegex = try! NSRegularExpression(
        pattern: #"<(?:video|audio|source|iframe)\b[^>]*>"#, options: [.caseInsensitive]
    )
    private static let mediaURLAttributeTailRegex = try! NSRegularExpression(
        pattern: #"\b(?:src|poster)\s*=\s*["']([^"']*)$"#, options: [.caseInsensitive]
    )

    /// Moves each `,{json}` option block on a `<video>`/`<audio>`/`<source>` `src` or `poster`,
    /// or an `<iframe>` `src`, onto that URL as an `OnlineImageRequestOptions` fragment, before
    /// the generic suffix strip below would delete it. A media tag can carry two blocks (`src`
    /// and `poster`), so every block is handled, not just the first one the image path looks at.
    static func carryingMediaRequestHeaders(_ html: String) -> String {
        guard html.containsMarker(",{"),
              html.containsMarker("<video", ignoringCase: true)
                || html.containsMarker("<audio", ignoringCase: true)
                || html.containsMarker("<iframe", ignoringCase: true)
        else { return html }
        let ns = html as NSString
        let matches = mediaTagRegex.matches(in: html, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return html }
        var result = ""
        var cursor = 0
        for match in matches {
            result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            result += carryingMediaRequestHeaders(inTag: ns.substring(with: match.range))
            cursor = NSMaxRange(match.range)
        }
        result += ns.substring(from: cursor)
        return result
    }

    private static func carryingMediaRequestHeaders(inTag original: String) -> String {
        var tag = original
        while let config = legadoClickConfigMatch(in: tag) {
            let ns = tag as NSString
            let suffix = ns.substring(with: config.range)
            let before = ns.substring(to: config.range.location)
            let after = ns.substring(from: NSMaxRange(config.range))
            let headers = OnlineImageRequestOptions.headers(fromOptionSuffix: suffix)
            let beforeNS = before as NSString
            guard !headers.isEmpty,
                  let value = mediaURLAttributeTailRegex.firstMatch(
                    in: before, range: NSRange(location: 0, length: beforeNS.length)
                  )
            else {
                tag = before + after
                continue
            }
            let urlRange = value.range(at: 1)
            let url = beforeNS.substring(with: urlRange)
            let encoded = OnlineImageRequestOptions.encoding(src: url, headers: headers)
            tag = beforeNS.replacingCharacters(in: urlRange, with: encoded) + after
        }
        return tag
    }

    private static func legadoClickConfigMatch(in text: String) -> NSTextCheckingResult? {
        let ns = text as NSString
        return clickConfigSuffixRegex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length))
    }

    private static func legadoClickAction(fromConfigSuffix suffix: String) -> String? {
        guard let object = legadoClickConfigObject(fromConfigSuffix: suffix) else { return nil }
        // Legado-E / MD3-compatible sources use `click` or `action`; older source
        // helpers targeting the original/"light reading" runtime use `js` for the
        // same image tap contract. The caller applies a strict function-call gate
        // before any value is handed back to the source runtime.
        for key in ["click", "action", "js"] {
            if let value = object[key] as? String {
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }

    private static func legadoAllowsSourceActionFallback(
        configSuffix suffix: String,
        action: String
    ) -> Bool {
        guard isSourceFunctionCall(action),
              let object = legadoClickConfigObject(fromConfigSuffix: suffix)
        else { return false }
        if ["click", "action"].contains(where: {
            ((object[$0] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines) == action
        }) {
            return true
        }
        // `js` is normally UrlOption's render transform. Fork-authored paragraph
        // review images also put these established tap calls there; keep that
        // bounded set without treating arbitrary image transforms as taps.
        // Opening a browser page is never a transform — it returns no URL — so a `js`
        // that does it can only mean the tap: 起点读书qm's 彩蛋 covers carry
        // `"js":"java.startBrowser('<share page>','彩蛋视频')"` under "点击上方图片播放".
        return [
            "showCmt", "androidshowCmt", "showChapterComments",
            "androidshowChapterComments", "createSvg",
            "startBrowser", "showBrowser",
        ].contains { legadoFunctionArgs(named: $0, in: action) != nil }
    }

    private static func reviewTarget(
        forLegadoAction action: String,
        context: LegadoReviewContext?,
        sourceResult: String = "",
        allowsSourceJSFallback: Bool = false
    ) -> ReviewTarget? {
        let trimmed = action.trimmingCharacters(in: .whitespacesAndNewlines)
        var sourceActionTitle: String?
        if let args = legadoFunctionArgs(named: "showCmt", in: trimmed)
            ?? legadoFunctionArgs(named: "androidshowCmt", in: trimmed) {
            // Aggregated sources can emit `showCmt(url, source, ...)`: arg[0] is already the
            // comment-page URL. Handle URL-shaped args before the numeric Qidian signature.
            if let url = absoluteReviewURL(from: args.first) {
                let sources = args.count >= 2 ? cleanLegadoArgument(args[1]) : ""
                return sourceBrowserTarget(url: url, title: sources.isEmpty ? "段評" : "\(sources)段評", context: context)
            }
            if args.count >= 2 {
                let authoredTitle = cleanLegadoArgument(args[1])
                if !authoredTitle.isEmpty, !isIntegerLegadoArgument(authoredTitle) {
                    sourceActionTitle = authoredTitle
                }
            }
        }

        if let args = legadoFunctionArgs(named: "showChapterComments", in: trimmed)
            ?? legadoFunctionArgs(named: "androidshowChapterComments", in: trimmed) {
            if let url = absoluteReviewURL(from: args.first) {
                let sources = args.count >= 2 ? cleanLegadoArgument(args[1]) : ""
                return sourceBrowserTarget(url: url, title: sources.isEmpty ? "本章討論" : "\(sources)本章討論", context: context)
            }
            sourceActionTitle = "本章討論"
        }

        // Legado never special-cases the click action: it evaluates the click-config JS in the
        // source's own runtime and lets the source decide what to open (`java.showBrowser`). The
        // named handlers above only exist because those URLs can be derived statically, which is
        // cheaper. Everything else is still a real, tappable review — 同人小说网's 段評 bubbles are
        // `createSvg(bid,cid,pid,count,nano)`, a jsLib call that signs its own URL with the user's
        // shared token, so nothing here could reconstruct it. Returning nil dropped all 67 bubbles
        // per chapter: not tappable, and — because the 氣泡設定 entry is gated on the chapter
        // carrying review links — the bubble settings screen never appeared either.
        if allowsSourceJSFallback,
           let context,
           !trimmed.isEmpty,
           trimmed.count <= 16_384 {
            let actionContext = context.actionContext(script: trimmed, result: sourceResult)
            return ReviewTarget(
                url: "",
                title: sourceActionTitle
                    ?? (trimmed.localizedCaseInsensitiveContains("chapter") ? "本章討論" : "段評"),
                sourceJS: trimmed,
                sourceURL: context.sourceURL,
                actionContext: actionContext
            )
        }

        return nil
    }

    private static func usesShushanCommentRuntime(_ context: LegadoReviewContext?) -> Bool {
        guard let name = context?.sourceName else { return false }
        return name.contains("书山") || name.contains("書山")
    }

    /// Whether an action is a bare source-function call (`name(args…)`) we can hand back to the
    /// source's runtime. Keeps arbitrary click-config junk — URLs, statements, empty strings —
    /// from being sent to `eval`-adjacent evaluation.
    private static func isSourceFunctionCall(_ action: String) -> Bool {
        guard action.count <= 512, !action.contains("\n"), action.hasSuffix(")") else { return false }
        return action.range(
            of: #"^[A-Za-z_$][A-Za-z0-9_$.]*\s*\(.*\)$"#,
            options: .regularExpression
        ) != nil
    }

    private enum QidianReviewKind {
        case paragraph
        case chapter
    }

    private static func qidianReviewTarget(
        kind: QidianReviewKind,
        bookId: String,
        chapterId: String,
        paragraphId: String?,
        context: LegadoReviewContext?
    ) -> ReviewTarget? {
        let cleanBookId = cleanLegadoArgument(bookId)
        let cleanChapterId = cleanLegadoArgument(chapterId)
        let cleanParagraphId = paragraphId.map(cleanLegadoArgument)
        guard !cleanBookId.isEmpty, !cleanChapterId.isEmpty else { return nil }

        if usesShaziQidianEndpoint(context) {
            let path = kind == .paragraph ? "/comments" : "/chapterComments"
            let url = buildURL(
                base: "https://sb.shazi.tk",
                path: path,
                queryItems: [
                    URLQueryItem(name: "bookId", value: cleanBookId),
                    URLQueryItem(name: "chapterId", value: cleanChapterId)
                ] + (kind == .paragraph ? [
                    URLQueryItem(name: "paragraphId", value: cleanParagraphId ?? "")
                ] : [])
            )
            return ReviewTarget(
                url: url,
                title: kind == .paragraph ? "起點段評" : "本章討論"
            )
        }

        // For proxy Qidian servers (shenmoxs.top, qd.doubi.tk, etc.),
        // use their own /comments endpoint instead of the dead api-x.shrtxs.cn.
        if let sourceURL = context?.sourceURL,
           !sourceURL.isEmpty,
           !sourceURL.contains("m.qidian.com"),
           !isQidianSource(context) {
            let path = kind == .paragraph ? "/comments" : "/chapterComments"
            var items = [
                URLQueryItem(name: "bookId", value: cleanBookId),
                URLQueryItem(name: "chapterId", value: cleanChapterId)
            ]
            if kind == .paragraph {
                items.append(URLQueryItem(name: "paragraphId", value: cleanParagraphId ?? ""))
            }
            let url = buildURL(base: sourceURL, path: path, queryItems: items)
            return ReviewTarget(
                url: url,
                title: kind == .paragraph ? "起點段評" : "本章討論"
            )
        }

        var items = [
            URLQueryItem(name: "bookId", value: cleanBookId),
            URLQueryItem(name: "chapterId", value: cleanChapterId)
        ]
        if kind == .paragraph {
            items.append(URLQueryItem(name: "paragraphId", value: cleanParagraphId ?? ""))
        }
        let token = sourceVariableValue("token", context: context)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let token, !token.isEmpty {
            items.append(URLQueryItem(name: "token", value: token))
        }
        let url = buildURL(base: "https://api-x.shrtxs.cn/qidth", path: "/", queryItems: items)
        return ReviewTarget(
            url: url,
            title: kind == .paragraph ? "起點段評" : "本章討論"
        )
    }

    private static func usesShaziQidianEndpoint(_ context: LegadoReviewContext?) -> Bool {
        guard let context else { return false }
        return context.sourceName.contains("企點")
            || context.sourceName.contains("企点")
            || context.sourceURL.contains("m.qidian.com")
    }

    private static func legadoFunctionArgs(named name: String, in action: String) -> [String]? {
        guard let regex = RuleEngine.cachedRegex(
            pattern: #"\b\#(name)\s*\(([\s\S]*)\)\s*;?\s*$"#,
            options: [.caseInsensitive]
        ) else { return nil }
        let ns = action as NSString
        guard let match = regex.firstMatch(in: action, range: NSRange(location: 0, length: ns.length)),
              match.numberOfRanges >= 2
        else { return nil }
        let argsText = ns.substring(with: match.range(at: 1))
        return splitLegadoArguments(argsText)
    }

    private static func splitLegadoArguments(_ text: String) -> [String] {
        var args: [String] = []
        var current = ""
        var quote: Character?
        var isEscaped = false

        for ch in text {
            if isEscaped {
                current.append(ch)
                isEscaped = false
                continue
            }
            if ch == "\\" {
                current.append(ch)
                isEscaped = true
                continue
            }
            if let activeQuote = quote {
                current.append(ch)
                if ch == activeQuote { quote = nil }
                continue
            }
            if ch == "'" || ch == "\"" {
                quote = ch
                current.append(ch)
                continue
            }
            if ch == "," {
                args.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                current = ""
                continue
            }
            current.append(ch)
        }

        let tail = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { args.append(tail) }
        return args
    }

    private static func cleanLegadoArgument(_ value: String) -> String {
        var trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.count >= 2,
           let first = trimmed.first,
           let last = trimmed.last,
           (first == "'" && last == "'") || (first == "\"" && last == "\"") {
            trimmed.removeFirst()
            trimmed.removeLast()
        }
        return trimmed
    }

    private static func absoluteReviewURL(from value: String?) -> String? {
        guard let value else { return nil }
        var url = cleanLegadoArgument(value)
        if !(url.hasPrefix("http://") || url.hasPrefix("https://")),
           let decoded = url.removingPercentEncoding,
           decoded.hasPrefix("http://") || decoded.hasPrefix("https://") {
            url = decoded
        }
        return (url.hasPrefix("http://") || url.hasPrefix("https://")) ? url : nil
    }

    /// A 企點 `showCmt` destination, resolved the way the source's own jsLib resolves it:
    /// `const sb = 'https://sb.shazi.tk'; if (!url.includes('http')) url = sb + url`.
    /// An integer argument is 起點's numeric `showCmt(bookId, chapterId, paragraphId, …)`
    /// signature — derived by `qidianReviewTarget`, never concatenated onto a host — and an
    /// absolute URL has already been taken by `absoluteReviewURL` before this is reached.
    private static func shaziReviewURL(
        from value: String?,
        context: LegadoReviewContext?
    ) -> String? {
        guard let value else { return nil }
        let path = cleanLegadoArgument(value)
        guard !path.isEmpty,
              !isIntegerLegadoArgument(path),
              usesShaziQidianEndpoint(context)
        else { return nil }
        return "https://sb.shazi.tk" + (path.hasPrefix("/") ? path : "/" + path)
    }

    private static func isIntegerLegadoArgument(_ value: String) -> Bool {
        let cleaned = cleanLegadoArgument(value)
        guard !cleaned.isEmpty else { return false }
        let digits = cleaned.first == "-" || cleaned.first == "+"
            ? cleaned.dropFirst()
            : cleaned[...]
        return !digits.isEmpty && digits.allSatisfy(\.isNumber)
    }

    private static func sourceVariableValue(
        _ key: String,
        context: LegadoReviewContext?
    ) -> String? {
        guard let json = context?.sourceVariableJSON,
              let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let value = object[key]
        else { return nil }
        if let string = value as? String { return string }
        return "\(value)"
    }

    private static func buildURL(base: String, path: String, queryItems: [URLQueryItem]) -> String {
        let cleanBase = base.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard var components = URLComponents(string: cleanBase + path) else {
            let query = queryItems
                .map { "\($0.name)=\($0.value ?? "")" }
                .joined(separator: "&")
            return cleanBase + path + (query.isEmpty ? "" : "?\(query)")
        }
        components.queryItems = queryItems.filter { ($0.value ?? "").isEmpty == false }
        return components.string ?? cleanBase + path
    }

    private static func reviewHref(
        count: String,
        url: String,
        title: String,
        sourceJS: String = "",
        sourceURL: String = "",
        actionContext: LegadoSourceActionContext? = nil
    ) -> String? {
        guard !url.isEmpty || !sourceJS.isEmpty else { return nil }
        var payload: [String: String] = ["c": count, "u": url, "t": title]
        if !sourceJS.isEmpty {
            payload["j"] = sourceJS
            payload["s"] = sourceURL
            if let actionContext,
               let contextData = try? JSONEncoder().encode(actionContext) {
                payload["x"] = base64URLEncode(contextData)
            }
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let encoded = base64URLEncode(data)
        else { return nil }
        return "\(reviewURLScheme)://r?d=\(encoded)"
    }

    private static func reviewDiagnosticTargetKey(fromAction action: String) -> String? {
        for name in ["showCmt", "androidshowCmt", "createSvg"] {
            guard let args = legadoFunctionArgs(named: name, in: action),
                  args.count >= 3,
                  isIntegerLegadoArgument(args[0]),
                  isIntegerLegadoArgument(args[1]),
                  isIntegerLegadoArgument(args[2])
            else { continue }
            return [
                cleanLegadoArgument(args[0]),
                cleanLegadoArgument(args[1]),
                cleanLegadoArgument(args[2]),
            ].joined(separator: "/")
        }
        return nil
    }

    private static func firstCapture(in text: String, pattern: String) -> String? {
        guard let regex = RuleEngine.cachedRegex(pattern: pattern, options: [.caseInsensitive]) else { return nil }
        let ns = text as NSString
        guard let m = regex.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2
        else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private static func unescapeHTMLEntities(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&amp;", with: "&", options: .caseInsensitive)
            .replacingOccurrences(of: "&lt;", with: "<", options: .caseInsensitive)
            .replacingOccurrences(of: "&gt;", with: ">", options: .caseInsensitive)
            .replacingOccurrences(of: "&quot;", with: "\"", options: .caseInsensitive)
            .replacingOccurrences(of: "&#39;", with: "'", options: .caseInsensitive)
            .replacingOccurrences(of: "&apos;", with: "'", options: .caseInsensitive)
    }

    private static func redactedReviewLogSnippet(_ text: String) -> String {
        text
            .replacingOccurrences(
                of: #"(?i)(token=)[^'&"\s)]+"#,
                with: "$1<redacted>",
                options: .regularExpression
            )
            .replacingOccurrences(
                of: #"(?i)("token"\s*:\s*")[^"]+""#,
                with: "$1<redacted>\"",
                options: .regularExpression
            )
    }

    private static func base64URLEncode(_ data: Data) -> String? {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func base64URLDecode(_ string: String) -> Data? {
        var s = string
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let remainder = s.count % 4
        if remainder > 0 {
            s += String(repeating: "=", count: 4 - remainder)
        }
        return Data(base64Encoded: s)
    }
}
