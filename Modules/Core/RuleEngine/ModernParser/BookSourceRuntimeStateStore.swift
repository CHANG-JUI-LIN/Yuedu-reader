import CryptoKit
import Foundation

extension Notification.Name {
    /// Posted only after a user action changes a source variable: an editor save,
    /// or a login-sheet script (登录 / loginUi buttons) calling `source.setVariable` or
    /// `source.put`.
    ///
    /// Rule JS also calls `source.setVariable(...)` while discover/content is
    /// running. Broadcasting those internal writes would cancel and restart the
    /// same discover evaluation indefinitely, so runtime bridges continue to use
    /// `setSourceVariableJSON` while user-driven paths use `setUserSourceVariableJSON`.
    static let bookSourceUserVariableDidChange = Notification.Name(
        "bookSourceUserVariableDidChange"
    )
}

/// Persistent runtime state owned by an imported Legado book source.
///
/// Source variables are intentionally kept outside `BookSource`: imported rule
/// JSON remains immutable, while settings changed by `source.setVariable(...)`
/// survive search/detail/toc/content sessions and app relaunches.
///
/// Each source keeps its state in a `UserDefaults` suite of its own. Source scripts write
/// here at request rate — a search rule's `java.put` runs once per result row, and a
/// background metadata pass searches dozens of sources per book — and CFPrefs writes a
/// suite's whole plist again for each change. While every source shared one suite, a single
/// changed id cost the state of all of them: about 40 KB per search page with 86 sources
/// (3.0.0 (140): a 4.3 GB disk-write exception, Crashlytics afe8e4bd855dd39d55423aab8a7a721b;
/// measured in `UserDefaultsDiskWriteTests`).
///
/// All mutable `UserDefaults` access is serialized by `queue`; the remaining
/// stored properties are immutable after initialization. This makes the shared
/// instance safe to call from the detached search-presentation worker.
final class BookSourceRuntimeStateStore: @unchecked Sendable {
    static let shared = BookSourceRuntimeStateStore()

    private static let variableKey = "sourceVariableJSON"
    private static let keyValuesKey = "sourceKeyValues"
    /// Set once the variable's strings were copied into the key/value store, or once this
    /// build wrote a variable (`splitKeyValuesFromVariable`).
    private static let keyValuesSplitKey = "keyValuesSplitFromVariable"
    /// The keys `splitKeyValuesFromVariable` copied out of the variable.
    private static let keysCopiedFromVariableKey = "keysCopiedFromVariable"
    private static let userValueRevisionKey = "userValueRevision"

    /// The one suite every source shared until 2026-10-29, emptied into the per-source suites
    /// on first use; each source's suite is this name followed by its digest.
    private let sharedSuiteName: String
    private let queue = DispatchQueue(label: "com.yuedu.bookSourceRuntimeState")
    /// Suites already opened, by suite name. Touched only on `queue`.
    private var suites: [String: UserDefaults] = [:]

    /// `sharedSuiteName` is a test's own; the app uses the default.
    init(sharedSuiteName: String = "com.yuedu.bookSourceRuntimeState") {
        self.sharedSuiteName = sharedSuiteName
        queue.sync { moveSharedSuiteIntoSourceSuites() }
    }

