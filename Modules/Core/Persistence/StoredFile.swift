import Foundation

/// What reading a store's own file found, and with it whether the store may write over it.
///
/// Only a missing file is an empty store. A file that is there but does not read or decode
/// still holds the user's data; a store that took it for empty replaced it with its next save.
enum StoredFile<Value> {
    /// No file: a new store, empty, free to write.
    case missing
    case read(Value)
    /// The file is there and its bytes are safe nowhere else: they could not be read (before
    /// the first unlock, an I/O error), or did not decode and could not be copied. Nothing may
    /// write over the file; a later read decides again.
    case unreadable
    /// The bytes did not decode and are kept beside the file (`StoredFileBackup.keepAside`).
    /// The store starts empty and may write.
    case undecodable

    /// Reads and decodes `url`. `name` names the store in the log.
    static func load(_ url: URL, named name: String, decode: (Data) throws -> Value) -> StoredFile {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch CocoaError.fileReadNoSuchFile {
            return .missing
        } catch {
            AppLogger.error("\(name) could not be read; it will not be written over", error: error,
                            context: ["file": url.lastPathComponent])
            return .unreadable
        }
        do {
            return .read(try decode(data))
        } catch {
            AppLogger.error("\(name) could not be decoded", error: error,
                            context: ["file": url.lastPathComponent, "bytes": data.count])
            return StoredFileBackup.keepAside(data, of: url, named: name) ? .undecodable : .unreadable
        }
    }
}

extension StoredFile: Sendable where Value: Sendable {}

/// Copies of store files that did not decode: `<name>.corrupt-<mtime>[-<n>].<ext>`, beside the file.
enum StoredFileBackup {
    /// Copies `data`, the bytes of `url`, beside it. Returns whether they are safe there; when
    /// not, nothing may write over `url`.
    ///
    /// A name holds a whole copy or nothing: the bytes go to a temporary file first and are
    /// moved into place, so an app killed half-way leaves no partial copy under the name. A
    /// name already taken by other bytes is left alone and the next one is tried; one taken by
    /// these bytes is the copy an earlier launch made.
    static func keepAside(_ data: Data, of url: URL, named name: String) -> Bool {
        let fileManager = FileManager.default
        let temporary = url.deletingLastPathComponent()
            .appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")
        do {
            let stem = "corrupt-\(Int(try modificationDate(of: url).timeIntervalSince1970))"
            var number = 1
            while true {
                let backup = url.deletingPathExtension()
                    .appendingPathExtension(number == 1 ? stem : "\(stem)-\(number)")
                    .appendingPathExtension(url.pathExtension)
                do {
                    if try Data(contentsOf: backup) == data { return true }
                    number += 1
                    continue
                } catch CocoaError.fileReadNoSuchFile {
                    // The name is free.
                }
                try data.write(to: temporary)
                try fileManager.moveItem(at: temporary, to: backup)
                AppLogger.error("\(name) kept aside as \(backup.lastPathComponent)", context: ["bytes": data.count])
                return true
            }
        } catch {
            AppLogger.error("\(name) could not be kept aside; it will not be written over", error: error,
                            context: ["file": url.lastPathComponent])
            if fileManager.fileExists(atPath: temporary.path) {
                do {
                    try fileManager.removeItem(at: temporary)
                } catch {
                    AppLogger.cache("\(name): a partial copy could not be removed", error: error)
                }
            }
            return false
        }
    }

    private static func modificationDate(of url: URL) throws -> Date {
        guard let date = try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        return date
    }
}
