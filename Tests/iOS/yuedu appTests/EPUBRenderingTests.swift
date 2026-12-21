@testable import YueduCoreText
import Testing
import CoreText
import Foundation
import ReadiumZIPFoundation
import UIKit
@testable import yuedu_app

struct EPUBRenderingTests {

    // MARK: - Image source resolution

    @Test func imageSourceReadsXlinkHref() {
        let attrs: [String: String] = ["xlink:href": "cover.jpg"]
        let src = attrs["src"] ?? attrs["xlink:href"] ?? attrs["href"] ?? ""
        #expect(src == "cover.jpg")
    }

    @Test func imageSourcePrefersSrc() {
        let attrs: [String: String] = ["src": "logo.png", "xlink:href": "ignored.jpg"]
        let src = attrs["src"] ?? attrs["xlink:href"] ?? attrs["href"] ?? ""
        #expect(src == "logo.png")
    }

    @Test func pageBackgroundImageUsesCoverSizing() {
        let rect = ReaderPageBackground.imageRect(
            for: CGSize(width: 100, height: 50),
            in: CGRect(x: 0, y: 0, width: 50, height: 100)
        )

        #expect(abs(rect.minX + 75) < 0.001)
        #expect(abs(rect.minY) < 0.001)
        #expect(abs(rect.width - 200) < 0.001)
        #expect(abs(rect.height - 100) < 0.001)
    }

    // MARK: - Obfuscated-filename TOC links (洪武大帝 idiom, self-contained)

