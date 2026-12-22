import Foundation
import Testing
@testable import yuedu_app

/// Bookmarks and highlights the legacy engine saved in an online chapter, moved to the browser
/// engine's offsets (`LegacyBookmarks`, PLAN 3-5b).
///
/// The legacy strings are the ones `LegacyOnlineTextTests` keeps; bookmarks are cut from them
/// as the reader cut them: a page's opening 90 characters, a selection trimmed of white space
/// and cut at 80, a merged highlight's newest selection.
@Suite("Legacy online bookmarks", .serialized)
@MainActor
struct LegacyOnlineBookmarksTests {
    typealias Text = LegacyOnlineTextTests

    struct Chapter {
        let legacy: LegacyText
        let engine: String
    }

    static let spine = 4

    func chapter(_ name: String, _ variant: Text.Variant, rules: Text.Rules = .presets) async throws -> Chapter {
        let settings = Text.settings(variant)
        let laid = try await Text().layout(try await Text.chapterHTML(name), settings: settings, rules: rules.list)
        let legacy = try LegacyOnlineText.rebuilt(html: laid.html, engineText: laid.text, settings: settings,
                                                  rules: rules.list)
        return Chapter(legacy: legacy, engine: laid.text)
    }

    static func page(at offset: Int, in legacy: String) -> Bookmark {
        Bookmark(chapterIndex: spine, chapterTitle: Text.title, position: .init(spineIndex: spine, charOffset: offset),
                 excerpt: String((legacy as NSString).substring(from: offset).prefix(Bookmark.pageExcerptLength)))
    }

    /// A highlight over `range`, its excerpt the selection from `excerptFrom` (a merged
    /// highlight's newest selection) or the whole range.
    static func highlight(_ range: NSRange, in legacy: String, excerptFrom: Int? = nil,
                          translationOffset: Int? = nil) -> Bookmark {
        let cut = excerptFrom.map { NSRange(location: $0, length: NSMaxRange(range) - $0) } ?? range
        let excerpt = (legacy as NSString).substring(with: cut).trimmingCharacters(in: .whitespacesAndNewlines)
        var position = CoreTextReadingPosition(spineIndex: spine, charOffset: range.location)
        position.translationOffset = translationOffset
        return Bookmark(chapterIndex: spine, chapterTitle: Text.title, position: position, length: range.length,
                        kind: .highlight, note: "筆記", excerpt: String(excerpt.prefix(Bookmark.highlightExcerptLength)),
                        annotationStyle: .highlight, annotationColor: .yellow)
    }

    static func moved(_ bookmarks: [Bookmark], _ chapter: Chapter) -> [Bookmark]? {
        LegacyBookmarks.moved(bookmarks, spine: spine, legacy: chapter.legacy, engineText: chapter.engine,
                                    indexesReadText: { _ in true })
    }

    /// Where the legacy text maps a range of the legacy string, as a bookmark keeps it.
    static func mapped(_ range: NSRange, _ legacy: LegacyText) -> NSRange {
        let start = range.location == 0 ? 0 : legacy.offset(forLegacy: range.location)
        guard range.length > 0 else { return NSRange(location: start, length: 0) }
        return NSRange(location: start, length: max(1, legacy.endOffset(forLegacy: NSMaxRange(range)) - start))
    }

    /// The characters a reader sees: no white space, word joiner, U+FFFC or list marker, quotes straight.
    static func visible(_ text: String) -> String {
        let unmarked = text.replacingOccurrences(of: "(?:•\\t?|[0-9]+\\.\\t)\\x{2009}", with: "", options: .regularExpression)
        return String(String.UnicodeScalarView(Text.spelledAlike(unmarked).unicodeScalars.filter { scalar in
            !(scalar.properties.isWhitespace || scalar == "\u{2060}" || scalar == "\u{FFFC}" || scalar == "\u{200B}")
        }))
    }

    /// Where each line of the legacy string starts.
    static func lineStarts(_ legacy: NSString) -> [Int] {
        var starts = [0]
        for offset in 0..<legacy.length where legacy.character(at: offset) == 0x0A && offset + 1 < legacy.length {
            starts.append(offset + 1)
        }
        return starts
    }