    /// The suite holding one source's state.
    func suiteName(for sourceUrl: String) -> String {
        let digest = SHA256.hash(data: Data(sourceUrl.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
        return "\(sharedSuiteName).\(digest)"
    }

    func sourceVariableJSON(for sourceUrl: String) -> String? {
        queue.sync {
            defaults(for: sourceUrl).string(forKey: Self.variableKey)
        }
    }

    func setSourceVariableJSON(_ json: String?, for sourceUrl: String) {
        queue.sync {
            let defaults = defaults(for: sourceUrl)
            guard let json, !json.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                defaults.removeObject(forKey: Self.variableKey)
                return
            }
            guard defaults.string(forKey: Self.variableKey) != json else { return }
            defaults.set(json, forKey: Self.variableKey)
            // This build never puts into the variable: nothing in it is for `source.get`.
            if !defaults.bool(forKey: Self.keyValuesSplitKey) {
                defaults.set(true, forKey: Self.keyValuesSplitKey)
            }
        }
    }

    /// Persists a source variable entered by the user and tells live consumers
    /// to invalidate their source-scoped presentation state.
    func setUserSourceVariableJSON(_ json: String?, for sourceUrl: String) {
        let previous = sourceVariableJSON(for: sourceUrl)
        setSourceVariableJSON(json, for: sourceUrl)
        let current = sourceVariableJSON(for: sourceUrl)
        guard previous != current else { return }
        NotificationCenter.default.post(
            name: .bookSourceUserVariableDidChange,
            object: nil,
            userInfo: ["sourceURL": sourceUrl]
        )
    }

    /// Parsed `source.setVariable(...)` payload for this source.
    ///
    /// Empty when the source has no variables yet, or when the stored payload is
    /// not a JSON object — some sources persist a JSON *array* (their rules read
    /// it as `JSON.parse(source.getVariable())[0]`), and those carry no keyed
    /// settings for callers of this method to read.
    func sourceVariables(for sourceUrl: String) -> [String: Any] {
        guard let json = sourceVariableJSON(for: sourceUrl),
              let data = json.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return [:] }
        return dict
    }

    func sourceValue(for sourceUrl: String, key entryKey: String) -> String? {
        queue.sync {
            let values = defaults(for: sourceUrl).dictionary(forKey: Self.keyValuesKey) as? [String: String]
            return values?[entryKey]
        }
    }

    func setSourceValue(_ value: String, for sourceUrl: String, key entryKey: String) {
        queue.sync {
            let defaults = defaults(for: sourceUrl)
            // Written now, the value is the writer's, the same as the copied one or not.
            if let copied = defaults.stringArray(forKey: Self.keysCopiedFromVariableKey), copied.contains(entryKey) {
                defaults.set(copied.filter { $0 != entryKey }, forKey: Self.keysCopiedFromVariableKey)
            }
            var values = defaults.dictionary(forKey: Self.keyValuesKey) as? [String: String] ?? [:]
            guard values[entryKey] != value else { return }
            values[entryKey] = value
            defaults.set(values, forKey: Self.keyValuesKey)
        }
    }

    /// Stores a value a script wrote because the user pressed something in the login sheet,
    /// and tells live consumers, as `setUserSourceVariableJSON` does: the source's discover
    /// rules may read it with `source.get`.
    func setUserSourceValue(_ value: String, for sourceUrl: String, key entryKey: String) {
        let previous = sourceValue(for: sourceUrl, key: entryKey)
        setSourceValue(value, for: sourceUrl, key: entryKey)
        guard previous != value else { return }
        queue.sync {
            let defaults = defaults(for: sourceUrl)
            defaults.set(defaults.integer(forKey: Self.userValueRevisionKey) + 1, forKey: Self.userValueRevisionKey)
        }
        NotificationCenter.default.post(
            name: .bookSourceUserVariableDidChange,
            object: nil,
            userInfo: ["sourceURL": sourceUrl]
        )
    }

    /// Counts the values `setUserSourceValue` changed: part of what a cached discover category
    /// list was built from, since its rules may read them with `source.get`.
    func userValueRevision(for sourceUrl: String) -> Int {
        queue.sync { defaults(for: sourceUrl).integer(forKey: Self.userValueRevisionKey) }
    }

    /// The keys whose value the key/value store took over from the variable, where earlier builds
    /// kept it (`splitKeyValuesFromVariable`), and nothing has written since; one the store held
    /// on its own is not among them, the variable's value the same or not.
    func keysCopiedFromVariable(for sourceUrl: String) -> Set<String> {
        queue.sync { Set(defaults(for: sourceUrl).stringArray(forKey: Self.keysCopiedFromVariableKey) ?? []) }
    }

