import CryptoKit
import Foundation
import os

/// `StoredFile`'s rule for a value the app keeps as JSON in `UserDefaults`: the user's own
/// themes, fonts, title styles, highlight rules, icons.
///
/// Only an absent value is an empty store. Bytes that do not decode — written by a newer
/// build, or damaged — still hold what the user made, and the next edit would replace them.
/// They are copied to a file first (`keptDirectory`, named by their contents, so the same
/// bytes are kept once however many launches meet them). When the copy cannot be made,
/// `save` and `remove` leave the key as it is, and each later write tries the copy again
/// (`takesWrites`): space freed since lets it through.
enum StoredDefaults {
    /// Where bytes that did not decode are kept: Application Support/Kept settings.
    static var keptDirectory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("Kept settings", isDirectory: true)
    }

    /// Keys whose bytes did not decode and could not be kept aside, with the folder they go to.
    private static let blockedKeys = OSAllocatedUnfairLock<[String: URL]>(initialState: [:])

    /// The value under `key`; nil when there is none, or it does not decode. `name` names it
    /// in the log.
    static func load<Value: Decodable>(
        _ type: Value.Type,
        key: String,
        named name: String,
        defaults: UserDefaults = .standard,
        decoder: JSONDecoder = JSONDecoder(),
        keptIn directory: URL = keptDirectory
    ) -> Value? {
        guard let data = defaults.data(forKey: key) else {
            unblock(key)
            return nil
        }
        do {
            let value = try decoder.decode(Value.self, from: data)
            unblock(key)
            return value
        } catch {
            AppLogger.error("\(name) could not be decoded", error: error, context: ["key": key, "bytes": data.count])
            _ = keepAside(data, key: key, named: name, in: directory)
            return nil
        }
    }

    /// Copies bytes under `key` that did not decode to a file, before anything replaces them.
    /// Returns whether they are safe; when not, `save` and `remove` leave `key` alone.
    @discardableResult
    static func keepAside(_ data: Data, key: String, named name: String, in directory: URL = keptDirectory) -> Bool {
        let digest = SHA256.hash(data: data).prefix(8).map { String(format: "%02x", $0) }.joined()
        let url = directory.appendingPathComponent("\(key)-\(digest).json")
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: url, options: .withoutOverwriting)
            AppLogger.error("\(name) kept aside as \(url.lastPathComponent)", context: ["bytes": data.count])
        } catch {
            // An earlier launch may have kept exactly these bytes already.
            guard case .read(let kept) = StoredFile.readBytes(url, named: "\(name) kept aside"), kept == data else {
                AppLogger.error("\(name) could not be kept aside; it will not be replaced", error: error, context: ["key": key])
                blockedKeys.withLock { $0[key] = directory }
                return false
            }
        }
        unblock(key)
        return true
    }

    /// Whether the value under `key` may be replaced: there is none, it decoded, or its bytes
    /// are kept aside. Bytes that could not be kept are tried again here, so the block lasts
    /// only as long as its cause. A caller that changes memory along with the value asks
    /// first, and changes nothing when the answer is no.
    static func takesWrites(key: String, named name: String, defaults: UserDefaults = .standard) -> Bool {
        guard let directory = blockedKeys.withLock({ $0[key] }) else { return true }
        guard let data = defaults.data(forKey: key) else {
            unblock(key)
            return true
        }
        guard keepAside(data, key: key, named: name, in: directory) else {
            AppLogger.error("\(name) not stored: the value there did not decode and could not be kept aside",
                            context: ["key": key])
            return false
        }
        return true
    }

    /// Stores `value` as JSON under `key`, unless the bytes there are not safe. Returns
    /// whether it was stored.
    @discardableResult
    static func save<Value: Encodable>(
        _ value: Value,
        key: String,
        named name: String,
        defaults: UserDefaults = .standard,
        encoder: JSONEncoder = JSONEncoder()
    ) -> Bool {
        guard takesWrites(key: key, named: name, defaults: defaults) else { return false }
        do {
            defaults.set(try encoder.encode(value), forKey: key)
            return true
        } catch {
            AppLogger.error("\(name) could not be encoded; the stored value stays", error: error, context: ["key": key])
            return false
        }
    }

    /// Removes the value under `key`, unless the bytes there are not safe.
    static func remove(key: String, named name: String, defaults: UserDefaults = .standard) {
        guard takesWrites(key: key, named: name, defaults: defaults) else { return }
        defaults.removeObject(forKey: key)
    }

    private static func unblock(_ key: String) {
        _ = blockedKeys.withLock { $0.removeValue(forKey: key) }
    }
}