    static func lineEnd(from start: Int, in legacy: NSString) -> Int {
        let found = legacy.range(of: "\n", range: NSRange(location: start, length: legacy.length - start)).location
        return found == NSNotFound ? legacy.length : found
    }

    /// `moved`, where any place changes; nil where every one stays (stamped all the same).
    static func placesMoved(_ bookmarks: [Bookmark], _ chapter: Chapter) -> [Bookmark]? {
        guard let moved = moved(bookmarks, chapter) else { return nil }
        #expect(moved.allSatisfy { $0.offsetSpace == OffsetSpace.browserText })
        let changed = zip(bookmarks, moved).contains { $0.position != $1.position || $0.length != $1.length }
        return changed ? moved : nil
    }

    static func stripped(_ bookmarks: [Bookmark]) -> [Bookmark] {
        bookmarks.map { bookmark in
            var copy = bookmark
            copy.offsetSpace = nil
            return copy
        }
    }

    // MARK: - Cut from the string they were saved in

    @Test("a page bookmark at each line, and a highlight in it, map as the legacy text maps them",
          arguments: Text.goldens)
    func mapsAsTheLegacyText(_ golden: Text.Golden) async throws {
        let chapter = try await chapter(golden.chapter, golden.variant, rules: golden.rules)
        let legacy = golden.expected as NSString
        var bookmarks: [Bookmark] = []
        var expected: [NSRange] = []
        var comparable: [Bool] = []
        for start in Self.lineStarts(legacy) {
            bookmarks.append(Self.page(at: start, in: golden.expected))
            expected.append(Self.mapped(NSRange(location: start, length: 0), chapter.legacy))
            comparable.append(false)
            let end = Self.lineEnd(from: start, in: legacy)
            guard end - start >= 5 else { continue }
            let range = NSRange(location: start + 1, length: min(12, end - start - 1))
            bookmarks.append(Self.highlight(range, in: golden.expected))
            expected.append(Self.mapped(range, chapter.legacy))
            comparable.append(!legacy.substring(with: range).contains("\t\u{2009}"))
        }
        let moved = Self.moved(bookmarks, chapter) ?? bookmarks
        let engine = chapter.engine as NSString
        for index in moved.indices {
            let bookmark = moved[index]
            #expect(NSRange(location: bookmark.position.charOffset, length: bookmark.length) == expected[index],
                    "\(bookmarks[index].excerpt.debugDescription)")
            if comparable[index] {
                let saved = NSRange(location: bookmarks[index].position.charOffset, length: bookmarks[index].length)
                let place = NSRange(location: bookmark.position.charOffset, length: bookmark.length)
                #expect(Self.visible(engine.substring(with: place)) == Self.visible(legacy.substring(with: saved)))
            }
        }
        // Once moved, never again: neither stamped, nor with the stamp an older build dropped,
        // unless nothing but white space follows its new place.
        #expect(Self.moved(moved, chapter) == nil)
        let again = Self.moved(Self.stripped(moved), chapter) ?? Self.stripped(moved)
        for (before, after) in zip(Self.stripped(moved), again)
        where before.position != after.position || before.length != after.length {
            let blank = before.excerpt.allSatisfy { $0.isWhitespace }
            #expect(blank, "\(before.excerpt.debugDescription)")
        }
    }

    @Test("a merged highlight, its excerpt its newest selection, maps as it is")
    func mergedHighlight() async throws {
        let chapter = try await chapter("plain-basic", .plain)
        let legacy = try #require(Text.goldens.first { $0.chapter == "plain-basic" && $0.variant == .plain }).expected
        let ns = legacy as NSString
        let start = ns.range(of: "清晨").location
        let range = NSRange(location: start, length: ns.range(of: "她問").location + 2 - start)
        let bookmark = Self.highlight(range, in: legacy, excerptFrom: ns.range(of: "你真的").location)
        let moved = try #require(Self.moved([bookmark], chapter)?.first)
        #expect(NSRange(location: moved.position.charOffset, length: moved.length) == Self.mapped(range, chapter.legacy))
        #expect(moved.note == "筆記")
        #expect(moved.annotationStyle == .highlight)
    }

    @Test("selected white space, its excerpt the page's opening, maps as it is")
    func whiteSpaceHighlight() async throws {
        let chapter = try await chapter("plain-basic", .plain)
        let legacy = try #require(Text.goldens.first { $0.chapter == "plain-basic" && $0.variant == .plain }).expected
        let ns = legacy as NSString
        let lineBreak = ns.range(of: "她問。\n").location + 3
        let bookmark = Bookmark(chapterIndex: Self.spine, chapterTitle: Text.title,
                                position: .init(spineIndex: Self.spine, charOffset: lineBreak), length: 1, kind: .highlight,
                                excerpt: String(ns.substring(from: ns.range(of: "清晨").location).prefix(30)))
        let moved = try #require(Self.moved([bookmark], chapter)?.first)
        #expect(moved.position.charOffset == Self.mapped(NSRange(location: lineBreak, length: 1), chapter.legacy).location)
        #expect(moved.length >= 1)
    }

    // MARK: - Cut under other settings

    @Test("a bookmark made under other settings lands where its text is", arguments: [
        (Text.Variant.bubbles, Text.Variant.plain),
        (.plain, .bubbles),
        (.plain, .top0),
        (.top0, .plain),
        (.split, .plain),
    ])
    func otherSettings(made: Text.Variant, now: Text.Variant) async throws {
        let chapter = try await chapter("plain-basic", now)
        let then = try #require(Text.goldens.first { $0.chapter == "plain-basic" && $0.variant == made }).expected
        let current = try #require(Text.goldens.first { $0.chapter == "plain-basic" && $0.variant == now }).expected
        let thenString = then as NSString
        let currentString = current as NSString
        let bodyStart = thenString.range(of: "清晨").location
        var checked = 0
        for start in Self.lineStarts(thenString) where start >= bodyStart {
            let end = Self.lineEnd(from: start, in: thenString)
            let line = thenString.substring(with: NSRange(location: start, length: end - start))
            let probe = String(line.prefix(6))
            let there = currentString.range(of: probe).location
            guard there != NSNotFound, currentString.range(of: probe, options: .backwards).location == there else { continue }
            checked += 1
            let page = Self.moved([Self.page(at: start, in: then)], chapter)?.first ?? Self.page(at: start, in: then)
            #expect(page.position.charOffset == Self.mapped(NSRange(location: there, length: 0), chapter.legacy).location,
                    "\(line.debugDescription)")
            guard end - start >= 10 else { continue }
            // Its text, which a setting may have broken into bubbles since, or joined again.
            let range = NSRange(location: start + 1, length: 9)
            let highlight = Self.moved([Self.highlight(range, in: then)], chapter)?.first ?? Self.highlight(range, in: then)
            let covered = (chapter.engine as NSString).substring(with: NSRange(location: highlight.position.charOffset,
                                                                                length: highlight.length))
            #expect(Self.visible(covered) == Self.visible(thenString.substring(with: range)), "\(line.debugDescription)")
        }
        #expect(checked >= 3)
    }

    // MARK: - Where the excerpt does not read

    static let html = LegacyOnlineTextTests.walked
    static let engine = "第1章甲段落的文字。乙段落的文字。丙段落的文字。"

    func walked() throws -> Chapter {
        Chapter(legacy: try LegacyOnlineText.rebuilt(html: Self.html, engineText: Self.engine,
                                                     settings: Text.settings(), rules: []),
                engine: Self.engine)
    }

    @Test("a bookmark from before the chapter changed moves with its text")
    func chapterChanged() throws {
        let chapter = try walked()
        let then = "\n第1章\n甲段落的文字。\n多出來的一段。\n乙段落的文字。\n丙段落的文字。\n"
        let start = (then as NSString).range(of: "乙").location
        let moved = try #require(Self.moved([Self.page(at: start, in: then)], chapter)?.first)
        #expect(moved.position.charOffset == (Self.engine as NSString).range(of: "乙").location)
        #expect(moved.excerpt.hasPrefix("乙段落的文字。丙"))
        #expect(moved.offsetSpace == OffsetSpace.browserText)
    }

    @Test("an excerpt that reads nowhere leaves the place the legacy text gives it")
    func excerptReadsNowhere() throws {
        let chapter = try walked()
        let start = (Text.walkedLegacy as NSString).range(of: "乙").location
        let bookmark = Bookmark(chapterIndex: Self.spine, chapterTitle: Text.title,
                                position: .init(spineIndex: Self.spine, charOffset: start), excerpt: "完全不同的一段文字內容")
        let moved = try #require(Self.moved([bookmark], chapter)?.first)
        #expect(moved.position.charOffset == (Self.engine as NSString).range(of: "乙").location)
        #expect(moved.excerpt == bookmark.excerpt, "what the reader marked, which nothing else says any more")
        #expect(moved.offsetSpace == OffsetSpace.browserText)
    }

    @Test("a chapter that holds only its preview leaves what is past it as saved, and moves it once whole again")
    func previewOnly() throws {
        let html = "<html><body><article><h1 class=\"yd-chapter-title\">第1章</h1><p>甲段落的文字。</p></article></body></html>"
        let engine = "第1章甲段落的文字。"
        let preview = Chapter(legacy: try LegacyOnlineText.rebuilt(html: html, engineText: engine,
                                                                   settings: Text.settings(), rules: []),
                              engine: engine)
        let start = (Text.walkedLegacy as NSString).range(of: "丙").location
        let past = [Self.highlight(NSRange(location: start, length: 7), in: Text.walkedLegacy),
                    Self.page(at: start, in: Text.walkedLegacy)]
        #expect(Self.moved(past, preview) == nil, "no change to save: not clamped, not stamped")

        // Beside one the preview does hold, which moves.
        let held = Self.highlight((Text.walkedLegacy as NSString).range(of: "甲段落的文字。"), in: Text.walkedLegacy)
        let beside = try #require(Self.moved([held] + past, preview))
        #expect(beside[0].offsetSpace == OffsetSpace.browserText)
        #expect(Array(beside[1...]) == past)

        let whole = try #require(Self.moved(past, try walked()))
        #expect(whole[0].position.charOffset == (Self.engine as NSString).range(of: "丙").location)
        #expect(whole[0].excerpt == "丙段落的文字。")
        #expect(whole.allSatisfy { $0.offsetSpace == OffsetSpace.browserText })
    }

    @Test("a highlight across paragraphs that opens like the engine's text there is still the legacy engine's")
    func longExcerptAcrossParagraphs() throws {
        let first = String(repeating: "天地玄黃宇宙洪荒", count: 7)
        let html = "<html><body><article><p>\(first)</p><p>乙段落的文字。</p></article></body></html>"
        let engine = first + "乙段落的文字。"
        let legacy = try LegacyOnlineText.rebuilt(html: html, engineText: engine, settings: Text.settings(), rules: [])
        let text = legacy.text as NSString
        let start = text.range(of: first).location
        let end = NSMaxRange(text.range(of: "乙段落的文字。"))
        let highlight = Self.highlight(NSRange(location: start, length: end - start), in: legacy.text)
        let moved = try #require(Self.moved([highlight], Chapter(legacy: legacy, engine: engine))?.first)
        #expect(moved.position.charOffset == 0)
        #expect(moved.length == (engine as NSString).length, "to the end of what was marked, no further")
    }

    /// A paid chapter fetched again without its login: the preview holds a long highlight's opening,
    /// and a notice, or nothing, where its end was.
    @Test("a highlight the chapter holds only the opening of keeps its excerpt and its end")
    func partlyHeldHighlight() throws {
        let first = String(String(repeating: "天地玄黃宇宙洪荒", count: 7).prefix(50))
        func chapter(_ second: String?) throws -> Chapter {
            let html = "<html><body><article><p>\(first)</p>\(second.map { "<p>\($0)</p>" } ?? "")</article></body></html>"
            let engine = first + (second ?? "")
            return Chapter(legacy: try LegacyOnlineText.rebuilt(html: html, engineText: engine, settings: Text.settings(),
                                                                rules: []), engine: engine)
        }
        let whole = try chapter("乙段落的文字。")
        let text = whole.legacy.text as NSString
        let start = text.range(of: first).location
        let saved = Self.highlight(NSRange(location: start, length: NSMaxRange(text.range(of: "乙段落")) - start), in: whole.legacy.text)
        #expect(saved.excerpt.hasSuffix("乙段落"))

        // Another text where its end was: its opening is there, and the excerpt still says the rest.
        let noticed = try #require(Self.moved([saved], try chapter("請登入後閱讀全文。"))?.first)
        #expect(noticed.position.charOffset == 0)
        #expect(noticed.excerpt == saved.excerpt)
        // A page bookmark's excerpt likewise.
        let page = Self.page(at: start, in: whole.legacy.text)
        #expect(Self.moved([page], try chapter("請登入後閱讀全文。"))?.first?.excerpt == page.excerpt)

        // Nothing there: left as saved, and moved whole once the chapter is.
        #expect(Self.moved([saved], try chapter(nil)) == nil)
        let moved = try #require(Self.moved([saved], whole)?.first)
        #expect(moved.length == first.count + 3)
        #expect(moved.excerpt == first + "乙段落")
    }

    /// The excerpt is cut at its length limit, and the preview ends past the cut: what the excerpt
    /// says is all there, and the highlight's end is not.
    @Test("a highlight longer than its excerpt waits for a chapter that ends inside it")
    func previewEndsPastTheExcerpt() throws {
        let text = String((0..<150).map { Character(UnicodeScalar(0x4E00 + $0 * 7)!) })
        func chapter(_ length: Int) throws -> Chapter {
            let held = String(text.prefix(length))
            let html = "<html><body><article><p>\(held)</p></article></body></html>"
            return Chapter(legacy: try LegacyOnlineText.rebuilt(html: html, engineText: held, settings: Text.settings(),
                                                                rules: []), engine: held)
        }
        let whole = try chapter(150)
        let saved = Self.highlight((whole.legacy.text as NSString).range(of: String(text.prefix(140))), in: whole.legacy.text)
        #expect(saved.length == 140 && saved.excerpt.count == Bookmark.highlightExcerptLength)
        #expect(Self.moved([saved], try chapter(100)) == nil)
        #expect(Self.moved([saved], whole)?.first?.length == 140)
    }

    @Test("a place inside a translation goes back to its paragraph")
    func translation() throws {
        let chapter = try walked()
        let start = (Text.walkedLegacy as NSString).range(of: "乙").location
        let bookmark = Self.highlight(NSRange(location: start, length: 3), in: Text.walkedLegacy, translationOffset: 12)
        let moved = try #require(Self.moved([bookmark], chapter)?.first)
        #expect(moved.position.translationOffset == nil)
        #expect(moved.position.charOffset == (Self.engine as NSString).range(of: "乙").location)
        #expect(moved.length == 3)
    }

    @Test("stamped bookmarks, other chapters' and those this device cannot show stay")
    func untouched() throws {
        let chapter = try walked()
        let start = (Text.walkedLegacy as NSString).range(of: "乙").location
        var stamped = Self.page(at: start, in: Text.walkedLegacy)
        stamped.offsetSpace = OffsetSpace.browserText
        let elsewhere = Bookmark(chapterIndex: Self.spine + 1, chapterTitle: Text.title,
                                 position: .init(spineIndex: Self.spine + 1, charOffset: start), excerpt: "乙段落的文字。")
        #expect(Self.moved([stamped, elsewhere], chapter) == nil)
        let apart = Self.page(at: start, in: Text.walkedLegacy)
        #expect(LegacyBookmarks.moved([apart], spine: Self.spine, legacy: chapter.legacy, engineText: Self.engine,
                                            indexesReadText: { _ in false }) == nil)
    }

    @Test("a chapter's opening stays its opening")
    func chapterOpening() throws {
        let chapter = try walked()
        #expect(Self.placesMoved([Self.page(at: 0, in: Text.walkedLegacy)], chapter) == nil)
    }

    // MARK: - The record

    @Test("the stamp is written only when present")
    func stampEncoding() throws {
        let bookmark = Self.page(at: 0, in: Text.walkedLegacy)
        let plain = try JSONEncoder().encode(bookmark)
        #expect(!(String(data: plain, encoding: .utf8) ?? "").contains("offsetSpace"))
        var stamped = bookmark
        stamped.offsetSpace = OffsetSpace.browserText
        #expect(try JSONDecoder().decode(Bookmark.self, from: JSONEncoder().encode(stamped)).offsetSpace
            == OffsetSpace.browserText)
        #expect(try JSONDecoder().decode(Bookmark.self, from: plain).offsetSpace == nil)
    }

    @Test("the store moves a chapter's bookmarks and saves them")
    func store() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BookStore(metadataFileURL: directory.appendingPathComponent("books.json"))
        var book = ReadingBook(title: "Test", author: "Test", contentFilename: "book.txt")
        let start = (Text.walkedLegacy as NSString).range(of: "乙").location
        book.bookmarks = [Self.page(at: start, in: Text.walkedLegacy)]
        store.saveReadingBook(book)
        let chapter = try walked()

        #expect(store.moveLegacyBookmarks(bookId: book.id, spine: Self.spine, legacy: chapter.legacy,
                                                engineText: Self.engine))
        let saved = try #require(store.readingBook(id: book.id)?.bookmarks.first)
        #expect(saved.position.charOffset == (Self.engine as NSString).range(of: "乙").location)
        #expect(saved.offsetSpace == OffsetSpace.browserText)
        #expect(!store.moveLegacyBookmarks(bookId: book.id, spine: Self.spine, legacy: chapter.legacy,
                                                 engineText: Self.engine))
    }

    @Test("an online chapter holds a legacy bookmark until it is moved, or stamped where it stays")
    func holdsUntilStamped() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BookStore(metadataFileURL: directory.appendingPathComponent("books.json"))
        var book = ReadingBook(title: "Online", author: "Test", contentFilename: "")
        book.isOnline = true
        book.bookmarks = [Self.page(at: 0, in: Text.walkedLegacy)]
        store.saveReadingBook(book)
        var epub = ReadingBook(title: "EPUB", author: "Test", contentFilename: "book_epub.json")
        epub.bookmarks = book.bookmarks
        store.saveReadingBook(epub)
        let chapter = try walked()

        #expect(store.holdsLegacyBookmarks(bookId: book.id, spine: Self.spine))
        #expect(!store.holdsLegacyBookmarks(bookId: book.id, spine: Self.spine + 1))
        #expect(!store.holdsLegacyBookmarks(bookId: epub.id, spine: Self.spine), "an EPUB's never moved engines")
        #expect(store.moveLegacyBookmarks(bookId: book.id, spine: Self.spine, legacy: chapter.legacy,
                                                engineText: Self.engine))
        let saved = try #require(store.readingBook(id: book.id)?.bookmarks.first)
        #expect(saved.position.charOffset == 0, "a chapter's opening stays its opening")
        #expect(saved.offsetSpace == OffsetSpace.browserText)
        #expect(!store.holdsLegacyBookmarks(bookId: book.id, spine: Self.spine), "its legacy string is not rebuilt again")
    }

    @Test("a bookmark made in an online book is counted in the engine's text; one in an EPUB keeps no stamp")
    func newBookmarksStamped() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = BookStore(metadataFileURL: directory.appendingPathComponent("books.json"))
        var online = ReadingBook(title: "Online", author: "Test", contentFilename: "")
        online.isOnline = true
        let epub = ReadingBook(title: "EPUB", author: "Test", contentFilename: "book_epub.json")
        store.saveReadingBook(online)
        store.saveReadingBook(epub)
        for book in [online, epub] {
            store.addBookmark(bookId: book.id, bookmark: Bookmark(
                chapterIndex: 0, chapterTitle: "一", position: .init(spineIndex: 0, charOffset: 3), excerpt: "甲乙丙丁"))
            #expect(store.togglePageBookmark(bookId: book.id, chapterIndex: 1, chapterTitle: "二",
                                             range: ReaderPageBookmarkRange(spineIndex: 1, startOffset: 5), excerpt: "戊己庚辛"))
            store.addTextAnnotation(bookId: book.id, chapterIndex: 2, chapterTitle: "三",
                                    position: .init(spineIndex: 2, charOffset: 7), length: 4, excerpt: "壬癸子丑",
                                    style: .highlight)
        }
        let stamps = { (id: UUID) in store.readingBook(id: id)?.bookmarks.map(\.offsetSpace) ?? [] }
        #expect(stamps(online.id) == [OffsetSpace.browserText, OffsetSpace.browserText, OffsetSpace.browserText])
        #expect(stamps(epub.id) == [nil, nil, nil])
    }
}
