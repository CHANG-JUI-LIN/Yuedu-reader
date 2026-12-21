@testable import YueduCoreText
import Foundation
import Testing
import UIKit
@testable import yuedu_app

/// 起点's 彩蛋 videos play inline in the page (user's request, 2026-10-10). The source writes a
/// `<video>` whose `src`/`poster` carry a Legado `,{headers}` option; the video CDN answers 403
/// without that `Referer` (measured with curl the same day). Three transforms sit between the
/// source HTML and the player — the fetcher's sanitizer, SwiftSoup, the IR converter — and any
/// of them can drop the option, so this runs the chapter through all of them.
@Suite("Online inline video", .serialized)
@MainActor
struct OnlineInlineVideoTests {

    /// Exactly what the modified 起点读书qm emits for a video 彩蛋 (`qtMidpageContent`).
    private static let videoURL = "https://v.tingbook.com/v.f30.mp4?t=6acb5641&us=1&sign=abc"
    private static let posterURL = "https://127.0.0.1:9/cover.jpg"
    private static let eggHTML = """
        <p>视频:鄙视链顶端的白真真，点击播放键播放</p>
        <video controls src="\(videoURL),{"headers":{"Referer":"https://m.qidian.com/"}}" \
        poster="\(posterURL),{"headers":{"Referer":"https://m.qidian.com/"}}"></video>
        """

    private static func settings() -> ReaderRenderSettings {
        ReaderRenderSettings(
            theme: "sepia", textColor: .black, backgroundColor: .white,
            fontSize: 18, lineHeightMultiple: 1.6, lineSpacing: 10, paragraphSpacing: 8,
            letterSpacing: 0, marginH: 20, marginV: 16, footerHeight: 24,
            contentInsets: UIEdgeInsets(top: 40, left: 20, bottom: 40, right: 20)
        )
    }

    /// The media of the chapter `html` as the browser engine lays it out: through the fetcher's
    /// sanitizer, the online adapter (which carries the source's headers and the chapter's
    /// `Referer`) and the engine, in document order.
    private static func media(
        _ html: String, title: String = "第1章", sourceHref: String = "https://book.example/chapter/1",
        imageHeaders: [String: String] = [:]
    ) async throws -> [EPUBMediaAttachment] {
        let normalized = await ChapterFetcher.shared.buildRenderableNormalizedHTML(
            title: title, plainTextContent: "", rawHTMLContent: html
        )
        let payload = ChapterContentPayload(
            index: 0, title: title, plainText: "", body: .html(normalized), sourceHref: sourceHref
        )
        let adapter = OnlineBrowserLayoutResourceAdapter(
            provider: InlineVideoStubProvider(payload: payload), imageHeaders: imageHeaders, rules: { _ in [] }
        )
        let engine = BrowserLayoutPageEngine(resource: adapter, settings: settings(), mode: .browserAuto)
        adapter.settings = { [weak engine] in engine?.renderSettings }
        defer { engine.cancelPendingWork() }
        await engine.start(renderSize: CGSize(width: 400, height: 800), bookId: UUID().uuidString)
        let layout = try #require(engine.testLayout(for: 0))
        return layout.mediaAttachments.sorted { $0.key < $1.key }.map(\.value)
    }

    private static func video(in media: [EPUBMediaAttachment]) -> EPUBMediaAttachment? {
        media.first { $0.kind == .video }
    }

    /// The live page a frame's card loads when tapped (`InlineLiveContent(media:)`).
    private static func webEmbed(in media: [EPUBMediaAttachment]) -> ReaderWebEmbed? {
        for item in media where item.kind == .webPage {
            if case .web(let embed)? = InlineLiveContent(media: item) { return embed }
        }
        return nil
    }