    /// Removes `entryKeys` from the source's key/value store. Returns whether any was there.
    @discardableResult
    func removeSourceValues(_ entryKeys: [String], for sourceUrl: String) -> Bool {
        queue.sync {
            let defaults = defaults(for: sourceUrl)
            var values = defaults.dictionary(forKey: Self.keyValuesKey) as? [String: String] ?? [:]
            let present = entryKeys.filter { values[$0] != nil }
            guard !present.isEmpty else { return false }
            for key in present { values.removeValue(forKey: key) }
            defaults.set(values, forKey: Self.keyValuesKey)
            return true
        }
    }

    /// Opens (once) the suite holding `sourceUrl`'s state. Call on `queue`.
    private func defaults(for sourceUrl: String) -> UserDefaults {
        defaults(suiteName: suiteName(for: sourceUrl))
    }

    private func defaults(suiteName: String) -> UserDefaults {
        if let defaults = suites[suiteName] { return defaults }
        guard let defaults = UserDefaults(suiteName: suiteName) else {
            // `UserDefaults(suiteName:)` is nil only for the app's own bundle id or
            // NSGlobalDomain, which a `com.yuedu.…` name never is.
            preconditionFailure("UserDefaults refused suite \(suiteName)")
        }
        dropRunawayVariable(in: defaults, suiteName: suiteName)
        splitKeyValuesFromVariable(in: defaults, suiteName: suiteName)
        suites[suiteName] = defaults
        return defaults
    }

    /// A variable this long that also holds `runawayEscapeRun` is one `source.put` nested
    /// into itself, not settings.
    static let runawayVariableLength = 4 * 1024 * 1024
    /// Each nesting escapes the backslashes of the one inside it, so a run of 2ⁿ−1 backslashes
    /// marks n levels; settings never hold 64 in a row.
    static let runawayEscapeRun = String(repeating: "\\", count: 64)

    /// Drops a variable that earlier builds let grow by storing `source.put` inside it
    /// (`LegadoSourceBridge.put`): it doubled on each run, and 3.0.4 (177) crashed serializing
    /// 489,397,975 bytes in `put`, in the discover page's reload and in CFPrefs writing the
    /// suite (Crashlytics df09b1e7…, 7464b121…, d63af65a…, TestFlight ANxC3ZhyRHeBNZHZdlVkKCU).
    /// `put` no longer writes the variable, but every write to this suite still rewrites the
    /// whole plist, so the stored value has to go before anything else touches the suite.
    /// Only a variable both that long and nested that deep goes. The source's settings in it are
    /// lost; its scripts set them again as on a first run.
    ///
    /// Runs once per suite per launch, when the suite is opened. Delete once no install can
    /// still carry a variable written by a build before this fix (3.0.4 and earlier).
    private func dropRunawayVariable(in defaults: UserDefaults, suiteName: String) {
        guard let json = defaults.string(forKey: Self.variableKey),
              (json as NSString).length > Self.runawayVariableLength,
              json.contains(Self.runawayEscapeRun) else { return }
        defaults.removeObject(forKey: Self.variableKey)
        AppLogger.parse("⟐ dropped runaway source variable", context: [
            "suite": suiteName,
            "utf16": "\((json as NSString).length)"
        ])
    }

