import Combine
import Foundation

/// The installed modules, as the app shows them (Phase 6e): the one owner every screen reads —
/// 資源庫's 模組, a module's page, the name a module's book shows under. `RuleModuleStore` is
/// the disk; this is its published copy, read off the main actor and replaced after each write.
///
/// The official modules (`OfficialRuleModules`, M2) are read with it and listed first, so every
/// path that takes the installed modules — rows, search, fill, a section's form — takes them
/// too. Only 資源庫 tells them apart: 官方模組 and 匯入的模組.
///
/// 停用 (M6, maintainer 2026-10-17: 「加『停用』，一鍵全關」) takes a module out of `modules` —
/// and so out of every path above — while `official`, `imported` and `installed(id:)` still list
/// it for the 模組 page, where it is turned back on.
@MainActor
final class RuleModuleLibrary: ObservableObject {
    static let shared = RuleModuleLibrary()

    /// The official modules this storefront has, then the imported ones, oldest install first;
    /// a module turned off (停用) is left out.
    @Published private(set) var modules: [InstalledRuleModule] = []
    /// The imported ones alone: 匯入的模組.
    @Published private(set) var imported: [InstalledRuleModule] = []
    /// The official ones this storefront has: 官方模組.
    @Published private(set) var official: [InstalledRuleModule] = []
    /// Folders that could not be read: reported, never overwritten (6c).
    @Published private(set) var failures: [RuleModuleStore.Failure] = []
    @Published private(set) var isLoaded = false
    /// Turned off on the 模組 page (停用).
    @Published private(set) var disabled: Set<String>
    /// Turned off with 在資源庫中展示: on the 模組 page only, still in use everywhere else.
    @Published private(set) var hiddenInLibrary: Set<String>
    /// The reader's own value of each module's `globalParams`, by module id and parameter name,
    /// set on the module's page (format 3.0.2). Every module this library publishes carries them
    /// as those parameters' `value`, so each path that reads its modules sends them.
    @Published private(set) var globalValues: [String: [String: String]]

    let store: RuleModuleStore
    private let appVersion: String
    /// The language its modules are shown in (`RuleModule.localized(for:)`).
    private let language: String
    private let officialFiles: @Sendable () -> [URL]
    /// Whether this storefront has the public libraries (`OfficialRuleModules.isAvailable`).
    private let librariesAvailable: () -> Bool
    /// Every bundled official module, whatever the storefront.
    private var bundled: [InstalledRuleModule] = []
    private var availabilityChange: AnyCancellable?
    /// The newest read wins: a read that finishes after a later one is dropped.
    private var generation = 0
    private var editDates: [String: Date]
    private static let editDatesKey = "ruleModules.preferenceEditDates"
    private let preferences: UserDefaults
    private static let disabledKey = "ruleModules.disabled"
    private static let hiddenInLibraryKey = "ruleModules.hiddenInLibrary"
    private static let globalValuesKey = "ruleModules.globalValues"
    /// The imported modules as the store read them, before the reader's global values.
    private var readImported: [InstalledRuleModule] = []

    init(store: RuleModuleStore = RuleModuleStore(), appVersion: String = RuleModuleVersion.app,
         officialFiles: @escaping @Sendable () -> [URL] = { OfficialRuleModules.bundledFiles },
         availability: PublicLibraryAvailability? = .shared,
         language: String = Bundle.main.preferredLocalizations.first ?? "en", preferences: UserDefaults = .standard) {
        self.store = store
        self.preferences = preferences
        editDates = preferences.dictionary(forKey: Self.editDatesKey) as? [String: Date] ?? [:]
        disabled = Set(preferences.stringArray(forKey: Self.disabledKey) ?? [])
        hiddenInLibrary = Set(preferences.stringArray(forKey: Self.hiddenInLibraryKey) ?? [])
        globalValues = preferences.dictionary(forKey: Self.globalValuesKey) as? [String: [String: String]] ?? [:]
        self.appVersion = appVersion
        self.language = language
        self.officialFiles = officialFiles
        librariesAvailable = { availability?.isAvailable ?? true }
        // The storefront is known after launch, and can change.
        availabilityChange = availability?.$countryCode.dropFirst().sink { [weak self] _ in
            Task { @MainActor in self?.publish() }
        }
    }

