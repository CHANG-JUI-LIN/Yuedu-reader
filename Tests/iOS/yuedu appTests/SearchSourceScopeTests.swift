import Foundation
import Testing
@testable import yuedu_app

@Suite("Search source scope", .serialized)
struct SearchSourceScopeTests {
    @Test("default scope resolves every enabled source")
    func defaultScopeResolvesEnabledSources() {
        let enabled = makeSource(name: "Enabled", url: "https://enabled.test")
        let disabled = makeSource(
            name: "Disabled",
            url: "https://disabled.test",
            enabled: false
        )

        #expect(
            SearchSourceScope.all
                .resolvedSources(from: [enabled, disabled])
                .map(\.id) == [enabled.id]
        )
    }

    @Test("custom scope resolves only selected enabled source URLs")
    func customScopeFiltersSources() {
        let first = makeSource(name: "First", url: "https://first.test")
        let second = makeSource(name: "Second", url: "https://second.test")
        let disabled = makeSource(
            name: "Disabled",
            url: "https://disabled.test",
            enabled: false
        )
        let scope = SearchSourceScope(
            mode: .custom,
            selectedSourceURLs: [second.bookSourceUrl, disabled.bookSourceUrl]
        )

        #expect(
            scope.resolvedSources(from: [first, second, disabled]).map(\.id)
                == [second.id]
        )
    }

    @Test("source URL keeps custom selection stable across a new UUID")
    func sourceURLSurvivesIdentityChange() {
        let original = makeSource(name: "Original", url: "https://stable.test")
        var reimported = original
        reimported.id = UUID()
        let scope = SearchSourceScope(
            mode: .custom,
            selectedSourceURLs: [original.bookSourceUrl]
        )

        #expect(scope.resolvedSources(from: [reimported]).map(\.id) == [reimported.id])
        #expect(reimported.id != original.id)
    }

    @Test("unavailable custom selection does not fall back to all sources")
    func unavailableSelectionDoesNotFallback() {
        let available = makeSource(name: "Available", url: "https://available.test")
        let scope = SearchSourceScope(
            mode: .custom,
            selectedSourceURLs: ["https://deleted.test"]
        )

        #expect(scope.resolvedSources(from: [available]).isEmpty)
    }

    @MainActor
    @Test("custom scope round-trips through UserDefaults")
    func customScopePersists() throws {
        let suiteName = "SearchSourceScopeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let saved = SearchSourceScope(
            mode: .custom,
            selectedSourceURLs: ["https://one.test", "https://two.test"]
        )

        let store = SearchSourceScopeStore(defaults: defaults)
        #expect(store.scope == .all)
        store.save(saved)
        let reloaded = SearchSourceScopeStore(defaults: defaults)

        #expect(reloaded.scope == saved)
    }

    @Test("a picked group is read live, beside sources picked by themselves")
    func groupScopeIsLive() {
        let fantasy = makeSource(name: "Fantasy", url: "https://fantasy.test", group: "玄幻，精校")
        let other = makeSource(name: "Other", url: "https://other.test", group: "言情")
        let single = makeSource(name: "Single", url: "https://single.test")
        let disabled = makeSource(name: "Off", url: "https://off.test", enabled: false, group: "玄幻")
        let scope = SearchSourceScope(
            mode: .custom, selectedSourceURLs: [single.bookSourceUrl], selectedGroups: ["玄幻"])

        #expect(scope.resolvedSources(from: [fantasy, other, single, disabled]).map(\.id)
            == [fantasy.id, single.id])

        let added = makeSource(name: "Added", url: "https://added.test", group: "玄幻;搜索失效")
        var left = fantasy
        left.bookSourceGroup = "精校"
        #expect(scope.resolvedSources(from: [left, other, single, added]).map(\.id)
            == [single.id, added.id])
    }

    @Test("taking one source out of a picked group leaves the others picked by themselves")
    func takingASourceOutSplitsItsGroup() {
        let first = makeSource(name: "First", url: "https://first.test", group: "玄幻")
        let second = makeSource(name: "Second", url: "https://second.test", group: "玄幻")
        let other = makeSource(name: "Other", url: "https://other.test", group: "言情")
        let sources = [first, second, other]
        var scope = SearchSourceScope(mode: .custom, selectedGroups: ["玄幻", "言情"])

        scope.toggle(first, among: sources)
        #expect(scope == SearchSourceScope(
            mode: .custom, selectedSourceURLs: [second.bookSourceUrl], selectedGroups: ["言情"]))

        scope.toggle(first, among: sources)
        #expect(scope.resolvedSources(from: sources).map(\.id) == sources.map(\.id))
    }

    @Test("groups are listed by name with their counts, a picked one that is empty too")
    func groupsAreCounted() {
        let sources = [
            makeSource(name: "1", url: "https://1.test", group: "B,A,B"),
            makeSource(name: "2", url: "https://2.test", group: "B"),
            makeSource(name: "3", url: "https://3.test"),
        ]
        let groups = SearchSourceScope.groups(of: sources, keeping: ["B", "Gone"])
        #expect(groups.map(\.name) == ["A", "B", "Gone"])
        #expect(groups.map(\.count) == [1, 2, 0])
    }

    @MainActor
    @Test("groups persist, and a scope saved before groups still loads")
    func groupScopePersists() throws {
        let suiteName = "SearchSourceScopeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set("custom", forKey: "yd_search_source_scope_mode")
        defaults.set(["https://one.test"], forKey: "yd_search_source_scope_selected_urls")

        let store = SearchSourceScopeStore(defaults: defaults)
        #expect(store.scope == SearchSourceScope(mode: .custom, selectedSourceURLs: ["https://one.test"]))

        let saved = SearchSourceScope(mode: .custom, selectedGroups: ["玄幻", "言情"])
        store.save(saved)
        #expect(SearchSourceScopeStore(defaults: defaults).scope == saved)
    }

    @MainActor
    @Test("a picked group is followed through a rename")
    func renamedGroupStaysPicked() throws {
        let suiteName = "SearchSourceScopeTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let store = SearchSourceScopeStore(defaults: defaults)
        store.save(SearchSourceScope(mode: .custom, selectedGroups: ["玄幻"]))

        store.groupRenamed("言情", to: "其他", in: [])
        store.groupRenamed("玄幻", to: "", in: [])
        #expect(store.scope.selectedGroups == ["玄幻"])

        let renamed = makeSource(name: "1", url: "https://1.test", group: "奇幻")
        store.groupRenamed("玄幻", to: "奇幻", in: [renamed])
        #expect(store.scope.selectedGroups == ["奇幻"])
        #expect(SearchSourceScopeStore(defaults: defaults).scope == store.scope)

        // Some of the group kept the old name: both are searched.
        store.groupRenamed("奇幻", to: "新", in: [renamed])
        #expect(store.scope.selectedGroups == ["奇幻", "新"])
    }

    @MainActor
    @Test("cancel and clear resets aggregate search state")
    func cancelAndClearResetsSearchState() {
        var source = makeSource(name: "Pending", url: "https://pending.invalid")
        source.searchUrl = "https://pending.invalid/search?q={{key}}"
        source.ruleSearch.bookList = ".book"
        source.ruleSearch.name = ".name"
        source.ruleSearch.bookUrl = "a@href"
        let aggregator = SearchAggregator()

        aggregator.search(query: "scope", sources: [source])
        #expect(aggregator.isSearching)
        #expect(aggregator.progress.total == 1)
        aggregator.pause()
        #expect(aggregator.isPaused)

        aggregator.cancelAndClear()

        #expect(!aggregator.isSearching)
        #expect(!aggregator.isPaused)
        #expect(aggregator.results.isEmpty)
        #expect(aggregator.progress.total == 0)
        #expect(aggregator.progress.completed == 0)
        #expect(aggregator.progress.failed == 0)
        #expect(aggregator.progress.timedOut == 0)
    }

    private func makeSource(
        name: String,
        url: String,
        enabled: Bool = true,
        group: String = ""
    ) -> BookSource {
        var source = BookSource()
        source.bookSourceName = name
        source.bookSourceUrl = url
        source.enabled = enabled
        source.bookSourceGroup = group
        return source
    }
}
