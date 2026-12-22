import Foundation
import Testing
@testable import yuedu_app

/// `source.put` / `source.get` keep their own key/value store, apart from the source variable,
/// as every Legado fork does (legado-E, MD3, Sigma and upstream `BaseSource.put`: CacheManager
/// key `v_<source>_<key>`; `getVariable()` reads `sourceVariable_<source>`).
///
/// Yuedu used to store `put` inside the variable whenever the variable was a JSON object. A
/// source that keeps a copy of its settings with `source.put(k, JSON.stringify(settings))`,
/// where `settings` came from `getVariable()`, then nested the whole variable — escaped once
/// more — on every run, doubling it each time: 3.0.4 (177) reached 489,397,975 bytes and
/// crashed serializing it (Crashlytics df09b1e7…, 7464b121…, d63af65a…, TestFlight
/// ANxC3ZhyRHeBNZHZdlVkKCU).
@Suite("Source key/value store", .serialized)
struct SourceKeyValueStoreTests {
    private let store = BookSourceRuntimeStateStore.shared

    private func source(_ explore: String) -> BookSource {
        var source = BookSource()
        source.bookSourceName = "kv"
        source.bookSourceUrl = "https://kv-\(UUID().uuidString).test"
        source.exploreUrl = explore
        source.enabledExplore = true
        return source
    }

    private static let settings = #"{"发现页类型":"小说","发现页来源":"番茄","更多设置":{"搜索模式":"小说","小说":"番茄"}}"#