    /// A module in use: nil when it is not installed, or is turned off.
    func module(id: String) -> InstalledRuleModule? {
        modules.first { $0.module.id == id }
    }

    /// Every installed module, those turned off included: the 模組 page.
    var installed: [InstalledRuleModule] { official + imported }

    /// An installed module, in use or not: its page, and the name its books show under.
    func installed(id: String) -> InstalledRuleModule? {
        installed.first { $0.module.id == id }
    }

    /// The file a module was read from, as its author wrote it: 匯出 (M6). An official module's
    /// is the bundled one.
    func file(of installed: InstalledRuleModule) -> URL? {
        guard installed.isOfficial else { return store.moduleFile(id: installed.module.id) }
        let name = OfficialRuleModules.filePrefix + installed.module.id + ".json"
        return officialFiles().first { $0.lastPathComponent == name }
    }

    func isEnabled(_ id: String) -> Bool { !disabled.contains(id) }

    /// 停用 and its undoing: every screen that reads `modules` follows at once.
    func setEnabled(_ enabled: Bool, id: String) {
        guard enabled == disabled.contains(id) else { return }
        if enabled { disabled.remove(id) } else { disabled.insert(id) }
        preferences.set(disabled.sorted(), forKey: Self.disabledKey)
        recordPreferenceEdit(id)
        publish()
    }

    /// Whether its card is in 資源庫: a module turned off never is.
    func isShownInLibrary(_ id: String) -> Bool { isEnabled(id) && !hiddenInLibrary.contains(id) }

    func setShownInLibrary(_ shown: Bool, id: String) {
        guard shown == hiddenInLibrary.contains(id) else { return }
        if shown { hiddenInLibrary.remove(id) } else { hiddenInLibrary.insert(id) }
        preferences.set(hiddenInLibrary.sorted(), forKey: Self.hiddenInLibraryKey)
        recordPreferenceEdit(id)
    }

    /// Sets the reader's own value of one of the module's `globalParams`; nil goes back to the
    /// module's default. Every screen that reads `modules` follows at once.
    func setGlobalValue(_ value: String?, name: String, id: String) {
        guard globalValues[id]?[name] != value else { return }
        var values = globalValues[id] ?? [:]
        values[name] = value
        globalValues[id] = values.isEmpty ? nil : values
        preferences.set(globalValues, forKey: Self.globalValuesKey)
        recordPreferenceEdit(id)
        publish()
    }

    /// The first read, for a screen that may open before 資源庫 has read it (the Explore home).
    func loadIfNeeded() async {
        guard !isLoaded else { return }
        await load()
    }

    /// Reads the disk again.
    func load() async {
        generation += 1
        let current = generation
        let store = store
        let appVersion = appVersion
        let officialFiles = officialFiles
        let language = language
        let started = SourcePerfTrace.now
        let (listing, bundled) = await Task.detached(priority: .userInitiated) {
            var listing = store.list(appVersion: appVersion)
            listing.modules = listing.modules.map { $0.localized(for: language) }
            return (listing, OfficialRuleModules.load(officialFiles(), appVersion: appVersion).map { $0.localized(for: language) })
        }.value
        SourcePerfTrace.record("modules.library.load",
                               "modules=\(listing.modules.count) official=\(bundled.count) failures=\(listing.failures.count)",
                               since: started, thresholdMs: 0)
        guard current == generation else { return }
        self.bundled = bundled
        readImported = listing.modules
        failures = listing.failures
        publish()
        isLoaded = true
    }

    private func publish() {
        let available = librariesAvailable()
        let official = bundled.filter { OfficialRuleModules.isAvailable($0.module.id, librariesAvailable: available) }
            .map(applyingGlobalValues)
        if self.official != official { self.official = official }
        let imported = readImported.map(applyingGlobalValues)
        if self.imported != imported { self.imported = imported }
        let modules = (official + imported).filter { !disabled.contains($0.module.id) }
        if self.modules != modules { self.modules = modules }
    }

    /// Throws `RuleModuleStoreError`.
    @discardableResult
    func install(_ data: Data, from subscriptionURL: URL?) async throws -> InstalledRuleModule {
        let store = store
        let appVersion = appVersion
        let installed = try await Task.detached(priority: .userInitiated) {
            try store.install(data, from: subscriptionURL, appVersion: appVersion)
        }.value
        await load()
        return installed
    }

