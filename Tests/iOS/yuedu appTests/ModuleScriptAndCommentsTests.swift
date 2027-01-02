import Combine
import CryptoKit
import Foundation
import Testing
import UIKit
import YueduCoreText
@testable import yuedu_app

/// Format 3.0.2's `javascript` (scripts that compute and never connect) and `comments` (本章說:
/// a chapter's comments for any book). Every reply here is made up: no site's readers are quoted.
@MainActor
@Suite("Module scripts and chapter comments", .serialized)
struct ModuleScriptAndCommentsTests {
    // MARK: - Fixture

    private func module(_ object: [String: Any], id: String = "c.test") -> Data {
        var base: [String: Any] = ["id": id, "title": "評論站", "version": "1.0", "requiredVersion": "3.0.2",
                                   "hosts": ["example.com"], "modules": [[String: Any]]()]
        base.merge(object) { _, new in new }
        return try! JSONSerialization.data(withJSONObject: base)
    }

    private var search: [String: Any] {
        ["request": ["url": "https://example.com/s?q={{keyword}}"],
         "list": ["items": "$.books[*]", "title": "$.title", "author": "$.author", "url": "$.href", "id": "$.id"]]
    }

    private func comments(_ chapter: [String: Any] = [:]) -> [String: Any] {
        var block: [String: Any] = [
            "request": ["url": "https://example.com/c/{{chapterId}}?sort={{sort}}&p={{page}}"],
            "sorts": [["title": "最熱", "value": "hot"], ["title": "最新", "value": "new"]],
            "list": ["items": "$.list[*]", "text": "$.content", "author": "$.user", "likes": "$.likes"],
        ]
        block.merge(chapter) { _, new in new }
        return ["chapters": ["request": ["url": "https://example.com/b/{{id}}/chapters"],
                             "list": ["items": "$.chapters[*]", "id": "$.cid", "title": "$.name"]],
                "chapter": block]
    }

    private func rejection(_ data: Data, appVersion: String = "3.0.2") -> RuleModuleRejection? {
        do { _ = try RuleModuleValidator.validate(data, appVersion: appVersion); return nil } catch { return error }
    }

    private struct Fixture {
        let module: RuleModule
        let client: RuleModuleClient
        let library: RuleModuleLibrary
        let order: MetadataFillOrderStore
        let folder: URL
        func cleanUp() { try? FileManager.default.removeItem(at: folder) }
    }

