import Foundation
import Testing
@testable import yuedu_app

@Suite("Local backup archive")
struct LocalBackupArchiveTests {
    private func temporaryURL(_ name: String) -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("local-backup-test-\(UUID().uuidString)-\(name)", isDirectory: false)
    }

    @Test("a written backup reads back as the same files, under WebDAV's names")
    func roundTrip() async throws {
        let files: [String: Data] = [
            BackupPayload.FileName.manifest: Data(#"{"deviceId":"a"}"#.utf8),
            BackupPayload.FileName.books: Data("[]".utf8),
            BackupPayload.FileName.appearance: Data([0, 1, 2, 3]),
        ]
        let url = temporaryURL("backup.zip")
        defer { BackupPayload.removeTemporaryFile(url) }

        try await LocalBackupArchive.write(files, to: url)
        #expect(try await LocalBackupArchive.read(url) == files)
    }

    @Test("names outside the format are not written")
    func unknownNamesDropped() async throws {
        let url = temporaryURL("backup.zip")
        defer { BackupPayload.removeTemporaryFile(url) }

        try await LocalBackupArchive.write([
            BackupPayload.FileName.manifest: Data("{}".utf8),
            "../escape.json": Data("{}".utf8),
        ], to: url)
        #expect(try await LocalBackupArchive.read(url).keys.sorted() == [BackupPayload.FileName.manifest])
    }

    @Test("a zip without a manifest is not a backup")
    func missingManifest() async throws {
        let url = temporaryURL("backup.zip")
        defer { BackupPayload.removeTemporaryFile(url) }

        try await LocalBackupArchive.write([BackupPayload.FileName.books: Data("[]".utf8)], to: url)
        await #expect(throws: BackupError.self) { try await LocalBackupArchive.read(url) }
    }

    @Test("a file that is not a zip is not a backup")
    func notAZip() async throws {
        let url = temporaryURL("backup.zip")
        defer { BackupPayload.removeTemporaryFile(url) }

        try Data("not a zip".utf8).write(to: url)
        await #expect(throws: BackupError.self) { try await LocalBackupArchive.read(url) }
    }

    @Test("the file name sorts by date")
    func fileName() throws {
        var components = DateComponents()
        components.calendar = Calendar(identifier: .gregorian)
        components.year = 2026; components.month = 12; components.day = 12
        components.hour = 21; components.minute = 45
        let date = try #require(components.date)
        #expect(LocalBackupManager.fileName(for: date) == "Yuedu-Backup-20261212-2145.zip")
    }
}