    @discardableResult
    func update(id: String, with data: Data, from subscriptionURL: URL? = nil) async throws -> InstalledRuleModule {
        let store = store
        let appVersion = appVersion
        let updated = try await Task.detached(priority: .userInitiated) {
            try store.update(id: id, with: data, from: subscriptionURL, appVersion: appVersion)
        }.value
        await load()
        return updated
    }

    /// Deletes the module's folder, cache included, and its 停用 and 在資源庫中展示: installed
    /// again, it starts on.
    func remove(id: String) async throws {
        let store = store
        try await Task.detached(priority: .userInitiated) { try store.remove(id: id) }.value
        if disabled.contains(id) { setEnabled(true, id: id) }
        if hiddenInLibrary.contains(id) { setShownInLibrary(true, id: id) }
        if globalValues[id] != nil {
            globalValues[id] = nil
            recordPreferenceEdit(id)
            preferences.set(globalValues, forKey: Self.globalValuesKey)
        }
        await load()
    }

    // MARK: - Sync

    private func recordPreferenceEdit(_ id: String) {
        let hasPreference = disabled.contains(id) || hiddenInLibrary.contains(id) || globalValues[id] != nil
        editDates[id] = hasPreference ? Date() : nil
        preferences.set(editDates, forKey: Self.editDatesKey)
    }

    /// What the reader set on the 模組 page, module by module, for the iCloud sync: only the
    /// modules with something set, so one put back as it came is a deletion the sync carries.
    var preferenceSyncItems: [RuleModulePreferenceSyncItem] {
        Set(disabled).union(hiddenInLibrary).union(globalValues.keys).sorted().map { id in
            RuleModulePreferenceSyncItem(id: id, disabled: disabled.contains(id), hiddenInLibrary: hiddenInLibrary.contains(id),
                                         globalValues: globalValues[id] ?? [:], editedAt: editDates[id])
        }
    }

    /// The other devices' 停用, 在資源庫中展示 and global values, merged with this one's.
    func applyPreferencesFromSync(_ items: [RuleModulePreferenceSyncItem]) {
        editDates = [:]
        for item in items { editDates[item.id] = item.editedAt }
        preferences.set(editDates, forKey: Self.editDatesKey)
        disabled = Set(items.filter(\.disabled).map(\.id))
        hiddenInLibrary = Set(items.filter(\.hiddenInLibrary).map(\.id))
        globalValues = Dictionary(items.filter { !$0.globalValues.isEmpty }.map { ($0.id, $0.globalValues) },
                                  uniquingKeysWith: { first, _ in first })
        preferences.set(disabled.sorted(), forKey: Self.disabledKey)
        preferences.set(hiddenInLibrary.sorted(), forKey: Self.hiddenInLibraryKey)
        preferences.set(globalValues, forKey: Self.globalValuesKey)
        publish()
    }

    private func applyingGlobalValues(_ installed: InstalledRuleModule) -> InstalledRuleModule {
        guard let values = globalValues[installed.module.id] else { return installed }
        return InstalledRuleModule(module: installed.module.applyingGlobalValues(values),
                                   subscriptionURL: installed.subscriptionURL, installedAt: installed.installedAt,
                                   updatedAt: installed.updatedAt, isOfficial: installed.isOfficial)
    }
}

/// One module's settings on the 模組 page, as the iCloud sync carries them. An official
/// module's too: it is on every device, and 停用 follows the reader.
struct RuleModulePreferenceSyncItem: Codable, Equatable, Sendable {
    let id: String
    let disabled: Bool
    let hiddenInLibrary: Bool
    let globalValues: [String: String]
    var editedAt: Date? = nil

    /// The settings alone, which is what the sync hashes. `editedAt` is not itself a change:
    /// hashed with it, a setting switched off and back on looked edited at the moment of the
    /// next sync and overwrote values another device had set after it. The sync orders the
    /// two copies by `editedAt` instead (`ICloudSyncManager.resolveMerge`).
    var settings: RuleModulePreferenceSyncItem {
        RuleModulePreferenceSyncItem(id: id, disabled: disabled, hiddenInLibrary: hiddenInLibrary, globalValues: globalValues)
    }
}
