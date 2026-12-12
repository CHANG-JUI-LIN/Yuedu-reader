import Foundation
import Observation

/// The 字典規則 (設定 › 閱讀 › 字典規則), persisted to `Application Support/dict_rules.json`,
/// in list order: the dictionary sheet shows one tab per enabled rule in that order, as
/// Legado's `DictDialog` does by `sortNumber`.
///
/// The file is read off the main thread on first use (`loadIfNeeded`), and every change is
/// written off it, in order, on one serial queue.
@MainActor
@Observable
final class DictionaryRuleStore {
    static let shared = DictionaryRuleStore()

    private(set) var rules: [DictionaryRule] = []
    private(set) var isLoaded = false
    @ObservationIgnored private var loadTask: Task<Void, Never>?

    var enabledRules: [DictionaryRule] { rules.filter(\.enabled) }

    private nonisolated static var fileURL: URL {
        StorageLocations.support.appendingPathComponent("dict_rules.json")
    }

    private nonisolated static let writeQueue = DispatchQueue(label: "yuedu.dictionary-rules.write", qos: .utility)

    func loadIfNeeded() async {
        if isLoaded { return }
        if let loadTask { return await loadTask.value }
        let task = Task { @MainActor in
            let saved = await Self.readRules()
            rules = saved ?? DictionaryRuleDefaults.rules
            isLoaded = true
        }
        loadTask = task
        await task.value
    }

    // MARK: - Editing

    /// Adds `rule`, or replaces the rule of the same name — Legado's primary key.
    /// `replacing` is the name the rule had before an edit renamed it.
    func save(_ rule: DictionaryRule, replacing originalName: String? = nil) {
        var next = rules
        if let index = next.firstIndex(where: { $0.name == (originalName ?? rule.name) }) {
            next[index] = rule
            // A rename onto another rule's name replaces that one.
            next = next.enumerated().filter { $0.offset == index || $0.element.name != rule.name }.map(\.element)
        } else if let index = next.firstIndex(where: { $0.name == rule.name }) {
            next[index] = rule
        } else {
            next.append(rule)
        }
        replaceAll(next)
    }

    func setEnabled(_ enabled: Bool, name: String) {
        guard let index = rules.firstIndex(where: { $0.name == name }), rules[index].enabled != enabled else { return }
        var next = rules
        next[index].enabled = enabled
        replaceAll(next)
    }

    func delete(names: Set<String>) {
        replaceAll(rules.filter { !names.contains($0.name) })
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) {
        var next = rules
        let moving = source.map { next[$0] }
        for offset in source.reversed() { next.remove(at: offset) }
        next.insert(contentsOf: moving, at: destination - source.count { $0 < destination })
        replaceAll(next)
    }

    /// Imports a Legado `dictRule` export: one rule object or an array of them. A rule whose
    /// name is already here replaces it, as Legado's import does; the rest are appended in
    /// their `sortNumber` order. Throws when nothing in the data is a usable rule.
    @discardableResult
    func importLegadoData(_ data: Data) throws -> Int {
        let imported = try Self.decodeLegado(data)
        var next = rules
        for rule in imported {
            if let index = next.firstIndex(where: { $0.name == rule.name }) {
                next[index] = rule
            } else {
                next.append(rule)
            }
        }
        replaceAll(next)
        return imported.count
    }

    /// The rules as a Legado `dictRule` export.
    func exportData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .withoutEscapingSlashes]
        return try encoder.encode(rules)
    }

    nonisolated static func decodeLegado(_ data: Data) throws -> [DictionaryRule] {
        let decoder = JSONDecoder()
        let decoded: [DictionaryRule]
        do {
            decoded = try decoder.decode([DictionaryRule].self, from: data)
        } catch let listError {
            do {
                decoded = [try decoder.decode(DictionaryRule.self, from: data)]
            } catch {
                // Neither shape: the list's error says more about a file meant as an export.
                throw listError
            }
        }
        let usable = decoded.filter(\.isUsable)
        guard !usable.isEmpty else { throw DictionaryRuleError.noUsableRule }
        // Legado orders by sortNumber; equal numbers keep file order.
        return usable.enumerated().sorted {
            ($0.element.sortNumber, $0.offset) < ($1.element.sortNumber, $1.offset)
        }.map(\.element)
    }

    private func replaceAll(_ next: [DictionaryRule]) {
        // sortNumber mirrors list order, so an export orders the same way in Legado.
        let ordered = next.enumerated().map { order, rule -> DictionaryRule in
            var copy = rule
            copy.sortNumber = order
            return copy
        }
        // Edits come from screens that wait for `loadIfNeeded`; one before it would write a
        // partial list over the saved one.
        guard isLoaded else {
            AppLogger.error("⟐ dictionary: edit before the rules loaded was dropped")
            return
        }
        guard ordered != rules else { return }
        rules = ordered
        Self.write(ordered)
    }

    // MARK: - Persistence

    /// nil when nothing was ever saved: the built-in rules apply. An unreadable file is
    /// logged and also falls back to them, without overwriting it, so it can be recovered.
    @concurrent
    private nonisolated static func readRules() async -> [DictionaryRule]? {
        let url = fileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        do {
            return try JSONDecoder().decode([DictionaryRule].self, from: Data(contentsOf: url))
        } catch {
            AppLogger.error("⟐ dictionary: rules unreadable; using built-in rules", error: error)
            return nil
        }
    }

    private nonisolated static func write(_ rules: [DictionaryRule]) {
        let url = fileURL
        writeQueue.async {
            do {
                try JSONEncoder().encode(rules).write(to: url, options: .atomic)
            } catch {
                AppLogger.error("⟐ dictionary: rules write failed", error: error)
            }
        }
    }
}