    /// Builds before 583691ad stored `source.put` inside a JSON-object variable. Copies each
    /// string the variable holds into the key/value store, once, when the suite is first opened,
    /// before any script of this build reads or writes it, so a login token or a discover filter
    /// choice put there is still found (a put always stored a string). A key the store already
    /// holds keeps its value: `java.put` with no book in scope wrote it there, and in Legado
    /// that is `source.put` (`AnalyzeRule.put` falls back to `source?.put`), one store with
    /// one value per key, while the variable's copy may be a setting `setVariable` wrote.
    ///
    /// Delete with `dropRunawayVariable`, once no install can carry a variable written by a
    /// build before this fix (3.0.4 and earlier).
    private func splitKeyValuesFromVariable(in defaults: UserDefaults, suiteName: String) {
        guard !defaults.bool(forKey: Self.keyValuesSplitKey),
              let json = defaults.string(forKey: Self.variableKey) else { return }
        defaults.set(true, forKey: Self.keyValuesSplitKey)
        let object: [String: Any]
        do {
            guard let parsed = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return }
            object = parsed
        } catch {
            // An opaque token or a broken payload: earlier builds put nothing into it.
            return
        }
        var values = defaults.dictionary(forKey: Self.keyValuesKey) as? [String: String] ?? [:]
        let copied = object.compactMapValues { $0 as? String }.filter { values[$0.key] == nil }
        guard !copied.isEmpty else { return }
        values.merge(copied) { stored, _ in stored }
        defaults.set(values, forKey: Self.keyValuesKey)
        defaults.set(copied.keys.sorted(), forKey: Self.keysCopiedFromVariableKey)
        AppLogger.parse("⟐ source.put values moved out of the variable", context: [
            "suite": suiteName, "keys": "\(copied.count)"
        ])
    }

    /// Moves what earlier builds kept in the one shared suite —
    /// `bookSourceRuntime.<sha256 of the source URL>.<field>` — into each source's own suite,
    /// then empties the shared suite. Runs on every first use; once moved there is nothing
    /// left to read. Delete with `purgeLegacyAndroidIds` once no install can still carry the
    /// shared suite.
    private func moveSharedSuiteIntoSourceSuites() {
        guard let shared = UserDefaults(suiteName: sharedSuiteName) else { return }
        let entries = shared.dictionaryRepresentation().filter { $0.key.hasPrefix("bookSourceRuntime.") }
        guard !entries.isEmpty else { return }
        let didPurge = shared.bool(forKey: "bookSourceRuntime.didPurgeLegacyAndroidIds")
        var moved = 0
        for (storageKey, value) in entries {
            let parts = storageKey.split(separator: ".")
            guard parts.count == 3, parts[0] == "bookSourceRuntime", parts[1].count == 64 else { continue }
            var value = value
            if !didPurge, parts[2] == Self.keyValuesKey, let entries = value as? [String: String] {
                value = purgeLegacyAndroidIds(entries)
            }
            // Written straight to the suite, not through `defaults(suiteName:)`: opening it there
            // would run `splitKeyValuesFromVariable` before its variable arrives, and cache it.
            UserDefaults(suiteName: "\(sharedSuiteName).\(parts[1])")?.set(value, forKey: String(parts[2]))
            moved += 1
        }
        UserDefaults.standard.removePersistentDomain(forName: sharedSuiteName)
        AppLogger.parse("⟐ source runtime state moved to per-source suites", context: ["entries": "\(moved)"])
    }

    /// Drops device ids this app wrote wrongly from a source's key/value store.
    ///
    /// `java.androidId()` used to return `identifierForVendor` — a 36-char uppercase
    /// UUID — where Android hands out 16 lowercase hex characters. Sources cache it in
    /// their own key/value store (知秋番茄: `source.put('androidId', …)`) and read that
    /// back before ever calling us again, so fixing `androidId()` alone would never
    /// reach a device that had already run the source once. Drops only entries whose
    /// key names a device id AND whose value is exactly that old shape — a source's own
    /// settings are never touched. Runs while the shared suite is moved, before any source
    /// JS can read it.
    ///
    /// Delete this (and `LegadoJSBridge.isLegacyVendorUUIDAndroidId`) once no install
    /// can still be carrying a pre-fix value.
    private func purgeLegacyAndroidIds(_ entries: [String: String]) -> [String: String] {
        let stale = entries.filter { entry in
            entry.key.lowercased().contains("androidid")
                && LegadoJSBridge.isLegacyVendorUUIDAndroidId(entry.value)
        }
        guard !stale.isEmpty else { return entries }
        AppLogger.parse("⟐ purged legacy androidId", context: [
            "keys": stale.keys.sorted().joined(separator: ",")
        ])
        return entries.filter { stale[$0.key] == nil }
    }
}