    @Test("put of a copy of the variable leaves the variable as it was, run after run")
    func putOfTheVariableDoesNotGrowIt() async throws {
        let source = source("""
        <js>var settings = JSON.parse(source.getVariable() || '{}');
        source.put('设置备份', JSON.stringify(settings));
        JSON.stringify([{title: String(source.getVariable().length), url: 'https://x.test/'}]);</js>
        """)
        store.setSourceVariableJSON(Self.settings, for: source.bookSourceUrl)
        defer { UserDefaults.standard.removePersistentDomain(forName: store.suiteName(for: source.bookSourceUrl)) }
        let host = SourceScriptHost(bridgeFor: source)

        var lengths: [Int] = []
        for _ in 0..<8 {
            _ = try await host.getExploreItems(page: 1)
            lengths.append(store.sourceVariableJSON(for: source.bookSourceUrl)?.utf8.count ?? 0)
        }

        #expect(lengths == Array(repeating: Self.settings.utf8.count, count: 8),
                "variable bytes after each run: \(lengths)")
        #expect(store.sourceVariableJSON(for: source.bookSourceUrl) == Self.settings, "byte for byte")
        let kept = try #require(store.sourceValue(for: source.bookSourceUrl, key: "设置备份"))
        #expect(kept.utf8.count < 2 * Self.settings.utf8.count, "the copy is one copy: \(kept.utf8.count) bytes")
    }

    @Test("get returns what put stored, never a key of the variable")
    func getReadsOnlyWhatPutStored() async throws {
        let source = source("""
        <js>var before = source.get('发现页来源');
        source.put('token', 'abc');
        JSON.stringify([{title: before + '|' + source.get('token') + '|' + source.get('missing'), url: 'https://x.test/'}]);</js>
        """)
        store.setSourceVariableJSON(Self.settings, for: source.bookSourceUrl)
        defer { UserDefaults.standard.removePersistentDomain(forName: store.suiteName(for: source.bookSourceUrl)) }

        let items = try await SourceScriptHost(bridgeFor: source).getExploreItems(page: 1)

        #expect(items.map(\.title) == ["|abc|"])
        #expect(store.sourceVariableJSON(for: source.bookSourceUrl) == Self.settings)
        #expect(store.sourceValue(for: source.bookSourceUrl, key: "token") == "abc")
    }

    /// LYC-style sources keep their filter defaults with `csh()` (`if (!source.get(k))
    /// source.put(k, d[k])`) and read them with `Get(k)`; the discover page's choice must win
    /// over the default, and a script's own `Set` over an earlier choice.
    @MainActor
    @Test("a discover filter choice reaches source.get after csh() stored its default, and Set after it wins")
    func discoverChoiceReachesGet() async throws {
        let source = source("""
        <js>csh();
        var read = Get('sort');
        if (source.get('doSet') === '1') Set('sort', '完结');
        JSON.stringify([{title: read + '>' + Get('sort'), url: 'https://x.test/'}]);</js>
        """)
        store.setSourceVariableJSON(Self.settings, for: source.bookSourceUrl)
        defer { UserDefaults.standard.removePersistentDomain(forName: store.suiteName(for: source.bookSourceUrl)) }
        let host = SourceScriptHost(bridgeFor: source)

        #expect(try await host.getExploreItems(page: 1).map(\.title) == ["全部>全部"], "csh()'s default")

        let model = DiscoverViewModel(source: source)
        model.filters = [DiscoverFilter(title: "分类", paramKey: "sort", options: ["全部", "连载"], selected: "全部")]
        await model.selectFilter(try #require(model.filters.first), value: "连载")?.value
        #expect(try await host.getExploreItems(page: 1).map(\.title) == ["连载>连载"], "the choice, not csh()'s default")

        // The discover page's own reload may run the script too once doSet is there, so only
        // what Get reads after Set is fixed.
        store.setSourceValue("1", for: source.bookSourceUrl, key: "doSet")
        let afterSet = try await host.getExploreItems(page: 1).map(\.title)
        #expect(afterSet.count == 1 && (afterSet[0] ?? "").hasSuffix(">完结"), "the script's own Set after the choice wins: \(afterSet)")
        #expect(store.sourceValue(for: source.bookSourceUrl, key: "sort") == "完结")
    }

    @Test("a variable an earlier build let run away is dropped when the suite opens; the key/value store stays")
    func dropsARunawayVariable() throws {
        let shared = "com.yuedu.test.runaway-\(UUID().uuidString)"
        let url = "https://runaway.test"
        let fresh = BookSourceRuntimeStateStore(sharedSuiteName: shared)
        let suite = fresh.suiteName(for: url)
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let seeded = try #require(UserDefaults(suiteName: suite))
        seeded.set(String(repeating: "\\", count: BookSourceRuntimeStateStore.runawayVariableLength + 1),
                   forKey: "sourceVariableJSON")
        seeded.set(["token": "abc"], forKey: "sourceKeyValues")

        let reopened = BookSourceRuntimeStateStore(sharedSuiteName: shared)
        #expect(reopened.sourceVariableJSON(for: url) == nil)
        #expect(reopened.sourceValue(for: url, key: "token") == "abc")

        let small = BookSourceRuntimeStateStore(sharedSuiteName: shared)
        small.setSourceVariableJSON(Self.settings, for: url)
        #expect(BookSourceRuntimeStateStore(sharedSuiteName: shared).sourceVariableJSON(for: url) == Self.settings,
                "a variable of settings is kept")

        let large = String(repeating: "a", count: BookSourceRuntimeStateStore.runawayVariableLength + 1)
        seeded.set(large, forKey: "sourceVariableJSON")
        #expect(BookSourceRuntimeStateStore(sharedSuiteName: shared).sourceVariableJSON(for: url) == large,
                "a long variable that is not nested is kept")
    }

    @Test("a value a reset removed from the store reads as gone in the same session")
    func getReadsTheWiredStoreOnly() async throws {
        let source = source("""
        <js>if (source.get('step') === '') source.put('step', 'one');
        JSON.stringify([{title: source.get('step'), url: 'https://x.test/'}]);</js>
        """)
        defer { UserDefaults.standard.removePersistentDomain(forName: store.suiteName(for: source.bookSourceUrl)) }
        let host = SourceScriptHost(bridgeFor: source)
        _ = try await host.getExploreItems(page: 1)
        store.setSourceValue("two", for: source.bookSourceUrl, key: "step")
        #expect(try await host.getExploreItems(page: 1).map(\.title) == ["two"])

        store.removeSourceValues(["step"], for: source.bookSourceUrl)
        #expect(try await host.getExploreItems(page: 1).map(\.title) == ["one"],
                "the script sees the key gone and stores it again")
    }

    @Test("what an earlier build put into the variable is moved to the key/value store once, as get read it")
    func movesEarlierPutsOutOfTheVariable() throws {
        let shared = "com.yuedu.test.split-\(UUID().uuidString)"
        let url = "https://split.test"
        let suite = BookSourceRuntimeStateStore(sharedSuiteName: shared).suiteName(for: url)
        defer { UserDefaults.standard.removePersistentDomain(forName: suite) }
        let seeded = try #require(UserDefaults(suiteName: suite))
        seeded.set(#"{"token":"abc","sort":"连载","更多设置":{"小说":"番茄"}}"#, forKey: "sourceVariableJSON")
        seeded.set(["sort": "全部", "page": "2"], forKey: "sourceKeyValues")

        let opened = BookSourceRuntimeStateStore(sharedSuiteName: shared)
        #expect(opened.sourceValue(for: url, key: "token") == "abc")
        #expect(opened.sourceValue(for: url, key: "sort") == "全部",
                "what java.put stored stays: in Legado it is source.put, one value per key")
        #expect(opened.sourceValue(for: url, key: "page") == "2")
        #expect(opened.sourceValue(for: url, key: "更多设置") == nil, "only strings: a put stored a string")

        opened.removeSourceValues(["token"], for: url)
        #expect(BookSourceRuntimeStateStore(sharedSuiteName: shared).sourceValue(for: url, key: "token") == nil, "once only")
    }

    @Test("a variable still in the shared suite of older builds is moved out on the same launch")
    func movesPutsOutOfTheSharedSuite() throws {
        let shared = "com.yuedu.test.shared-\(UUID().uuidString)"
        let url = "https://split-shared.test"
        let suite = BookSourceRuntimeStateStore(sharedSuiteName: shared).suiteName(for: url)
        defer {
            UserDefaults.standard.removePersistentDomain(forName: suite)
            UserDefaults.standard.removePersistentDomain(forName: shared)
        }
        let digest = String(suite.dropFirst(shared.count + 1))
        let sharedDefaults = try #require(UserDefaults(suiteName: shared))
        sharedDefaults.set(#"{"token":"abc"}"#, forKey: "bookSourceRuntime.\(digest).sourceVariableJSON")

        let store = BookSourceRuntimeStateStore(sharedSuiteName: shared)
        #expect(store.sourceVariableJSON(for: url) == #"{"token":"abc"}"#)
        #expect(store.sourceValue(for: url, key: "token") == "abc")
    }

    @Test("a variable this build wrote is never moved into the key/value store")
    func leavesThisBuildsVariable() throws {
        let shared = "com.yuedu.test.split-\(UUID().uuidString)"
        let url = "https://split-new.test"
        let first = BookSourceRuntimeStateStore(sharedSuiteName: shared)
        defer { UserDefaults.standard.removePersistentDomain(forName: first.suiteName(for: url)) }
        first.setSourceVariableJSON(Self.settings, for: url)

        #expect(BookSourceRuntimeStateStore(sharedSuiteName: shared).sourceValue(for: url, key: "发现页来源") == nil)
    }

    @MainActor
    @Test("the discover reset clears from the key/value store only values the page still owns")
    func resetClearsOnlyOwnedValues() async throws {
        let source = source("<js>JSON.stringify([])</js>")
        let url = source.bookSourceUrl
        defer {
            UserDefaults.standard.removeObject(forKey: "discover.filterKeys." + url)
            UserDefaults.standard.removeObject(forKey: "discover.chosenValues." + url)
            UserDefaults.standard.removePersistentDomain(forName: store.suiteName(for: url))
        }
        UserDefaults.standard.set(["sort", "線路", "排序", "频道", "地区", "年代"], forKey: "discover.filterKeys." + url)
        // An earlier build's choice: the variable's value, which the store took over as its suite
        // opened. 地区 it held already, put there by the source's own script: the same value, not a copy.
        let seeded = try #require(UserDefaults(suiteName: store.suiteName(for: url)))
        // 年代 was copied, and a script of the source's has put the same value since.
        seeded.set(#"{"频道":"女","地区":"日本","年代":"九零"}"#, forKey: "sourceVariableJSON")
        seeded.set(["地区": "日本"], forKey: "sourceKeyValues")
        #expect(store.keysCopiedFromVariable(for: url) == ["频道", "年代"])
        #expect(store.sourceValue(for: url, key: "频道") == "女")
        store.setSourceValue("九零", for: url, key: "年代")
        #expect(store.keysCopiedFromVariable(for: url) == ["频道"])
        store.setSourceValue("二", for: url, key: "線路")
        let model = DiscoverViewModel(source: source)
        model.filters = [
            DiscoverFilter(title: "分类", paramKey: "sort", options: ["全部", "连载"], selected: "全部"),
            DiscoverFilter(title: "排序", paramKey: "排序", options: ["热门", "最新"], selected: "热门"),
        ]
        await model.selectFilter(model.filters[0], value: "连载")?.value
        await model.selectFilter(model.filters[1], value: "最新")?.value
        store.setSourceValue("评分", for: url, key: "排序")

        #expect(model.resetFilterValuesForTesting())
        #expect(store.sourceValue(for: url, key: "sort") == nil, "the page's own choice")
        #expect(store.sourceValue(for: url, key: "频道") == nil, "an earlier build's choice")
        #expect(store.sourceValue(for: url, key: "地区") == "日本", "the source's own, though the variable says the same")
        #expect(store.sourceValue(for: url, key: "年代") == "九零", "put since the copy: the source's own")
        #expect(store.sourceValue(for: url, key: "線路") == "二", "seen as a filter, never chosen: the source's own")
        #expect(store.sourceValue(for: url, key: "排序") == "评分", "written since the choice: the source's own")

        // The source's script puts what the page had chosen, after the reset took that back.
        store.setSourceValue("连载", for: url, key: "sort")
        _ = model.resetFilterValuesForTesting()
        #expect(store.sourceValue(for: url, key: "sort") == "连载", "put since the reset: the source's own")
    }

    @MainActor
    @Test("repairing an earlier build's 番茄 also repairs the copy source.get reads")
    func repairReachesTheStore() {
        let source = source("<js>JSON.stringify([])</js>")
        let url = source.bookSourceUrl
        defer { UserDefaults.standard.removePersistentDomain(forName: store.suiteName(for: url)) }
        store.setSourceVariableJSON(#"{"发现页类型":"漫画","发现页来源":"番茄","更多设置":{"搜索模式":"漫画","漫画":"全面漫画"}}"#, for: url)
        store.setSourceValue("番茄", for: url, key: "发现页来源")

        DiscoverViewModel(source: source).reload()

        #expect(store.sourceValue(for: url, key: "发现页来源") == "全面漫画")
    }

    @Test("a login-sheet put tells live discover pages; the same value again does not")
    func userPutNotifies() {
        let url = "https://kv-notify-\(UUID().uuidString).test"
        defer { UserDefaults.standard.removePersistentDomain(forName: store.suiteName(for: url)) }
        final class Count: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func add() { lock.lock(); value += 1; lock.unlock() }
            var current: Int { lock.lock(); defer { lock.unlock() }; return value }
        }
        let posted = Count()
        let observer = NotificationCenter.default.addObserver(
            forName: .bookSourceUserVariableDidChange, object: nil, queue: nil
        ) { note in
            if note.userInfo?["sourceURL"] as? String == url { posted.add() }
        }
        defer { NotificationCenter.default.removeObserver(observer) }

        store.setUserSourceValue("a.example", for: url, key: "domain")
        store.setUserSourceValue("a.example", for: url, key: "domain")
        #expect(posted.current == 1)
        #expect(store.userValueRevision(for: url) == 1, "a cached discover list built before it is not reused")
        #expect(store.sourceValue(for: url, key: "domain") == "a.example")
    }
}