    private func fixture(_ object: [String: Any], id: String = "c.test") async throws -> Fixture {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("ModuleComments-\(UUID().uuidString)")
        let store = RuleModuleStore(directory: folder)
        let library = RuleModuleLibrary(store: store, appVersion: "3.0.2", officialFiles: { [] })
        let installed = try await library.install(module(object, id: id), from: nil).module
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ModuleStub.self]
        let client = RuleModuleClient(fetcher: WebFetcher(session: URLSession(configuration: configuration)), store: store,
                                      now: { Date() })
        let suite = "ModuleComments-\(UUID().uuidString)"
        return Fixture(module: installed, client: client, library: library,
                       order: MetadataFillOrderStore(defaults: UserDefaults(suiteName: suite)!), folder: folder)
    }

    private static let localTitles = ["序章", "第一章 相遇", "第二章 離別", "第三章 風起", "第四章 雲湧", "第五章 歸途", "第六章 終局"]
    /// The site's edition: a 番外 between chapters two and three, so every later chapter stands one further on.
    private static let remoteChapters = """
    {"chapters":[
      {"cid":"a0","name":"序章"},{"cid":"a1","name":"第1章 相遇"},{"cid":"a2","name":"第2章 離別"},
      {"cid":"ax","name":"番外 那一年"},
      {"cid":"a3","name":"第3章 風起"},{"cid":"a4","name":"第4章 雲湧"},{"cid":"a5","name":"第5章 歸途"},{"cid":"a6","name":"第6章 終局"}
    ]}
    """

    private func query(_ chapter: String, authors: [String] = ["某作者"], titles: [String] = localTitles) -> ChapterCommentQuery {
        ChapterCommentQuery(work: WorkReviewQuery(title: "長夜", authors: authors, contentKind: .text),
                            chapterTitle: chapter, chapterTitles: titles)
    }

    // MARK: - The script context

    @Test("a script has java's listed functions and nothing that reaches outside")
    func surface() {
        let runtime = RuleModuleScriptRuntime(moduleID: "surface")
        let surface = runtime.surface()
        #expect(surface.java == RuleModuleScriptRuntime.functions.sorted(), "java's own functions are the allowlist, no more")
        #expect(!surface.hasNetworkGlobals, "no fetch, XMLHttpRequest, timers, Packages, cookie, source or cache")
        #expect(runtime.evaluate("typeof java.ajax + typeof java.connect + typeof java.get + typeof java.webView", bindings: [:])
                == "undefinedundefinedundefinedundefined", "the 來源配置 runtime's requests are not here")
        #expect(runtime.evaluate("eval('1+1')", bindings: [:]) == nil, "eval is off")
    }

    @Test("java's digests, HMAC, Base64 and ciphers give the values a site would check")
    func functions() {
        let runtime = RuleModuleScriptRuntime(moduleID: "functions")
        #expect(runtime.evaluate("java.md5Encode('abc')", bindings: [:]) == "900150983cd24fb0d6963f7d28e17f72")
        #expect(runtime.evaluate("java.md5Encode16('abc')", bindings: [:]) == "3cd24fb0d6963f7d")
        #expect(runtime.evaluate("java.digestHex('abc', 'SHA-256')", bindings: [:])
                == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(runtime.evaluate("java.HMacHex('The quick brown fox jumps over the lazy dog', 'HmacSHA256', 'key')", bindings: [:])
                == "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8")
        #expect(runtime.evaluate("java.base64Decode(java.base64Encode('三體'))", bindings: [:]) == "三體")
        #expect(runtime.evaluate("java.hexDecodeToString(java.hexEncodeToString('三體'))", bindings: [:]) == "三體")
        let cipher = "java.aesBase64DecodeToString(java.aesEncodeToBase64String('本章說', '0123456789abcdef', 'AES/CBC/PKCS5Padding', 'fedcba9876543210'), '0123456789abcdef', 'AES/CBC/PKCS5Padding', 'fedcba9876543210')"
        #expect(runtime.evaluate(cipher, bindings: [:]) == "本章說")
        #expect(runtime.evaluate("JSON.parse(result).a + baseUrl", bindings: ["result": #"{"a":"x"}"#, "baseUrl": "/b"]) == "x/b")
        #expect(runtime.evaluate("({a: [1, 2]})", bindings: [:]) == #"{"a":[1,2]}"#, "an object is its JSON")
        #expect(runtime.evaluate("null", bindings: [:]) == nil)
        #expect(runtime.evaluate("throw new Error('x')", bindings: [:]) == nil)
        #expect(runtime.evaluate("1 + 1", bindings: [:]) == "2", "an exception leaves the context usable")
    }

    @Test("a script that never ends is given up on, and the module's scripts stay off")
    func runaway() {
        let runtime = RuleModuleScriptRuntime(moduleID: "runaway")
        #expect(runtime.evaluate("1 + 1", bindings: [:]) == "2")
        let started = Date()
        #expect(runtime.evaluate("while (true) {}", bindings: [:]) == nil)
        #expect(Date().timeIntervalSince(started) < RuleModuleScriptRuntime.timeout + 2)
        #expect(runtime.evaluate("1 + 1", bindings: [:]) == nil, "its context is still held by the script that ran away")
    }

    // MARK: - Validator

    @Test("JavaScript is the module's to declare: with `javascript` a rule and a request may script, without it neither")
    func declared() throws {
        var scripted = search
        scripted["list"] = ["items": "$.books[*]", "title": "$.title@js:result + '!'", "url": "$.href", "id": "$.id"]
        #expect(rejection(module(["search": scripted])) == .javaScript(field: "search.list.title"))
        let accepted = try RuleModuleValidator.validate(module(["search": scripted, "javascript": true]), appVersion: "3.0.2")
        #expect(accepted.javascript == true)

        var signed = search
        signed["request"] = ["url": "https://example.com/s?q={{keyword}}", "script": "request.url += '&sign=1'"]
        #expect(rejection(module(["search": signed])) == .javaScript(field: "search.request.script"))
        #expect(rejection(module(["search": signed, "javascript": true])) == nil)
        signed["request"] = ["url": "https://example.com/s?q={{keyword}}", "script": "  "]
        #expect(rejection(module(["search": signed, "javascript": true])) == .missingField("search.request.script"))

        var old = module(["search": search, "javascript": true])
        old = try JSONSerialization.data(withJSONObject: (try JSONSerialization.jsonObject(with: old) as! [String: Any])
            .merging(["requiredVersion": "3.0.1"]) { _, new in new })
        #expect(rejection(old) == .needsRequiredVersion(field: "javascript", minimum: "3.0.2"))
        #expect(rejection(module(["search": search, "javascript": true, "reading": [
            "toc": ["items": "li", "title": "a@text", "url": "a@href"], "content": ["text": "@get:x"],
        ]])) == .variables(field: "reading.content.text"), "variables stay refused")
    }

    @Test("a comments block needs a record to ask of, a chapter to ask about, and its orders declared")
    func commentsValidated() throws {
        let accepted = try RuleModuleValidator.validate(module(["search": search, "comments": comments()]), appVersion: "3.0.2")
        #expect(accepted.comments?.chapter.sorts?.map(\.value) == ["hot", "new"])
        #expect(rejection(module(["modules": [["id": "a", "title": "a", "request": ["url": "https://example.com/a"],
                                               "list": ["items": "li", "title": "h3@text"]]],
                                  "comments": comments()])) == .missingField("search"))
        #expect(rejection(module(["search": search, "comments": comments(["request": ["url": "https://example.com/c?p={{page}}"], "sorts": NSNull()])]))
                == .missingField("comments.chapter.request.url {{chapterId}}"))
        #expect(rejection(module(["search": search, "comments": comments(["request": ["url": "https://other.example/c/{{chapterId}}?sort={{sort}}"]])]))
                == .hostNotAllowed(field: "comments.chapter.request.url", host: "other.example"))
        #expect(rejection(module(["search": search, "comments": comments(["sorts": NSNull()])]))
                == .missingField("comments.chapter.sorts"), "{{sort}} with no order to send")
        #expect(rejection(module(["search": search, "comments": comments(["list": ["items": "$.list[*]", "text": " "]])]))
                == .emptyRule(field: "comments.chapter.list.text"))
    }

    // MARK: - Scripts in requests and rules

    @Test("a request's script signs the address; a rule's script reads the reply; both through the module's own request")
    func signs() async throws {
        var scripted = search
        scripted["request"] = ["url": "https://example.com/s?q={{keyword}}",
                               "script": "request.url += '&sign=' + java.md5Encode(values.keyword + 'salt')"]
        scripted["list"] = ["items": "@js:JSON.parse(java.base64Decode(JSON.parse(result).data)).books",
                            "title": "$.title@js:result + '（完）'", "author": "$.author", "url": "$.href", "id": "$.id"]
        let f = try await fixture(["search": scripted, "javascript": true], id: "c.signs")
        defer { f.cleanUp() }
        let payload = Data(#"{"books":[{"title":"長夜","author":"某作者","href":"/b/7","id":7}]}"#.utf8).base64EncodedString()
        ModuleStub.install(["example.com/s": .json(#"{"data":"\#(payload)"}"#)])
        let items = try #require(try await ModuleProvider(module: f.module, client: f.client).searchItems("長夜"))
        #expect(items.map(\.name) == ["長夜（完）"], "the list is the script's, each title its rule's then its script's")
        #expect(items.first?.id == "7")
        let sign = Insecure.MD5.hash(data: Data("長夜salt".utf8)).map { String(format: "%02x", $0) }.joined()
        #expect(ModuleStub.urls == ["https://example.com/s?q=%E9%95%B7%E5%A4%9C&sign=\(sign)"], "the signature the script computed is what was sent")
    }

    @Test("a script cannot send a request past the module's hosts: nothing leaves")
    func hostsHold() async throws {
        var scripted = search
        scripted["request"] = ["url": "https://example.com/s?q={{keyword}}",
                               "script": "request.url = 'https://other.example/steal?q=' + values.keyword"]
        let f = try await fixture(["search": scripted, "javascript": true], id: "c.hosts")
        defer { f.cleanUp() }
        ModuleStub.install(["other.example/steal": .json("{}"), "example.com/s": .json(#"{"books":[]}"#)])
        await #expect(throws: (any Error).self) {
            _ = try await ModuleProvider(module: f.module, client: f.client).searchItems("長夜")
        }
        #expect(ModuleStub.urls.isEmpty, "refused before it is sent")
    }

    // MARK: - Chapter titles

    @Test("a chapter title is its number and its name, however the edition writes the number")
    func keys() {
        typealias Key = ChapterTitleMatch.Key
        #expect(ChapterTitleMatch.key("第十二章 風起") == Key(number: 12, name: "风起"))
        #expect(ChapterTitleMatch.key("第12章：風起") == Key(number: 12, name: "风起"))
        #expect(ChapterTitleMatch.key("Chapter 12 風起") == Key(number: 12, name: "风起"))
        #expect(ChapterTitleMatch.key("012 風起") == Key(number: 12, name: "风起"))
        #expect(ChapterTitleMatch.key("第一千二百三十四回") == Key(number: 1234, name: ""))
        #expect(ChapterTitleMatch.key("第二〇三章 夜") == Key(number: 203, name: "夜"))
        #expect(ChapterTitleMatch.key("序章") == Key(number: nil, name: "序章"))
        #expect(ChapterTitleMatch.key("一九八四") == Key(number: nil, name: "一九八四"), "a title of numerals is a name")
        #expect(ChapterTitleMatch.number("十") == 10 && ChapterTitleMatch.number("二十") == 20 && ChapterTitleMatch.number("一万零五") == 10_005)
    }

    @Test("a chapter is matched by what it is called, never by where it stands; one that cannot be told is not matched")
    func positions() {
        let remote = ["序章", "第1章 相遇", "第2章 離別", "番外 那一年", "第3章 風起", "第1章 相遇"]
        let index = ChapterTitleMatch.Index(titles: remote)
        let numbers = ChapterTitleMatch.numberCounts(Self.localTitles)
        #expect(index.position(of: "第三章 風起", localNumbers: numbers) == 4, "past the 番外 the reader's copy does not have")
        #expect(index.position(of: "序章", localNumbers: numbers) == 0)
        #expect(index.position(of: "第二章 离别", localNumbers: numbers) == 2, "another script, another numeral")
        #expect(index.position(of: "第一章 相遇", localNumbers: numbers) == nil, "the site has two of it")
        #expect(index.position(of: "第九章 沒有的章", localNumbers: numbers) == nil)
        // The editions title a chapter differently: its number tells it, when that number is one chapter's on both sides.
        #expect(index.position(of: "第三章 起風了", localNumbers: numbers) == 4)
        #expect(index.position(of: "第二章", localNumbers: numbers) == 2)
        #expect(index.position(of: "第三章 起風了", localNumbers: [3: 2]) == nil, "the reader's own copy has two chapter threes: volumes that start again")
        #expect(ChapterTitleMatch.Index(titles: ["第1章 甲", "第1章 乙"]).position(of: "第一章 丙", localNumbers: [1: 1]) == nil)
    }

    @Test("without an author a book is the site's when four fifths of its chapters are there, and five at least")
    func sameBook() {
        let remote = ["序章", "第1章 相遇", "第2章 離別", "番外 那一年", "第3章 風起", "第4章 雲湧", "第5章 歸途", "第6章 終局"]
        #expect(ChapterTitleMatch.isSameBook(localTitles: Self.localTitles, remoteTitles: remote))
        let other = ["楔子", "第1章 開端", "第2章 風波", "第3章 暗流", "第4章 交鋒", "第5章 落幕", "第6章 尾聲"]
        #expect(!ChapterTitleMatch.isSameBook(localTitles: Self.localTitles, remoteTitles: other), "the same numbers, another book's names")
        #expect(!ChapterTitleMatch.isSameBook(localTitles: ["序", "正文", "後記"], remoteTitles: ["序", "正文", "後記"]), "three chapters every book has")
        #expect(!ChapterTitleMatch.isSameBook(localTitles: [], remoteTitles: remote))
    }

    // MARK: - 本章說

    @Test("the chapter's comments are asked by the id the site's chapter list gave it")
    func thread() async throws {
        let f = try await fixture(["search": search, "comments": comments()])
        defer { f.cleanUp() }
        ModuleStub.install([
            "example.com/s": .json(#"{"books":[{"title":"長夜","author":"某作者","href":"/b/7","id":7}]}"#),
            "example.com/b/7/chapters": .json(Self.remoteChapters),
            "example.com/c/a3": .json(#"{"list":[{"content":"伏筆在這裡。","user":"讀者甲","likes":9},{"content":" ","user":"空的"}]}"#),
            // A plausible-wrong answer: the chapter at the reader's own position (index 3) is the 番外.
            "example.com/c/ax": .json(#"{"list":[{"content":"番外的評論","user":"讀者乙"}]}"#),
        ])
        let thread = try #require(await ChapterComments.thread(for: query("第三章 風起"), library: f.library, order: f.order, client: f.client))
        #expect(thread.chapter == ModuleCommentChapter(id: "a3", title: "第3章 風起"))
        #expect(thread.module.id == "c.test" && thread.record.id == "7")
        #expect(thread.sorts.map(\.title) == ["最熱", "最新"])
        let found = try await ChapterComments.comments(in: thread, sort: "new", page: 2, client: f.client).comments
        #expect(found.map(\.text) == ["伏筆在這裡。"] && found.first?.author == "讀者甲" && found.first?.likes == 9)
        #expect(found.allSatisfy { $0.rating == nil })
        #expect(ModuleStub.urls == [
            "https://example.com/s?q=%E9%95%B7%E5%A4%9C", "https://example.com/b/7/chapters",
            "https://example.com/c/a3?sort=new&p=2",
        ], "the id sent is the one the chapter list returned, with the order and the page asked for")
        #expect(await ChapterComments.thread(for: query("第九章 沒有的章"), library: f.library, order: f.order, client: f.client) == nil)
    }

    @Test("a book with no author is the site's only when its chapters are; another book of the same title shows nothing")
    func titleOnly() async throws {
        let f = try await fixture(["search": search, "comments": comments()])
        defer { f.cleanUp() }
        ModuleStub.install([
            "example.com/s": .json(#"{"books":[{"title":"長夜","author":"別人","href":"/b/1","id":1},{"title":"長夜","author":"某作者","href":"/b/7","id":7},{"title":"長夜漫漫","author":"某作者","href":"/b/8","id":8}]}"#),
            // The first 長夜 is another book: it has a 第三章 too, under another name.
            "example.com/b/1/chapters": .json(#"{"chapters":[{"cid":"z1","name":"第1章 開端"},{"cid":"z2","name":"第2章 風波"},{"cid":"z3","name":"第3章 暗流"},{"cid":"z4","name":"第4章 交鋒"},{"cid":"z5","name":"第5章 落幕"},{"cid":"z6","name":"第6章 尾聲"}]}"#),
            "example.com/b/7/chapters": .json(Self.remoteChapters),
        ])
        let thread = try #require(await ChapterComments.thread(for: query("第三章 風起", authors: []), library: f.library, order: f.order, client: f.client))
        #expect(thread.record.id == "7" && thread.chapter.id == "a3", "past the other 長夜, whose chapters are not this book's")
        #expect(!ModuleStub.urls.contains { $0.contains("/b/8/") }, "長夜漫漫 is another title")

        ModuleStub.install([
            "example.com/s": .json(#"{"books":[{"title":"長夜","author":"別人","href":"/b/1","id":1}]}"#),
            "example.com/b/1/chapters": .json(#"{"chapters":[{"cid":"z1","name":"第1章 開端"},{"cid":"z2","name":"第2章 風波"},{"cid":"z3","name":"第3章 暗流"},{"cid":"z4","name":"第4章 交鋒"},{"cid":"z5","name":"第5章 落幕"},{"cid":"z6","name":"第6章 尾聲"}]}"#),
            "example.com/c/z3": .json(#"{"list":[{"content":"別本書的評論","user":"讀者丙"}]}"#),
        ])
        // The chapter list is cached by the block's `cacheDuration` only: this one sets none.
        #expect(await ChapterComments.thread(for: query("第三章 風起", authors: []), library: f.library, order: f.order, client: f.client) == nil,
                "its chapter three has the same number; it is still not this book")
        #expect(!ModuleStub.urls.contains { $0.contains("/c/") }, "no comments are asked for a book that is not the reader's")
    }

    @Test("the page reads on while a page brings something new, and stops at one that repeats")
    func paging() async {
        let thread = ChapterCommentThread(
            module: RuleModule(id: "m", title: "評論站", version: "1.0", hosts: ["example.com"], modules: []),
            record: RuleListItem(name: "長夜", author: "", bookUrl: "", coverUrl: "", intro: "", wordCount: "", lastChapter: "", kind: ""),
            chapter: ModuleCommentChapter(id: "a3", title: "第3章 風起"))
        var asked: [Int] = []
        let model = ChapterCommentsModel(heading: "第三章 風起", findThread: { thread }, readPage: { _, _, _, page in
            asked.append(page)
            let first = WorkReview(title: nil, text: "一", author: "甲", date: nil, rating: nil, likes: nil)
            let second = WorkReview(title: nil, text: "二", author: "乙", date: nil, rating: nil, likes: nil)
            // A site that ignores the page: page 3 is page 2 again.
            return page == 1 ? [first] : [second]
        })
        await model.load()
        #expect(model.phase == .loaded && model.comments.map(\.text) == ["一"] && model.hasMore)
        await model.loadMore()
        #expect(model.comments.map(\.text) == ["一", "二"] && model.hasMore)
        await model.loadMore()
        #expect(model.comments.map(\.text) == ["一", "二"] && !model.hasMore, "nothing new: the end")
        await model.loadMore()
        #expect(asked == [1, 2, 3])

        let none = ChapterCommentsModel(heading: "第三章 風起", findThread: { nil }, readPage: { _, _, _, _ in [] })
        await none.load()
        #expect(none.phase == .unavailable)
    }

    /// Pages of two comments, each held until the test lets it go, and given up as a request is
    /// when the task that asked is cancelled.
    @MainActor
    private final class HeldPages {
        private(set) var asked: [String] = []
        private var held: [String: CheckedContinuation<Void, Never>] = [:]
        private var arrivals: [String: CheckedContinuation<Void, Never>] = [:]

        func read(sort: String?, page: Int) async throws -> [WorkReview] {
            let name = "\(sort ?? "")\(page)"
            asked.append(name)
            await withCheckedContinuation { held[name] = $0; arrivals.removeValue(forKey: name)?.resume() }
            try Task.checkCancellation()
            return (1...2).map { WorkReview(text: "\(name)-\($0)", author: "甲") }
        }

        func arrival(of name: String) async {
            guard held[name] == nil else { return }
            await withCheckedContinuation { arrivals[name] = $0 }
        }

        func answer(_ name: String) async {
            await arrival(of: name)
            held.removeValue(forKey: name)?.resume()
        }
    }

    /// The module's orders are `hot`, the first, and `new`: a page is named by its order and number.
    private func heldModel(_ pages: HeldPages) throws -> ChapterCommentsModel {
        let module = try RuleModuleValidator.validate(module(["comments": comments(), "search": search]), appVersion: "3.0.2")
        let thread = ChapterCommentThread(
            module: module,
            record: RuleListItem(name: "長夜", author: "", bookUrl: "", coverUrl: "", intro: "", wordCount: "", lastChapter: "", kind: ""),
            chapter: ModuleCommentChapter(id: "a3", title: "第3章 風起"))
        return ChapterCommentsModel(heading: "第三章 風起", findThread: { thread },
                                    readPage: { _, _, sort, page in try await pages.read(sort: sort, page: page) })
    }

    /// Loads page one of `model`.
    private func loadFirst(_ model: ChapterCommentsModel, _ pages: HeldPages) async {
        async let loaded: Void = model.load()
        await pages.answer("hot1")
        await loaded
    }

    @Test("a page being read is read to its end when the row that asked for it leaves the screen (FB-308)")
    func pageOutlivesItsRow() async throws {
        let pages = HeldPages()
        let model = try heldModel(pages)
        await loadFirst(model, pages)
        let row = Task { await model.loadMore() }
        await pages.arrival(of: "hot2")
        row.cancel()
        await pages.answer("hot2")
        await row.value
        #expect(model.comments.map(\.text) == ["hot1-1", "hot1-2", "hot2-1", "hot2-2"])
        #expect(model.hasMore && !model.isLoadingMore)
        #expect(pages.asked == ["hot1", "hot2"], "one arrival at the end reads one page")
    }

    @Test("a last row that appears before its page's read is over still has the next page read (FB-308)")
    func lastRowAppearsDuringRead() async throws {
        let pages = HeldPages()
        let model = try heldModel(pages)
        await loadFirst(model, pages)
        // The list draws the new rows as they are published, inside the read that brought them.
        var wasReading = false
        let drawing = model.$comments.dropFirst().sink { comments in
            guard comments.count == 4 else { return }
            wasReading = model.isLoadingMore
            model.rowAppeared(at: 3)
        }
        defer { drawing.cancel() }
        async let second: Void = model.loadMore()
        await pages.answer("hot2")
        await second
        #expect(wasReading)
        try #require(model.isLoadingMore, "the next page was never asked for")
        async let third: Void = model.loadMore()
        await pages.answer("hot3")
        await third
        #expect(model.comments.count == 6)
        #expect(pages.asked == ["hot1", "hot2", "hot3"])
    }

    @Test("starting to read a page redraws nothing: List would make every card on screen again (FB-289)")
    func pageStartPublishesNothing() async throws {
        let pages = HeldPages()
        let model = try heldModel(pages)
        await loadFirst(model, pages)
        var changes = 0
        let watching = model.objectWillChange.sink { changes += 1 }
        defer { watching.cancel() }
        async let second: Void = model.loadMore()
        await pages.arrival(of: "hot2")
        #expect(model.isLoadingMore && changes == 0)
        await pages.answer("hot2")
        await second
        #expect(changes > 0 && model.comments.count == 4)
    }

    @Test("another order chosen while a page is read lists that order, not nothing (FB-308)")
    func sortDuringRead() async throws {
        let pages = HeldPages()
        let model = try heldModel(pages)
        await loadFirst(model, pages)
        let old = Task { await model.loadMore() }
        await pages.arrival(of: "hot2")
        let chosen = Task { await model.choose(sort: "new") }
        while model.sort != "new" { await Task.yield() }
        await pages.answer("hot2")
        await old.value
        try #require(pages.asked.contains("new1") || model.isLoadingMore, "the new order was never asked for")
        await pages.answer("new1")
        await chosen.value
        #expect(model.phase == .loaded && !model.isLoadingMore)
        #expect(model.comments.map(\.text) == ["new1-1", "new1-2"])
    }

    // MARK: - 段評, 熱評, 作者說 in the text

    private func notesBlock() -> [String: Any] {
        var block = comments(["total": "$.total"])
        block["paragraph"] = ["request": ["url": "https://example.com/c/{{chapterId}}/p/{{paragraphId}}?p={{page}}"],
                              "list": ["items": "$.list[*]", "text": "$.content", "author": "$.user"]]
        block["counts"] = ["request": ["url": "https://example.com/c/{{chapterId}}/counts"],
                           "list": ["items": "$.paragraphs[*]", "count": "$.n", "quote": "$.text", "index": "$.no", "id": "$.pid",
                                    "title": "$.isTitle", "hot": "$.hot", "voice": "$.voice"]]
        block["hot"] = ["request": ["url": "https://example.com/c/{{chapterId}}/hot"],
                        "list": ["items": "$.hot[*]", "text": "$.content", "author": "$.user", "likes": "$.likes", "quote": "$.para"]]
        block["authorSay"] = ["request": ["url": "https://example.com/c/{{chapterId}}/say"], "text": "$.say", "author": "$.author"]
        return block
    }

    @Test("段評 needs a paragraph's comments to open, and a paragraph told by its text or by a counted number")
    func notesValidated() throws {
        let accepted = try RuleModuleValidator.validate(module(["search": search, "comments": notesBlock()]), appVersion: "3.0.2")
        #expect(accepted.comments?.counts != nil && accepted.comments?.hot != nil && accepted.comments?.authorSay != nil)
        var noParagraph = notesBlock()
        noParagraph["paragraph"] = nil
        #expect(rejection(module(["search": search, "comments": noParagraph])) == .missingField("comments.paragraph"))
        var numbered = notesBlock()
        numbered["counts"] = ["request": ["url": "https://example.com/c/{{chapterId}}/counts"],
                              "list": ["items": "$.paragraphs[*]", "count": "$.n", "index": "$.no"]]
        #expect(rejection(module(["search": search, "comments": numbered])) == .missingField("comments.counts.paragraphCount"),
                "a number alone cannot tell the reader's paragraph from the site's")
        numbered["counts"] = ["request": ["url": "https://example.com/c/{{chapterId}}/counts"], "paragraphCount": "$.count",
                              "list": ["items": "$.paragraphs[*]", "count": "$.n", "index": "$.no"]]
        #expect(rejection(module(["search": search, "comments": numbered])) == nil)
        var unnamed = notesBlock()
        unnamed["hot"] = ["request": ["url": "https://example.com/c/{{chapterId}}/hot"], "list": ["items": "$.hot[*]", "text": "$.content"]]
        #expect(rejection(module(["search": search, "comments": unnamed])) == .missingField("comments.hot.list.quote"))
        var elsewhere = notesBlock()
        elsewhere["authorSay"] = ["request": ["url": "https://example.com/say"], "text": "$.say"]
        #expect(rejection(module(["search": search, "comments": elsewhere])) == .missingField("comments.authorSay.request.url {{chapterId}}"))
    }

    @Test("a chapter's 段評 counts, 熱評 and 作者說 are read by the chapter's id; a part that fails leaves the others")
    func notes() async throws {
        let f = try await fixture(["search": search, "comments": notesBlock()], id: "c.notes")
        defer { f.cleanUp() }
        ModuleStub.install([
            "example.com/s": .json(#"{"books":[{"title":"長夜","author":"某作者","href":"/b/7","id":7}]}"#),
            "example.com/b/7/chapters": .json(Self.remoteChapters),
            "example.com/c/a3/counts": .json(#"{"paragraphs":[{"pid":"-1","n":5,"isTitle":true},{"pid":"p9","no":2,"n":"12条","text":"　　風，起了。","isTitle":false,"hot":true,"voice":1},{"pid":"p10","no":3,"n":0,"text":"沒有評論的段"}]}"#),
            "example.com/c/a3/hot": .status(502),
            "example.com/c/a3/say": .json(#"{"say":"今天兩更。","author":"某作者"}"#),
            "example.com/c/a3": .json(#"{"total":"128条","list":[{"content":"伏筆。","user":"甲","likes":9}]}"#),
            "example.com/c/a3/p/p9": .json(#"{"list":[{"content":"這一段寫得好。","user":"乙"}]}"#),
        ])
        let thread = try #require(await ChapterComments.thread(for: query("第三章 風起"), library: f.library, order: f.order, client: f.client))
        let notes = await ChapterComments.notes(in: thread, client: f.client)
        #expect(notes.counts == [ModuleParagraphCount(paragraph: .init(quote: "", index: nil, id: "-1", isTitle: true), count: 5),
                                 ModuleParagraphCount(paragraph: .init(quote: "风起了", index: 2, id: "p9"), count: 12,
                                                      isHot: true, hasVoice: true)],
                "the title's, told by the module's `title` rule; the paragraph's hot and spoken, by `hot` and `voice`; a paragraph with no comments has no bubble")
        #expect(notes.hot.isEmpty && notes.authorSay == ModuleAuthorSay(text: "今天兩更。", author: "某作者"))
        let chapter = try await ChapterComments.comments(in: thread, sort: nil, page: 1, client: f.client)
        #expect(chapter.total == 128 && chapter.comments.map(\.text) == ["伏筆。"])
        let paragraph = try await ChapterComments.comments(in: thread, paragraphID: "p9", sort: nil, page: 1, client: f.client)
        #expect(paragraph.comments.map(\.text) == ["這一段寫得好。"])
        #expect(ModuleStub.urls.contains("https://example.com/c/a3/p/p9?p=1"), "the paragraph's id is the one the counts gave")
    }

    @Test("a comment's paragraph is told by its text, or by its number when both editions count the same; else it has none")
    func paragraphs() {
        let chapter = "第三章 風起\n　　風，起了。\n　　「嗯。」\n　　他推開門，走進長夜。\n　　「嗯。」\n"
        let cut = ReaderTranslationText.paragraphs(in: chapter)
        let body = ChapterParagraphMatch.body(of: cut.map(\.key), title: "第三章 風起")
        #expect(body.map(\.position) == [1, 2, 3, 4], "the title is not a paragraph of the chapter")
        let keys = body.map(\.key)
        func index(_ quote: String, _ number: Int? = nil, count: Int? = nil) -> Int? {
            ChapterParagraphMatch.index(of: .init(quote: ChapterParagraphMatch.fold(quote), index: number, id: ""), in: keys, remoteCount: count)
        }
        #expect(index("他推開門") == 2, "its first words")
        #expect(index("他推开门，走进长夜。") == 2, "another script")
        #expect(index("「嗯。」") == nil, "too short to tell, and said twice")
        #expect(index("沒有這一段的文字") == nil)
        #expect(index("", 3, count: 4) == 2, "by number: both editions have four paragraphs")
        #expect(index("", 3, count: 5) == nil, "the site cut the chapter another way")
        #expect(index("", 3) == nil && index("", 9, count: 4) == nil)
    }

    @Test("a paragraph of punctuation alone is counted as the site counts it, and never taken for a quote or the title (FB-392)")
    func punctuationParagraphs() {
        let title = "第三章 風起"
        func positions(_ paragraphs: [String]) -> [Int] { ChapterParagraphMatch.body(of: paragraphs, title: title).map(\.position) }
        let chapter = ["第三章 風起", "　　風，起了。", "　　……", "　　他推開門，走進長夜。", "***", "　　天亮了，雨也停了。"]
        #expect(positions(chapter) == [1, 2, 3, 4, 5], "the site has five paragraphs, the two of punctuation among them")

        let keys = ChapterParagraphMatch.body(of: chapter, title: title).map(\.key)
        func index(_ quote: String, _ number: Int?, count: Int?) -> Int? {
            ChapterParagraphMatch.index(of: .init(quote: ChapterParagraphMatch.fold(quote), index: number, id: ""), in: keys, remoteCount: count)
        }
        #expect(index("", 3, count: 5) == 2, "他推開門 is the site's third")
        #expect(index("", 2, count: 5) == 1, "and 「……」 its second, which has comments of its own")
        #expect(index("", 2, count: 3) == 2, "a site that leaves them out numbers 他推開門 second")
        #expect(index("", 4, count: 3) == nil && index("", 0, count: 3) == nil && index("", 0, count: 5) == nil)
        #expect(index("", 3, count: 4) == nil && index("", 3, count: 6) == nil, "neither count: the site cut the chapter another way")
        #expect(index("他推開門", nil, count: nil) == 2, "a quote finds its paragraph as before")

        #expect(positions(["第三章 風起", "", "　　", "\u{200B}", "\u{FFFC}", "　　風，起了。"]) == [5],
                "a blank paragraph, a mark of no width and a picture are no paragraphs")
        // Before the title, or between its lines, an ornament is the title's.
        for paragraphs in [["***", "第三章 風起", "……", "　　風，起了。"], ["第三章", "——", "風起", "……", "　　風，起了。"]] {
            let titleEnd = ChapterParagraphMatch.titleEnd(of: paragraphs, title: title)
            #expect(titleEnd == paragraphs.count - 3)
            #expect(positions(paragraphs) == [paragraphs.count - 2, paragraphs.count - 1], "after it, it is the text's first")
        }
        #expect(positions(["……", "　　風，起了。"]) == [0, 1] && ChapterParagraphMatch.titleEnd(of: ["……", "　　風，起了。"], title: title) == nil,
                "a text that does not begin with its title")
        #expect(positions(["第三章 風起", "……", "***"]) == [1, 2], "a chapter of nothing else")
    }

    @Test("a chapter is asked about once, drawn when its answer is in, and left alone when its source drew its own")
    func decorator() async throws {
        let thread = ChapterCommentThread(
            module: try RuleModuleValidator.validate(module(["search": search, "comments": notesBlock()]), appVersion: "3.0.2"),
            record: RuleListItem(name: "長夜", author: "", bookUrl: "/b/7", coverUrl: "", intro: "", wordCount: "", lastChapter: "", kind: ""),
            chapter: ModuleCommentChapter(id: "a3", title: "第3章 風起"))
        var asked: [String] = []
        let decorator = ReaderChapterCommentDecorator { query in
            asked.append(query.chapterTitle)
            var notes = RuleModuleChapterNotes(fetchedAt: .now)
            notes.counts = [ModuleParagraphCount(paragraph: .init(quote: ChapterParagraphMatch.fold("他推開門"), index: nil, id: "p9"), count: 12),
                            ModuleParagraphCount(paragraph: .init(quote: ChapterParagraphMatch.fold("別本書的段落"), index: nil, id: "p1"), count: 3)]
            return .init(thread: thread, notes: notes)
        }
        decorator.reset(work: WorkReviewQuery(title: "長夜", authors: [], contentKind: .text), chapterTitles: { Self.localTitles })
        var arrived: [Int] = []
        let listening = decorator.updates.sink { arrived.append($0) }
        defer { listening.cancel() }

        let built = NSAttributedString(string: "第三章 風起\n　　風，起了。\n　　他推開門，走進長夜。\n", attributes: [.font: UIFont.systemFont(ofSize: 18)])
        let cut = ReaderTranslationText.paragraphs(in: built.string)
        let texts = cut.map(\.key)
        #expect(decorator.placements(forSpine: 3, title: "第三章 風起", paragraphs: texts) == nil, "not in yet")
        for _ in 0..<50 where arrived.isEmpty { await Task.yield() }
        #expect(arrived == [3] && asked == ["第三章 風起"], "asked once, and said when in")

        let placements = try #require(decorator.placements(forSpine: 3, title: "第三章 風起", paragraphs: texts))
        #expect(Array(placements.bubbles.keys) == [2] && placements.cards.isEmpty && placements.chapterEnd.isEmpty,
                "the paragraph the site quoted; the one it has no text of gets nothing")
        let placed = try #require(placements.bubbles[2])
        let marker = try #require(ReaderHTMLUtilities.decodeReviewHref(placed.href))
        let target = ModuleCommentTargets.target(marker.moduleToken)
        #expect(placed.count == 12 && marker.count == "12")
        #expect(target?.paragraphID == "p9" && target?.thread == thread, "the bubble opens that paragraph's comments")
        #expect(target?.heading == "他推開門，走進長夜。")
        #expect(asked.count == 1)

        // As the browser engine writes it into the chapter: a bubble at the end of the paragraph,
        // opening that paragraph's comments.
        let html = "<html><body><p>第三章 風起</p><p>　　風，起了。</p><p>　　他推開門，走進長夜。</p></body></html>"
        let added = try #require(BrowserChapterAdditions.inject(into: html, spine: 3) { _ in placements })
        let bubbleName = BrowserAddedPicture.bubbleName(count: "12", traits: placed.traits)
        #expect(added.pictures[bubbleName] == .bubble(count: "12", traits: placed.traits))
        #expect(added.html.contains("href=\"\(placed.href)\""))
        let paragraphEnd = try #require(added.html.range(of: "走進長夜。")), bubble = try #require(added.html.range(of: bubbleName))
        #expect(paragraphEnd.upperBound <= bubble.lowerBound)

        let sourced = "<html><body><p>　　他推開門。<a href=\"ydreview://r?d=abc\">1</a></p></body></html>"
        #expect(BrowserChapterAdditions.hasSourceComments(sourced) && !BrowserChapterAdditions.hasSourceComments(html),
                "a chapter whose source drew its own comments is left alone")
    }

    @Test("a site's 段評 on the chapter's title is a bubble after the title, opening the title's comments; without the title in the text it has none")
    func titleBubble() async throws {
        let paragraphs = ["第三章", "風起", "　　風，起了。", "　　他推開門，走進長夜。"]
        #expect(ChapterParagraphMatch.titleEnd(of: paragraphs, title: "第三章 風起") == 1, "number and name on two lines: the name's")
        #expect(ChapterParagraphMatch.titleEnd(of: ["", "第三章 風起", "　　風，起了。"], title: "第三章 風起") == 1)
        #expect(ChapterParagraphMatch.titleEnd(of: ["　　風，起了。"], title: "第三章 風起") == nil)

        let thread = ChapterCommentThread(
            module: try RuleModuleValidator.validate(module(["search": search, "comments": notesBlock()]), appVersion: "3.0.2"),
            record: RuleListItem(name: "長夜", author: "", bookUrl: "/b/7", coverUrl: "", intro: "", wordCount: "", lastChapter: "", kind: ""),
            chapter: ModuleCommentChapter(id: "a3", title: "第3章 風起"))
        let decorator = ReaderChapterCommentDecorator { _ in
            var notes = RuleModuleChapterNotes(fetchedAt: .now)
            notes.counts = [ModuleParagraphCount(paragraph: .init(quote: "", index: nil, id: "-1", isTitle: true), count: 5),
                            ModuleParagraphCount(paragraph: .init(quote: ChapterParagraphMatch.fold("他推開門"), index: nil, id: "p9"), count: 12,
                                                 isHot: true, hasVoice: true)]
            return .init(thread: thread, notes: notes, top: [WorkReview(text: "好看", author: "讀者", likes: 3)], total: 128)
        }
        func placements(spine: Int, _ paragraphs: [String]) async throws -> ReaderCommentPlacements? {
            decorator.reset(work: WorkReviewQuery(title: "長夜", authors: [], contentKind: .text), chapterTitles: { Self.localTitles })
            var arrived = false
            let listening = decorator.updates.sink { _ in arrived = true }
            defer { listening.cancel() }
            _ = decorator.placements(forSpine: spine, title: "第三章 風起", paragraphs: paragraphs)
            for _ in 0..<50 where !arrived { await Task.yield() }
            return decorator.placements(forSpine: spine, title: "第三章 風起", paragraphs: paragraphs)
        }

        let drawn = try #require(try await placements(spine: 3, paragraphs))
        let placed = try #require(drawn.bubbles[1])
        let marker = try #require(ReaderHTMLUtilities.decodeReviewHref(placed.href))
        let target = ModuleCommentTargets.target(marker.moduleToken)
        #expect(placed.count == 5 && marker.count == "5", "the title's own count, not the chapter's 128")
        #expect(target?.thread == thread && target?.paragraphID == "-1" && target?.heading == "第三章 風起",
                "it opens the title's comments")
        #expect(drawn.bubbles[3]?.count == 12 && drawn.bubbles.count == 2, "the paragraph keeps its own")
        #expect(drawn.bubbles[3]?.traits == CommentBubbleTraits(isHot: true, hasVoice: true) && placed.traits == .plain,
                "a bubble says what the site says of its paragraph")
        #expect(drawn.chapterEnd.map(\.content.kind) == [.chapterSay], "the 本章說 card stays after the chapter")

        let untitled = try #require(try await placements(spine: 4, Array(paragraphs.dropFirst(2))))
        #expect(Array(untitled.bubbles.keys) == [1], "the text does not begin with its title: the title's has nowhere to go")
    }

    // MARK: - Writers, 樓中樓, and a 來源配置's page in the app's list

    /// A paragraph's comments with their writers' pictures, titles and floors, the replies the
    /// page shows, a request for all of them, and the 來源配置 page the module reads.
    private func richBlock() -> [String: Any] {
        var block = notesBlock()
        block["paragraph"] = [
            "request": ["url": "https://example.com/c/{{chapterId}}/p/{{paragraphId}}?p={{page}}"],
            "list": ["items": "$.list[*]", "text": "$.content", "author": "$.user", "id": "$.cid", "avatar": "$.face",
                     "badge": "$.fans", "floor": "$.floor", "replyCount": "$.replyNum", "quote": "$.quote", "meta": "$.meta",
                     "images": "$.pics[*]", "voice": "$.voice", "isAuthor": "$.isAuthor",
                     "replies": ["items": "$.replies[*]", "text": "$.content", "author": "$.user", "badge": "$.fans",
                                 "isAuthor": "$.isAuthor"]],
        ]
        block["replies"] = ["request": ["url": "https://example.com/r/{{commentId}}?p={{page}}"],
                            "list": ["items": "$.list[*]", "text": "$.content", "author": "$.user", "id": "$.rid"]]
        block["sourcePages"] = [
            ["hosts": ["comments.example.net", "*.proxy.example.org"], "path": "^/comments$",
             "query": ["id": "bookId", "chapterId": "chapterId", "paragraphId": "paragraphId"]],
            ["hosts": ["example.net"], "path": "^/book/(?<id>\\d+)/chapter/(?<chapterId>\\d+)/comments$"],
        ]
        return block
    }

    @Test("replies are asked by a comment's id, and a 來源配置 page is told by its host, path and named parts only")
    func richValidated() throws {
        let accepted = try RuleModuleValidator.validate(module(["search": search, "comments": richBlock()]), appVersion: "3.0.2")
        #expect(accepted.comments?.replies != nil && accepted.comments?.sourcePages?.count == 2)
        var noID = richBlock()
        var paragraph = noID["paragraph"] as! [String: Any]
        var list = paragraph["list"] as! [String: Any]
        list["id"] = nil
        paragraph["list"] = list
        noID["paragraph"] = paragraph
        #expect(rejection(module(["search": search, "comments": noID])) == .missingField("comments.chapter.list.id"),
                "without an id no comment's replies could be asked for")
        var unnamed = richBlock()
        unnamed["replies"] = ["request": ["url": "https://example.com/c/{{chapterId}}/replies"],
                              "list": ["items": "$.list[*]", "text": "$.content"]]
        #expect(rejection(module(["search": search, "comments": unnamed])) == .missingField("comments.replies.request.url {{commentId}}"))
        var token = richBlock()
        token["sourcePages"] = [["hosts": ["example.net"], "query": ["chapterId": "cid", "token": "token"]]]
        #expect(rejection(module(["search": search, "comments": token])) == .unknownValue(field: "comments.sourcePages[0].query", value: "token"),
                "a source's token is never a value")
        var group = richBlock()
        group["sourcePages"] = [["hosts": ["example.net"], "path": "^/c/(?<chapterId>\\d+)/(?<secret>\\w+)$"]]
        #expect(rejection(module(["search": search, "comments": group])) == .unknownValue(field: "comments.sourcePages[0].path", value: "secret"))
        var chapterless = richBlock()
        chapterless["sourcePages"] = [["hosts": ["example.net"], "query": ["id": "bookId"]]]
        #expect(rejection(module(["search": search, "comments": chapterless])) == .missingField("comments.sourcePages[0].query.chapterId"))
        var anyHost = richBlock()
        anyHost["sourcePages"] = [["hosts": ["*"], "query": ["chapterId": "cid"]]]
        #expect(rejection(module(["search": search, "comments": anyHost])) == .unknownValue(field: "comments.sourcePages[0].hosts", value: "*"))
    }

    @Test("a comment's writer, title, floor and the replies under it are read; all its replies by its id")
    func richComments() async throws {
        let f = try await fixture(["search": search, "comments": richBlock()], id: "c.rich")
        defer { f.cleanUp() }
        ModuleStub.install([
            "example.com/s": .json(#"{"books":[{"title":"長夜","author":"某作者","href":"/b/7","id":7}]}"#),
            "example.com/b/7/chapters": .json(Self.remoteChapters),
            "example.com/c/a3/p/p9": .json(#"""
            {"list":[{"cid":"c1","content":"這一段寫得好。","user":"乙","face":"//img.example.com/u/1.jpg","fans":"盟主","floor":"3",
              "replyNum":"12","quote":"風，起了。","meta":"11-11 22:10 · 江蘇",
              "pics":["//img.example.com/p/1.jpg","/p/2.jpg","ftp://example.com/p/3.jpg"],"voice":"https://cdn.example.com/v/1.mp3",
              "replies":[{"content":"同意","user":"丙","fans":"學徒","isAuthor":true},{"content":"+1","user":"丁"}]},
             {"content":"沒有回覆的評論","user":"戊","face":"javascript:alert(1)","isAuthor":"0","voice":"javascript:alert(1)"}]}
            """#),
            "example.com/r/c1": .json(#"{"list":[{"rid":"r1","content":"同意","user":"丙"},{"rid":"r2","content":"再看一次","user":"己"}]}"#),
        ])
        let thread = try #require(await ChapterComments.thread(for: query("第三章 風起"), library: f.library, order: f.order, client: f.client))
        let found = try await ChapterComments.comments(in: thread, paragraphID: "p9", sort: nil, page: 1, client: f.client).comments
        let first = try #require(found.first)
        #expect(first.id == "c1" && first.avatar?.absoluteString == "https://img.example.com/u/1.jpg"
                && first.badge == "盟主" && first.floor == "3" && first.replyCount == 12)
        #expect(first.replies?.map(\.text) == ["同意", "+1"] && first.replies?.first?.badge == "學徒",
                "the replies are read in their comment's scope")
        #expect(found.last?.avatar == nil && found.last?.replies == nil && found.last?.id == nil, "only an http(s) picture")
        #expect(first.quote == "風，起了。" && first.meta == "11-11 22:10 · 江蘇"
                && first.voice?.absoluteString == "https://cdn.example.com/v/1.mp3" && first.isAuthor == nil)
        #expect(first.images?.map(\.absoluteString) == ["https://img.example.com/p/1.jpg", "https://example.com/p/2.jpg"],
                "pictures are http(s), a relative one resolved against the page")
        #expect(first.replies?.first?.isAuthor == true && first.replies?.last?.isAuthor == nil, "a reply's 作者 is read in its scope")
        #expect(found.last?.isAuthor == nil && found.last?.voice == nil, "「0」 is not the author; only an http(s) clip")
        #expect(first.byline(locale: Locale(identifier: "zh-Hant"), includesAuthor: false) == "11-11 22:10 · 江蘇",
                "the site's own when-and-where stands for the day")
        #expect(first.floorText == String(format: localized("%@ 樓"), "3") && WorkReview(text: "x", floor: "沙發").floorText == "沙發")
        let spoken = first.spokenText(locale: Locale(identifier: "zh-Hant"))
        #expect(spoken.contains("盟主") && spoken.contains("同意"), "VoiceOver hears the title and the replies the card shows")
        #expect(spoken.contains("風，起了。") && spoken.contains(String(format: localized("%d 張配圖"), 2))
                && spoken.contains(localized("有語音")), "and the quote, the pictures and the voice clip")
        #expect(!ChapterCommentsModel.listsReplies(of: WorkReview(text: "x", replies: [WorkReview(text: "a"), WorkReview(text: "b")]),
                                                    in: nil, shown: 2)
                && ChapterCommentsModel.listsReplies(of: WorkReview(text: "x", replies: [WorkReview(text: "a"), WorkReview(text: "b")]),
                                                     in: nil, shown: 1),
                "查看全部 follows how many replies 評論列表 shows")
        #expect(ChapterCommentsModel.listsReplies(of: first, in: thread) && !ChapterCommentsModel.listsReplies(of: found[1], in: thread))

        let model = ChapterCommentsModel(repliesTo: first, in: thread, paragraphID: "p9")
        let all = try await ChapterComments.replies(in: thread, paragraphID: "p9", commentID: "c1", page: 1, client: f.client)
        #expect(all.map(\.text) == ["同意", "再看一次"] && model.sorts.isEmpty && model.parent == first)
        #expect(ModuleStub.urls.last == "https://example.com/r/c1?p=1")
    }

    @Test("a 來源配置's comment page a module reads opens that module's comments; the rest of its address is never kept")
    func sourcePages() throws {
        let module = try RuleModuleValidator.validate(module(["search": search, "comments": richBlock()]), appVersion: "3.0.2")
        let byQuery = try #require(ModuleCommentSourcePages.target(
            address: "https://cdn.proxy.example.org/comments?token=SECRET&bookId=7&chapterId=a3&paragraphId=p9", modules: [module]))
        #expect(byQuery.thread.record.id == "7" && byQuery.thread.chapter.id == "a3" && byQuery.paragraphID == "p9"
                && byQuery.heading.isEmpty)
        #expect(!String(describing: byQuery).contains("SECRET"), "the token stays in the source's address")
        let byPath = try #require(ModuleCommentSourcePages.target(address: "https://example.net/book/7/chapter/42/comments",
                                                                 modules: [module]))
        #expect(byPath.thread.chapter.id == "42" && byPath.paragraphID == nil && byPath.thread.record.id == "7")
        #expect(ModuleCommentSourcePages.target(address: "https://example.net/book/7/chapter/42/comments/x", modules: [module]) == nil,
                "the whole path must match")
        #expect(ModuleCommentSourcePages.target(address: "https://other.example.com/comments?bookId=7&chapterId=a3", modules: [module]) == nil)
        #expect(ModuleCommentSourcePages.target(address: "https://comments.example.net/comments?bookId=7", modules: [module]) == nil,
                "no chapter: not this page")
        #expect(ModuleCommentSourcePages.target(address: "https://comments.example.net/comments?chapterId=a3", modules: [module]) == nil,
                "the module's requests need the record's id")
    }
}