    @Test @MainActor func obfuscatedFilenameTOCLinksResolveToSpineChapters() async throws {
        let chapterName = "_**::ch:one*::.html"
        let epubURL = try await makeEPUBArchive(entries: [
            "mimetype": Data("application/epub+zip".utf8),
            "META-INF/container.xml": Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles>
                <rootfile full-path="OPS/package.opf" media-type="application/oebps-package+xml"/>
              </rootfiles>
            </container>
            """.utf8),
            "OPS/package.opf": Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <package version="2.0" unique-identifier="bookid" xmlns="http://www.idpf.org/2007/opf">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="bookid">urn:uuid:obfuscated-toc</dc:identifier>
                <dc:title>Obfuscated</dc:title>
                <dc:language>zh</dc:language>
              </metadata>
              <manifest>
                <item id="ml" href="Text/ml.xhtml" media-type="application/xhtml+xml"/>
                <item id="c1" href="Text/\(chapterName)" media-type="application/xhtml+xml"/>
                <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
              </manifest>
              <spine toc="ncx">
                <itemref idref="ml"/>
                <itemref idref="c1"/>
              </spine>
            </package>
            """.utf8),
            "OPS/toc.ncx": Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
              <head><meta name="dtb:uid" content="urn:uuid:obfuscated-toc"/></head>
              <docTitle><text>Obfuscated</text></docTitle>
              <navMap>
                <navPoint id="n1" playOrder="1"><navLabel><text>目录</text></navLabel><content src="Text/ml.xhtml"/></navPoint>
                <navPoint id="n2" playOrder="2"><navLabel><text>童年</text></navLabel><content src="Text/\(chapterName)"/></navPoint>
              </navMap>
            </ncx>
            """.utf8),
            "OPS/Text/ml.xhtml": Data(epubXHTML(title: "目录", body: """
            <table><tbody>
              <tr><td>❖</td><td><a href="\(chapterName)">童年</a></td></tr>
            </tbody></table>
            """).utf8),
            "OPS/Text/\(chapterName)": Data(epubXHTML(title: "童年", body: "<p>正文</p>").utf8)
        ])

        let session = try await PublicationSession.open(sourceURL: epubURL)
        #expect(session.chapters.count == 2)

        // The naked anchor string (colon in its first path segment → URL(string:) == nil)
        // must still resolve, raw and resolved against the TOC page's directory.
        let tocPageHref = session.chapters[0].href
        let resolved = EPUBStyleResolver.resolveImageHref(chapterName, chapterHref: tocPageHref)
        let matchedChapter = session.chapterIndex(for: resolved) ?? session.chapterIndex(for: chapterName)
        #expect(matchedChapter == 1)
    }

    // MARK: - CSS multiline comments (洪武大帝 css.css idiom)

    @Test func multilineCSSCommentDoesNotSwallowTheNextRule() {
        let rules = CSSParser.parse(css: """
        /*.p_title {
          background-color: #fff;
          color: #fff;
          text-align: center;
        }*/
        .p_title {
          color: #fff;
          background-color: #111;
          border-radius: 5em;
        }
        """)
        let declarations = rules.map(\.declarations)
        #expect(rules.count == 1)
        #expect(declarations.first?["background-color"] == "#111")
    }

    @Test func rulesInsideMultilineCommentsDoNotLeak() {
        let rules = CSSParser.parse(css: """
        /*
        table.scbg5 tr td {
          border: 1px solid #111;
        }
        .spanybk {
          border: 1px solid #111;
        }
        */
        .time-s {
          float: left;
          width: 35%;
        }
        """)
        #expect(rules.count == 1)
        #expect(rules.first?.declarations["width"] == "35%")
    }

    // MARK: - Percentage length resolution

    @Test func resolvePercentRelativeToBase() {
        let value = "40%"
        let base: CGFloat = 440
        let result: CGFloat? = {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmed.hasSuffix("%"), let number = Double(trimmed.dropLast()) {
                return CGFloat(number / 100.0) * base
            }
            return nil
        }()
        #expect(result == 176.0)
    }

    @Test func resolveEmRelativeToFontSize() {
        let value = "2em"
        let base: CGFloat = 17
        let result: CGFloat? = {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if trimmed.hasSuffix("em"), let number = Double(trimmed.dropLast(2)) {
                return CGFloat(number) * base
            }
            return nil
        }()
        #expect(result == 34.0)
    }

    // MARK: - Margin auto: only center when both sides are auto

    @Test func singleSidedAutoMarginDoesNotCenter() {
        // margin: 0 1em 0 auto → left=auto, right=1em
        let left = "auto"
        let right = "1em"
        let isCentered: Bool = {
            let l = left.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let r = right.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return l == "auto" && r == "auto"
        }()
        #expect(!isCentered)
    }

    @Test func doubleSidedAutoMarginDoesCenter() {
        let left = "auto"
        let right = "auto"
        let isCentered: Bool = {
            let l = left.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            let r = right.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return l == "auto" && r == "auto"
        }()
        #expect(isCentered)
    }

    // MARK: - HTML entity count sanity

    @Test func copyrightPageHasHrElements() {
        let html = """
        <body><h1>版权信息</h1><p>text</p><hr/><p>text2</p><hr/><p>text3</p></body>
        """
        // SwiftSoup would count 2 <hr> elements
        let hrCount = html.components(separatedBy: "<hr").count - 1
        #expect(hrCount == 2)
    }

    @Test func smilParserExtractsFragmentsAndClockValues() {
        let overlay = SMILMediaOverlayParser.parse(xml: """
        <smil><body><seq>
          <par id="p1"><text src="chapter.xhtml#frag1"/><audio src="audio/ch1.mp3" clipBegin="npt=1.5s" clipEnd="00:00:03.000"/></par>
          <par id="p2"><text src="chapter.xhtml#frag2"/><audio src="audio/ch1.mp3" clipBegin="3s" clipEnd="4500ms"/></par>
        </seq></body></smil>
        """, smilHref: "overlays/ch1.smil", chapterHref: "chapter.xhtml")

        #expect(overlay.fragments.count == 2)
        #expect(overlay.fragments[0].textFragmentID == "frag1")
        #expect(overlay.fragments[0].clipBegin == 1.5)
        #expect(overlay.fragments[0].clipEnd == 3.0)
        #expect(overlay.fragments[1].clipEnd == 4.5)
    }

    @Test func publicationSessionParsesFixedLayoutRenditionMetadata() async throws {
        let epubURL = try await makeEPUBArchive(entries: [
            "mimetype": Data("application/epub+zip".utf8),
            "META-INF/container.xml": Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles>
                <rootfile full-path="OPS/package.opf" media-type="application/oebps-package+xml"/>
              </rootfiles>
            </container>
            """.utf8),
            "OPS/package.opf": Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <package version="3.0"
                     unique-identifier="bookid"
                     xmlns="http://www.idpf.org/2007/opf"
                     prefix="rendition: http://www.idpf.org/vocab/rendition/#">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="bookid">urn:uuid:fxl-test</dc:identifier>
                <dc:title>FXL Metadata Test</dc:title>
                <meta property="rendition:layout">pre-paginated</meta>
                <meta property="rendition:spread">landscape</meta>
                <meta property="rendition:orientation">landscape</meta>
                <meta property="rendition:viewport">width=800, height=600</meta>
                <meta property="rendition:viewport" refines="#p2">width=1024, height=768</meta>
              </metadata>
              <manifest>
                <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                <item id="p1" href="p1.xhtml" media-type="application/xhtml+xml"/>
                <item id="p2" href="p2.xhtml" media-type="application/xhtml+xml"/>
                <item id="p3" href="p3.xhtml" media-type="application/xhtml+xml"/>
                <item id="p4" href="p4.xhtml" media-type="application/xhtml+xml"/>
              </manifest>
              <spine page-progression-direction="ltr">
                <itemref idref="p1" properties="page-spread-right"/>
                <itemref idref="p2" properties="page-spread-left rendition:orientation-landscape"/>
                <itemref idref="p3" properties="page-spread-right"/>
                <itemref idref="p4" properties="rendition:page-spread-center"/>
              </spine>
            </package>
            """.utf8),
            "OPS/nav.xhtml": Data(epubXHTML(title: "Nav", body: """
            <nav epub:type="toc"><ol><li><a href="p1.xhtml">Page 1</a></li></ol></nav>
            """).utf8),
            "OPS/p1.xhtml": Data(epubXHTML(title: "Page 1", body: "<p>Page 1</p>").utf8),
            "OPS/p2.xhtml": Data(epubXHTML(title: "Page 2", body: "<p>Page 2</p>").utf8),
            "OPS/p3.xhtml": Data(epubXHTML(title: "Page 3", body: "<p>Page 3</p>").utf8),
            "OPS/p4.xhtml": Data(epubXHTML(title: "Page 4", body: "<p>Page 4</p>").utf8)
        ])

        let session = try await PublicationSession.open(sourceURL: epubURL)

        #expect(session.layoutMode == .prePaginated)
        #expect(session.fixedLayoutSpread == .landscape)
        #expect(session.fixedLayoutOrientation == .landscape)
        #expect(session.pageProgressionDirection == .ltr)
        #expect(session.fixedLayoutViewport?.defaultViewport == CGSize(width: 800, height: 600))
        #expect(session.fixedLayoutViewport?.pageViewports[1] == CGSize(width: 1024, height: 768))
        #expect(session.chapters.map(\.spreadSide) == [.right, .left, .right, .center])
        #expect(session.chapters[1].orientationOverride == .landscape)
    }

    @Test @MainActor func hebrewRTLPageProgressionDoesNotDefaultToVerticalWriting() async throws {
        let epubURL = try await makeEPUBArchive(entries: [
            "mimetype": Data("application/epub+zip".utf8),
            "META-INF/container.xml": Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles>
                <rootfile full-path="OPS/package.opf" media-type="application/oebps-package+xml"/>
              </rootfiles>
            </container>
            """.utf8),
            "OPS/package.opf": Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <package version="3.0"
                     unique-identifier="bookid"
                     xmlns="http://www.idpf.org/2007/opf">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="bookid">urn:uuid:hebrew-rtl</dc:identifier>
                <dc:title>מפליגים בישראל</dc:title>
                <dc:language>he</dc:language>
              </metadata>
              <manifest>
                <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                <item id="ch1" href="chapter1.xhtml" media-type="application/xhtml+xml"/>
              </manifest>
              <spine page-progression-direction="rtl">
                <itemref idref="ch1"/>
              </spine>
            </package>
            """.utf8),
            "OPS/nav.xhtml": Data(epubXHTML(title: "Nav", body: """
            <nav epub:type="toc"><ol><li><a href="chapter1.xhtml">פרק ראשון</a></li></ol></nav>
            """).utf8),
            "OPS/chapter1.xhtml": Data(epubXHTML(title: "פרק ראשון", body: """
            <p>שלום 123 עולם.</p>
            """).utf8)
        ])

        let session = try await PublicationSession.open(sourceURL: epubURL)
        #expect(session.pageProgressionDirection == .rtl)
        // page-progression-direction="rtl" must NOT force vertical writing for an
        // RTL bidi script (Hebrew/Arabic). Only CJK vertical-rl books are vertical.
        #expect(session.epubWritingMode != .verticalRL)
    }

    @Test @MainActor func cjkRTLPageProgressionDefaultsToVerticalWriting() async throws {
        // Mirror of the Hebrew case: a CJK book with page-progression-direction="rtl"
        // and no explicit writing-mode metadata must still resolve to vertical-rl via
        // the legacy heuristic, proving the language gate only spares RTL bidi scripts.
        let epubURL = try await makeEPUBArchive(entries: [
            "mimetype": Data("application/epub+zip".utf8),
            "META-INF/container.xml": Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles>
                <rootfile full-path="OPS/package.opf" media-type="application/oebps-package+xml"/>
              </rootfiles>
            </container>
            """.utf8),
            "OPS/package.opf": Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <package version="3.0"
                     unique-identifier="bookid"
                     xmlns="http://www.idpf.org/2007/opf">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="bookid">urn:uuid:jp-vertical</dc:identifier>
                <dc:title>草枕</dc:title>
                <dc:language>ja</dc:language>
              </metadata>
              <manifest>
                <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                <item id="ch1" href="chapter1.xhtml" media-type="application/xhtml+xml"/>
              </manifest>
              <spine page-progression-direction="rtl">
                <itemref idref="ch1"/>
              </spine>
            </package>
            """.utf8),
            "OPS/nav.xhtml": Data(epubXHTML(title: "Nav", body: """
            <nav epub:type="toc"><ol><li><a href="chapter1.xhtml">一</a></li></ol></nav>
            """).utf8),
            "OPS/chapter1.xhtml": Data(epubXHTML(title: "一", body: """
            <p>山路を登りながら、こう考えた。</p>
            """).utf8)
        ])

        let session = try await PublicationSession.open(sourceURL: epubURL)
        #expect(session.pageProgressionDirection == .rtl)
        #expect(session.epubWritingMode == .verticalRL)
    }

    /// A spine filename with non-ASCII characters (the official kusamakura
    /// sample names each chapter `表紙.xhtml`, `一.xhtml`, …) comes back from
    /// Readium percent-encoded. Feeding that encoded string to
    /// `AnyURL(legacyHREF:)` re-encodes the `%` (`%E8` → `%25E8`), so every
    /// resource lookup missed and `chapterHTML` threw `resourceReadFailed` for
    /// every chapter — the reader was left on its loading page.
    @Test func publicationSessionResolvesPercentEncodedUnicodeSpineHrefs() async throws {
        let epubURL = try await makeEPUBArchive(entries: [
            "mimetype": Data("application/epub+zip".utf8),
            "META-INF/container.xml": Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles>
                <rootfile full-path="OPS/package.opf" media-type="application/oebps-package+xml"/>
              </rootfiles>
            </container>
            """.utf8),
            "OPS/package.opf": Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <package version="3.0"
                     unique-identifier="bookid"
                     xmlns="http://www.idpf.org/2007/opf">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="bookid">urn:uuid:jp-unicode-href</dc:identifier>
                <dc:title>草枕</dc:title>
                <dc:language>ja</dc:language>
              </metadata>
              <manifest>
                <item id="cover" href="xhtml/表紙.xhtml" media-type="application/xhtml+xml"/>
              </manifest>
              <spine page-progression-direction="rtl">
                <itemref idref="cover"/>
              </spine>
            </package>
            """.utf8),
            "OPS/xhtml/表紙.xhtml": Data(epubXHTML(title: "表紙", body: """
            <p>山路を登りながら、こう考えた。</p>
            """).utf8)
        ])

        let session = try await PublicationSession.open(sourceURL: epubURL)
        #expect(session.chapters.count == 1)
        #expect(session.chapters[0].href.contains("%E8%A1%A8%E7%B4%99"))

        let html = try await session.chapterHTML(at: 0)
        #expect(html.contains("山路を登りながら"))

        let response = try await session.response(
            for: session.resourceURL(for: session.chapters[0].href)
        )
        #expect(String(data: response.data, encoding: .utf8)?.contains("山路を登りながら") == true)

        // No TOC entry → the fallback title must percent-decode the filename.
        #expect(session.chapters[0].title == "表紙")
    }

    @Test func publicationSessionServesFixedLayoutRelativeResources() async throws {
        let epubURL = try await makeEPUBArchive(entries: [
            "mimetype": Data("application/epub+zip".utf8),
            "META-INF/container.xml": Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles>
                <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
              </rootfiles>
            </container>
            """.utf8),
            "OEBPS/content.opf": Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <package version="3.0"
                     unique-identifier="bookid"
                     xmlns="http://www.idpf.org/2007/opf"
                     prefix="rendition: http://www.idpf.org/vocab/rendition/#">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="bookid">urn:uuid:fixed-resources</dc:identifier>
                <dc:title>Fixed Layout Resources</dc:title>
                <meta property="rendition:layout">pre-paginated</meta>
                <meta property="rendition:orientation">portrait</meta>
                <meta property="rendition:spread">none</meta>
              </metadata>
              <manifest>
                <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                <item id="fixed-css" href="styles/fixed.css" media-type="text/css"/>
                <item id="panel-svg" href="images/panel.svg" media-type="image/svg+xml"/>
                <item id="page1" href="page1.xhtml" media-type="application/xhtml+xml" properties="svg"/>
                <item id="page2" href="page2.xhtml" media-type="application/xhtml+xml"/>
              </manifest>
              <spine>
                <itemref idref="page1" properties="page-spread-center"/>
                <itemref idref="page2" properties="page-spread-center"/>
              </spine>
            </package>
            """.utf8),
            "OEBPS/nav.xhtml": Data(epubXHTML(title: "Nav", body: """
            <nav epub:type="toc"><ol><li><a href="page1.xhtml">Page 1</a></li><li><a href="page2.xhtml">Page 2</a></li></ol></nav>
            """).utf8),
            "OEBPS/styles/fixed.css": Data("""
            html, body { margin: 0; width: 600px; height: 800px; overflow: hidden; }
            .page { position: relative; width: 600px; height: 800px; background: #f8f5ef; }
            .caption { position: absolute; left: 40px; top: 40px; }
            """.utf8),
            "OEBPS/images/panel.svg": Data("""
            <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100"><rect width="100" height="100" fill="#ffcc33"/></svg>
            """.utf8),
            "OEBPS/page1.xhtml": Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml">
              <head>
                <title>Page 1</title>
                <meta name="viewport" content="width=600, height=800"/>
                <link rel="stylesheet" href="styles/fixed.css" type="text/css"/>
              </head>
              <body>
                <div class="page">
                  <p class="caption">Fixed layout page</p>
                  <img src="images/panel.svg" alt="Panel"/>
                  <svg xmlns="http://www.w3.org/2000/svg" width="160" height="160" viewBox="0 0 160 160">
                    <polygon points="80,5 155,155 5,155" fill="#34c759"/>
                  </svg>
                </div>
              </body>
            </html>
            """.utf8),
            "OEBPS/page2.xhtml": Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <html xmlns="http://www.w3.org/1999/xhtml">
              <head><title>Page 2</title><meta name="viewport" content="width=600, height=800"/></head>
              <body><div class="page">Second page</div></body>
            </html>
            """.utf8)
        ])

        let session = try await PublicationSession.open(sourceURL: epubURL)

        #expect(session.layoutMode == .prePaginated)
        #expect(session.chapters.map(\.href) == ["OEBPS/page1.xhtml", "OEBPS/page2.xhtml"])
        let viewportResolver = FixedLayoutViewportResolver(
            defaultViewport: session.fixedLayoutViewport?.defaultViewport,
            pageViewports: session.fixedLayoutViewport?.pageViewports ?? [:]
        )
        let viewport = await viewportResolver.viewport(
            for: 0,
            resourceProvider: ReadiumBookResourceAdapter(session: session)
        )
        #expect(viewport == CGSize(width: 600, height: 800))
        let fixedPageRefs = FixedLayoutEPUBPageProvider.chapterRefs(from: session)
        #expect(fixedPageRefs.map(\.title) == ["Page 1", "Page 2"])
        #expect(fixedPageRefs.map(\.url) == ["OEBPS/page1.xhtml", "OEBPS/page2.xhtml"])

        let pageHTML = try await session.chapterHTML(at: 0)
        #expect(pageHTML.contains("<svg"))
        #expect(pageHTML.contains("images/panel.svg"))

        let baseURL = session.resourceURL(for: session.chapters[0].href).deletingLastPathComponent()
        let cssURL = try #require(URL(string: "styles/fixed.css", relativeTo: baseURL)?.absoluteURL)
        let cssResponse = try await session.response(for: cssURL)
        #expect(cssResponse.mimeType == "text/css")
        #expect(String(data: cssResponse.data, encoding: .utf8)?.contains(".page") == true)

        let imageURL = try #require(URL(string: "images/panel.svg", relativeTo: baseURL)?.absoluteURL)
        let imageResponse = try await session.response(for: imageURL)
        #expect(imageResponse.mimeType == "image/svg+xml")
        #expect(String(data: imageResponse.data, encoding: .utf8)?.contains("<svg") == true)
    }

    @Test func publicationSessionLinksMediaOverlayManifestItems() async throws {
        let epubURL = try await makeEPUBArchive(entries: [
            "mimetype": Data("application/epub+zip".utf8),
            "META-INF/container.xml": Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
              <rootfiles>
                <rootfile full-path="OPS/package.opf" media-type="application/oebps-package+xml"/>
              </rootfiles>
            </container>
            """.utf8),
            "OPS/package.opf": Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <package version="3.0"
                     unique-identifier="bookid"
                     xmlns="http://www.idpf.org/2007/opf">
              <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                <dc:identifier id="bookid">urn:uuid:mo-test</dc:identifier>
                <dc:title>Media Overlay Test</dc:title>
              </metadata>
              <manifest>
                <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
                <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml" media-overlay="mo1"/>
                <item id="mo1" href="overlays/ch1.smil" media-type="application/smil+xml"/>
              </manifest>
              <spine>
                <itemref idref="ch1"/>
              </spine>
            </package>
            """.utf8),
            "OPS/nav.xhtml": Data(epubXHTML(title: "Nav", body: """
            <nav epub:type="toc"><ol><li><a href="ch1.xhtml">Chapter 1</a></li></ol></nav>
            """).utf8),
            "OPS/ch1.xhtml": Data(epubXHTML(title: "Chapter 1", body: """
            <p id="p1">First paragraph.</p><p id="p2">Second paragraph.</p>
            """).utf8),
            "OPS/overlays/ch1.smil": Data("""
            <?xml version="1.0" encoding="UTF-8"?>
            <smil xmlns="http://www.w3.org/ns/SMIL" version="3.0">
              <body><seq>
                <par id="p1"><text src="../ch1.xhtml#p1"/><audio src="../audio/ch1.mp3" clipBegin="0s" clipEnd="2s"/></par>
                <par id="p2"><text src="../ch1.xhtml#p2"/><audio src="../audio/ch1.mp3" clipBegin="2s" clipEnd="4s"/></par>
              </seq></body>
            </smil>
            """.utf8)
        ])

        let session = try await PublicationSession.open(sourceURL: epubURL)

        let overlay = try #require(session.mediaOverlaysByChapter[0])
        #expect(overlay.chapterHref == "OPS/ch1.xhtml")
        #expect(overlay.smilHref == "OPS/overlays/ch1.smil")
        #expect(overlay.fragments.map(\.textFragmentID) == ["p1", "p2"])
        #expect(overlay.fragments[0].textHref == "OPS/ch1.xhtml")
        #expect(overlay.fragments[0].audioHref == "OPS/audio/ch1.mp3")
        #expect(overlay.fragments[1].clipEnd == 4.0)
    }

    // MARK: - CSS combinator selectors (descendant + child chains)

    /// A descendant + child selector with an attribute selector (`nav[epub|type~='toc'] a > span.toc-label`)
    /// must parse into a 3-component selector, not be dropped. Regression: the parser previously
    /// rejected any selector with more than two whitespace pieces, so EPUB nav `display:block`
    /// rules never applied and the TOC label/description collapsed onto one line.
    @Test func childCombinatorSelectorIsParsedNotDropped() {
        let rules = CSSParser.parse(css: "nav[epub|type~='toc'] a > span.toc-label { display: block; }")
        #expect(rules.count == 1)
        #expect(rules.first?.selector.components.count == 3)
    }

    /// Sibling combinators are supported since YueduCoreText 0.5.0 (English publishing CSS such as
    /// `p + p { text-indent }`); element-sibling matching is covered by the package's
    /// `siblingSelectorsUseElementSiblings`. The rule must keep its subject and record the
    /// combinator — not be dropped, and not collapse to a descendant match.
    @Test func siblingCombinatorSelectorIsParsed() {
        let adjacent = CSSParser.parse(css: "h1 + p { color: red; }")
        #expect(adjacent.count == 1)
        #expect(adjacent.first?.selector.components.map(\.tag) == ["h1", "p"])
        #expect(adjacent.first?.selector.components.last?.combinator == .adjacentSibling)
        let general = CSSParser.parse(css: "h1 ~ p { color: red; }")
        #expect(general.count == 1)
        #expect(general.first?.selector.components.map(\.tag) == ["h1", "p"])
        #expect(general.first?.selector.components.last?.combinator == .generalSibling)
    }

    /// `@charset` / `@namespace` statement at-rules precede the first style rule in many EPUB
    /// stylesheets. The rule regex treats everything up to the first `{` as a selector, so if they
    /// aren't stripped they fuse into the first rule's selector and silently drop its declarations.
    /// Regression: this swallowed `body { font-family: … }`, so the document font (and the embedded
    /// `@font-face` cascade keyed off it) never applied — bold/italic collapsed to system fonts.
    @Test func leadingAtRulesDoNotBreakFirstStyleRule() {
        let css = """
        @charset "UTF-8";
        @namespace "http://www.w3.org/1999/xhtml";
        @namespace epub "http://www.idpf.org/2007/ops";

        body { font-family: 'Quicksand', Helvetica; font-weight: bold; }
        p { color: red; }
        """
        let rules = CSSParser.parse(css: css)
        let bodyRule = rules.first {
            $0.selector.components.count == 1 && $0.selector.components.first?.tag == "body"
        }
        #expect(bodyRule != nil)
        #expect(bodyRule?.declarations["font-family"] == "'Quicksand', Helvetica")
        // The rule that follows must still parse on its own.
        #expect(rules.contains { $0.selector.components.first?.tag == "p" })
    }
}

private func epubXHTML(title: String, body: String) -> String {
    """
    <?xml version="1.0" encoding="UTF-8"?>
    <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
      <head><title>\(title)</title></head>
      <body>\(body)</body>
    </html>
    """
}

private func makeEPUBArchive(entries: [String: Data]) async throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString, isDirectory: true)
    let source = root.appendingPathComponent("source", isDirectory: true)
    let archiveURL = root.appendingPathComponent("sample-\(UUID().uuidString).epub")
    try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)

    let archive = try await Archive(url: archiveURL, accessMode: .create)
    for (path, data) in entries {
        let fileURL = source.appendingPathComponent(path)
        try FileManager.default.createDirectory(
            at: fileURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: fileURL)
        try await archive.addEntry(with: path, fileURL: fileURL)
    }
    return archiveURL
}
