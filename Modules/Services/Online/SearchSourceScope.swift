import Combine
import Foundation

struct SearchSourceScope: Equatable {
    enum Mode: String, Equatable {
        case all
        case custom
    }

    static let all = SearchSourceScope(mode: .all)

    var mode: Mode
    var selectedSourceURLs: Set<String>
    /// Groups searched whole, by name and read live: a source that joins one later is
    /// searched too, and one that leaves it no longer is.
    var selectedGroups: Set<String>

    init(mode: Mode, selectedSourceURLs: Set<String> = [], selectedGroups: Set<String> = []) {
        self.mode = mode
        self.selectedSourceURLs = selectedSourceURLs
        self.selectedGroups = selectedGroups
    }

    func resolvedSources(from sources: [BookSource]) -> [BookSource] {
        let enabledSources = sources.filter(\.enabled)
        guard mode == .custom else { return enabledSources }

        return enabledSources.filter(selects)
    }

    /// Whether `source` is picked by itself or through one of its groups, whatever `mode` is.
    func selects(_ source: BookSource) -> Bool {
        let key = Self.sourceKey(for: source)
        guard !key.isEmpty else { return false }
        if selectedSourceURLs.contains(key) { return true }
        guard !selectedGroups.isEmpty else { return false }
        return BookSourceCheckMarks.groups(in: source.bookSourceGroup).contains(where: selectedGroups.contains)
    }

    /// Picks `source`, or takes it out. One taken out of a picked group ends that pick: the
    /// group's other sources among `sources` stay picked, each by itself.
    mutating func toggle(_ source: BookSource, among sources: [BookSource]) {
        let key = Self.sourceKey(for: source)
        guard !key.isEmpty else { return }
        guard selects(source) else {
            selectedSourceURLs.insert(key)
            return
        }
        let split = selectedGroups.intersection(BookSourceCheckMarks.groups(in: source.bookSourceGroup))
        if !split.isEmpty {
            for member in sources
            where !split.isDisjoint(with: BookSourceCheckMarks.groups(in: member.bookSourceGroup)) {
                let memberKey = Self.sourceKey(for: member)
                if !memberKey.isEmpty { selectedSourceURLs.insert(memberKey) }
            }
            selectedGroups.subtract(split)
        }
        selectedSourceURLs.remove(key)
    }

    struct Group: Equatable, Identifiable, Sendable {
        let name: String
        let count: Int
        var id: String { name }
    }

    /// The groups of `sources` in name order, with how many of them each holds. A picked group
    /// none of them is in (renamed on another device, or all its sources disabled) is listed
    /// with 0, so it can still be unpicked.
    static func groups(of sources: [BookSource], keeping picked: Set<String> = []) -> [Group] {
        var counts = Dictionary(uniqueKeysWithValues: picked.map { ($0, 0) })
        for source in sources where !source.bookSourceGroup.isEmpty && !sourceKey(for: source).isEmpty {
            for name in Set(BookSourceCheckMarks.groups(in: source.bookSourceGroup)) {
                counts[name, default: 0] += 1
            }
        }
        return counts.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
            .map { Group(name: $0, count: counts[$0] ?? 0) }
    }

    static func sourceKey(for source: BookSource) -> String {
        source.bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

@MainActor
final class SearchSourceScopeStore: ObservableObject {
    static let shared = SearchSourceScopeStore()

    @Published private(set) var scope: SearchSourceScope

    private enum Keys {
        static let mode = "yd_search_source_scope_mode"
        static let selectedURLs = "yd_search_source_scope_selected_urls"
        static let selectedGroups = "yd_search_source_scope_selected_groups"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let mode = defaults.string(forKey: Keys.mode)
            .flatMap(SearchSourceScope.Mode.init(rawValue:)) ?? .all
        let selectedURLs = Set(defaults.stringArray(forKey: Keys.selectedURLs) ?? [])
        let selectedGroups = Set(defaults.stringArray(forKey: Keys.selectedGroups) ?? [])
        scope = SearchSourceScope(mode: mode, selectedSourceURLs: selectedURLs, selectedGroups: selectedGroups)
    }

    func save(_ newScope: SearchSourceScope) {
        scope = newScope
        defaults.set(newScope.mode.rawValue, forKey: Keys.mode)
        defaults.set(newScope.selectedSourceURLs.sorted(), forKey: Keys.selectedURLs)
        defaults.set(newScope.selectedGroups.sorted(), forKey: Keys.selectedGroups)
    }

    /// 重命名分組 and 合併到其他分組: a picked group goes on being searched under the name its
    /// sources now have. `new` is split as the group field is; empty (默認分組) is no group to
    /// pick, so the scope stays as it is.
    /// - Parameter sources: The library after the change. A group some of them are still in
    ///   stays picked beside the new name.
    func groupRenamed(_ old: String, to new: String, in sources: [BookSource]) {
        let names = BookSourceCheckMarks.groups(in: new)
        guard !names.isEmpty, scope.selectedGroups.contains(old) else { return }
        var renamed = scope
        if !sources.contains(where: { BookSourceCheckMarks.groups(in: $0.bookSourceGroup).contains(old) }) {
            renamed.selectedGroups.remove(old)
        }
        renamed.selectedGroups.formUnion(names)
        save(renamed)
    }
}
