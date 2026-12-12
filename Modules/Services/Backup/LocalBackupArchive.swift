import Foundation
import ReadiumZIPFoundation

/// The local one-tap backup as a file: a zip whose entries are `BackupPayload`'s files, under
/// the names WebDAV gives them in `/yuedu/` (feedback #158). Unzipped, a local backup is a
/// WebDAV backup folder, and the other way round.
///
/// Reading takes only the names `BackupPayload` knows: anything else in the archive (a newer
/// build's file, a folder a person added) is left unread, and no entry name ever becomes a
/// path of its own, so an archive cannot write outside the place it is read into.
enum LocalBackupArchive {
    /// A customised look with its pictures and fonts runs to tens of megabytes; far past that
    /// is not a backup this app wrote.
    static let maximumExpandedBytes: UInt64 = 1_024 * 1_024 * 1_024

    /// Writes `files` as a new zip at `archiveURL`.
    static func write(_ files: [String: Data], to archiveURL: URL) async throws {
        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("local-backup-write-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { BackupPayload.removeTemporaryFile(staging) }

        let archive = try await Archive(url: archiveURL, accessMode: .create)
        for name in BackupPayload.FileName.all {
            guard let data = files[name] else { continue }
            let fileURL = staging.appendingPathComponent(name, isDirectory: false)
            try data.write(to: fileURL, options: .atomic)
            try await archive.addEntry(with: name, fileURL: fileURL, compressionMethod: .deflate)
        }
    }

    /// The backup files in the zip at `archiveURL`. Throws `BackupError.notABackup` for a file
    /// that is not a zip or holds no manifest, the mark of a backup this app wrote.
    static func read(_ archiveURL: URL) async throws -> [String: Data] {
        let archive: Archive
        let entries: [Entry]
        do {
            archive = try await Archive(url: archiveURL, accessMode: .read)
            entries = try await archive.entries()
        } catch {
            AppLogger.error("⟐ local backup: not a readable zip", error: error)
            throw BackupError.notABackup
        }

        let known = Set(BackupPayload.FileName.all)
        let wanted = entries.filter { $0.type == .file && known.contains($0.path) }
        guard wanted.contains(where: { $0.path == BackupPayload.FileName.manifest }) else {
            throw BackupError.notABackup
        }
        var expandedBytes: UInt64 = 0
        for entry in wanted {
            let (sum, overflow) = expandedBytes.addingReportingOverflow(entry.uncompressedSize)
            guard !overflow, sum <= maximumExpandedBytes else { throw BackupError.tooLarge }
            expandedBytes = sum
        }

        let staging = FileManager.default.temporaryDirectory
            .appendingPathComponent("local-backup-read-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { BackupPayload.removeTemporaryFile(staging) }

        var files: [String: Data] = [:]
        for entry in wanted {
            // Named by the constant it matched, never by anything else the entry carries.
            let destination = staging.appendingPathComponent(entry.path, isDirectory: false)
            _ = try await archive.extract(entry, to: destination)
            files[entry.path] = try Data(contentsOf: destination)
        }
        return files
    }
}