    @Test("the egg video reaches the reader with its URL, its Referer and the source's headers")
    func eggVideoEndToEnd() async throws {
        let laidOut = try await Self.media(
            Self.eggHTML, title: "彩蛋：视频：鄙视链顶端的白真真", sourceHref: "https://qdgo.qimo.host/content",
            imageHeaders: ["User-Agent": "SourceUA/1.0", "Referer": "https://source.example/"]
        )

        let media = try #require(Self.video(in: laidOut))
        let request = try await EPUBMediaURLResolver.playableRequest(for: media)
        #expect(request.url.absoluteString == Self.videoURL)
        // The video's own option beats the source-wide Referer; the source's UA still rides along.
        #expect(request.headers["Referer"] == "https://m.qidian.com/")
        #expect(request.headers["User-Agent"] == "SourceUA/1.0")
        // The poster keeps its own option for the image loader.
        let poster = OnlineImageRequestOptions.decode(try #require(media.posterHref))
        #expect(poster.src == Self.posterURL)
        #expect(poster.headers["Referer"] == "https://m.qidian.com/")
    }

    @Test("an iframe pointing at a video file is a video and plays inline")
    func iframeVideoFileIsVideo() async throws {
        let laidOut = try await Self.media(
            #"<p>前文</p><iframe src="https://cdn.example/clip.mp4" title="片段"></iframe><p>後文</p>"#
        )
        let media = try #require(Self.video(in: laidOut))
        #expect(OnlineImageRequestOptions.decode(media.sourceHref).src == "https://cdn.example/clip.mp4")
        #expect(Self.webEmbed(in: laidOut) == nil)
    }

    @Test("an iframe page becomes a tap-to-load embed carrying the chapter as Referer")
    func iframePageIsWebEmbed() async throws {
        let laidOut = try await Self.media(
            #"<p>前文</p><iframe src="https://player.example/embed/42" width="640" height="360" title="預告片"></iframe><p>後文</p>"#
        )
        let embed = try #require(Self.webEmbed(in: laidOut))
        let request = OnlineImageRequestOptions.decode(embed.src)
        #expect(request.src == "https://player.example/embed/42")
        #expect(request.headers["Referer"] == "https://book.example/chapter/1")
        #expect(embed.title == "預告片")
        #expect(embed.host == "player.example")
        #expect(Self.video(in: laidOut) == nil)
    }

    @Test("a page the source built loads in place, as the address its Referer option names")
    func sourceBuiltPageIsWebEmbed() async throws {
        // What the 彩蛋 player in 起点读书qm（行內影片）writes: the player page with its 弹幕,
        // base64 in the src, and the Referer the page's video request needs.
        let page = #"<!DOCTYPE html><html><body><video src="https://v.tingbook.com/v.mp4?a=1&amp;b=2"></video><script>var D=[{"t":"怎么没人","c":""}];</script></body></html>"#
        let base64 = Data(page.utf8).base64EncodedString()
        let laidOut = try await Self.media(
            #"<p>前文</p><iframe title="彩蛋视频" width="720" height="1280" src="data:text/html;base64,"#
                + base64 + #",{"headers":{"Referer":"https://m.qidian.com/"}}"></iframe><p>後文</p>"#
        )
        let embed = try #require(Self.webEmbed(in: laidOut))
        #expect(embed.title == "彩蛋视频")
        let inline = try #require(embed.inlinePage)
        #expect(inline.html == page)
        #expect(inline.baseURL?.absoluteString == "https://m.qidian.com/")
        #expect(embed.host == "m.qidian.com")
    }

    @Test("a source-built page without a Referer option loads as the chapter's address")
    func sourceBuiltPageFallsBackToChapter() {
        let html = "<p>hi</p>"
        let embed = ReaderWebEmbed(
            src: "data:text/html;charset=utf-8," + (html.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""),
            title: nil, referer: "https://book.example/chapter/1"
        )
        #expect(embed.inlinePage?.html == html)
        #expect(embed.inlinePage?.baseURL?.absoluteString == "https://book.example/chapter/1")
        // A web address is loaded by URL, never as an inline page.
        let address = ReaderWebEmbed(src: "https://player.example/embed/42", title: nil, referer: nil)
        #expect(address.inlinePage == nil)

        // The source's own page shows without a tap; a web address waits for one.
        #expect(InlineLiveContent.web(embed).showsWithoutTap)
        #expect(!InlineLiveContent.web(address).showsWithoutTap)
    }

    @Test("a chapter that is only a video, an audio or an iframe page is content, not an empty chapter")
    func mediaOnlyChapterIsNotEmpty() async {
        // 起点读书qm（行內影片）'s 彩蛋 is its player page alone once the caption moved into it;
        // only images used to count, so it failed as `.emptyContent`.
        for body in [
            #"<iframe title="彩蛋视频" width="720" height="405" src="data:text/html;base64,PHA+aGk8L3A+"></iframe>"#,
            #"<video controls src="https://cdn.example/clip.mp4"></video>"#,
            #"<audio controls src="https://cdn.example/clip.mp3"></audio>"#,
        ] {
            let content = await ChapterFetcher.shared.resolveContent(
                parsed: ChapterParsePayload(content: body, title: "彩蛋章", sourceMatched: true, isPay: false)
            )
            #expect(content.contains(body.prefix(7)), "\(body.prefix(7)) chapter resolved to \(content.debugDescription)")
        }
    }

    @Test("a 1×1 tracking iframe does not become a card")
    func trackingIframeIsNotACard() async throws {
        let laidOut = try await Self.media(
            #"<p>前文</p><iframe src="https://track.example/pixel" width="1" height="1"></iframe><p>後文</p>"#
        )
        #expect(Self.webEmbed(in: laidOut) == nil)
    }

    @Test("a relative iframe is not loaded into a web view")
    func relativeIframeStaysAsItWas() async throws {
        let laidOut = try await Self.media(#"<p>前文</p><iframe src="../inner.html">替代文字</iframe>"#)
        #expect(Self.webEmbed(in: laidOut) == nil)
        #expect(Self.video(in: laidOut) == nil)
    }

    @Test("a cover whose js opens a browser page is a tap, not an image to preview")
    func browserOpeningCoverIsATap() throws {
        // Exactly what the original 起点读书qm writes for a video 彩蛋.
        let html = #"<img src="https://v.tingbook.com/cover.jpg,{'type':'qd',"js":"java.startBrowser('https://h5.if.qidian.com/h5/share/middle?bookId=1&chapterId=2&pageId=3','彩蛋视频')",'style':'FULL'}">"#
        let context = ReaderHTMLUtilities.LegadoReviewContext(sourceName: "起点读书qm", sourceURL: "https://qdgo.qimo.host")
        let sanitized = ReaderHTMLUtilities.sanitizeOnlineChapterMarkup(html, reviewContext: context)
        let href = try #require(sanitized.range(of: "ydreview://").map { String(sanitized[$0.lowerBound...].prefix { $0 != "\"" }) })
        let target = try #require(ReaderHTMLUtilities.reviewTarget(fromHref: href))
        #expect(target.requiresSourceJS)
        #expect(target.sourceJS.contains("java.startBrowser("))
    }

    @Test("a single-quoted option block carries its headers too, as legado reads it")
    func singleQuotedOptionHeaders() {
        let suffix = ",{'headers':{'Referer':'https://m.qidian.com/'}}"
        #expect(OnlineImageRequestOptions.headers(fromOptionSuffix: suffix)["Referer"] == "https://m.qidian.com/")
    }

    @Test("a media tag without headers loses only its option block")
    func optionWithoutHeadersIsDropped() {
        let html = #"<video src="https://a.example/v.mp4,{'type':'qd'}"></video>"#
        #expect(ReaderHTMLUtilities.carryingMediaRequestHeaders(html) == #"<video src="https://a.example/v.mp4"></video>"#)
    }
}

private struct InlineVideoStubProvider: BookContentProvider {
    let payload: ChapterContentPayload

    var totalChapters: Int { 1 }

    func chapterTitle(at index: Int) -> String {
        index == payload.index ? payload.title : ""
    }

    func contentForChapter(index: Int) async throws -> ChapterContentPayload {
        guard index == payload.index else {
            throw BookContentProviderError.chapterIndexOutOfRange(index)
        }
        return payload
    }
}
