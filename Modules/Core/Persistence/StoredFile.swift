import Foundation

/// How a store reads the file that holds the user's data, and whether it may write over it.
///
/// Only a missing file is an empty store. A file that is there but does not read or decode
/// still holds the user's data, so a store that took it for empty would replace it with its
/// next save — the 來源配置, the RSS subscriptions, gone, with nothing in the log:
///
/// - **no file**: a new store, empty, free to write;
/// - **the bytes cannot be read**: nothing may write over the file. The next read decides
///   again, so a file that reads later is written again;
/// - **the bytes do not decode**: they are copied next to the file
///   (`<name>.corrupt-<mtime>.<ext>`) before anything writes over it, and the store starts
///   empty. When the copy cannot be made, nothing may write over the file.
///
/// The copy is named after the file's modification time, so a second launch that meets the
/// same bytes finds the copy it already made instead of making another.
enum StoredFile {
    /// What a read found, and what the store may do with its file.
    struct Load<Value> {
        /// What the file held. Nil when there is no file, or it did not read or decode.
        var value: Value?
        /// Whether the store may write over its file. False only when the file's bytes are
        /// not safe anywhere else.
        var writesAllowed: Bool
        /// The file was there and did not read or decode: the store starts without what it
        /// held.
        var lostContents: Bool

        static var missing: Load { Load(value: nil, writesAllowed: true, lostContents: false) }
    }

    /// Reads and decodes `url`. `name` names the store in the log.
    static func load<Value>(
        _ url: URL,
        named name: String,
        decode: (Data) throws -> Value
    ) -> Load<Value> {
        let data: Data
        switch readBytes(url, named: name) {
        case .missing:
            return .missing
        case .unreadable:
            return Load(value: nil, writesAllowed: false, lostContents: true)
        case .read(let bytes):
            data = bytes
        }
        do {
            return Load(value: try decode(data), writesAllowed: true, lostContents: false)
        } catch {
            AppLogger.error("\(name) could not be decoded", error: error,
                            context: ["file": url.lastPathComponent, "bytes": data.count])
            return Load(value: nil, writesAllowed: keepAside(data, of: url, named: name), lostContents: true)
        }
    }

    /// Reads and decodes a JSON file.
    static func load<Value: Decodable>(
        _ type: Value.Type,
        from url: URL,
        named name: String,
        decoder: JSONDecoder = JSONDecoder()
    ) -> Load<Value> {
        load(url, named: name) { try decoder.decode(Value.self, from: $0) }
    }

    /// What reading a store's file found, before any decoding.
    enum Bytes {
        case missing
        /// The file is there and its bytes could not be read; the error is logged.
        case unreadable
        case read(Data)
    }

    /// Reads a store's file. Only a missing file is `missing`; any other failure is logged.
    static func readBytes(_ url: URL, named name: String) -> Bytes {
        do {
            return .read(try Data(contentsOf: url))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .missing
        } catch {
            AppLogger.error("\(name) could not be read; it will not be written over", error: error,
                            context: ["file": url.lastPathComponent])
            return .unreadable
        }
    }

    /// Copies bytes that did not decode next to `url`, before anything writes over it.
    /// Returns whether the bytes are safe: when false, nothing may write over `url`.
    static func keepAside(_ data: Data, of url: URL, named name: String) -> Bool {
        let backup = backupURL(for: url)
        do {
            try data.write(to: backup, options: .withoutOverwriting)
            AppLogger.error("\(name) kept aside as \(backup.lastPathComponent)", context: ["bytes": data.count])
            return true
        } catch {
            // An earlier launch may have kept exactly these bytes already.
            if case .read(let kept) = readBytes(backup, named: "\(name) kept aside"), kept == data {
                return true
            }
            AppLogger.error("\(name) could not be kept aside; it will not be written over", error: error,
                            context: ["backup": backup.lastPathComponent])
            return false
        }
    }

    /// `<name>.corrupt-<mtime>.<ext>`, beside `url`.
    static func backupURL(for url: URL) -> URL {
        let modified: Date
        do {
            modified = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? Date()
        } catch {
            AppLogger.cache("⟐ modification date of \(url.lastPathComponent) could not be read", error: error)
            modified = Date()
        }
        let ext = url.pathExtension.isEmpty ? "json" : url.pathExtension
        return url.deletingPathExtension()
            .appendingPathExtension("corrupt-\(Int(modified.timeIntervalSince1970))")
            .appendingPathExtension(ext)
    }
}

extension StoredFile.Load: Sendable where Value: Sendable {}
