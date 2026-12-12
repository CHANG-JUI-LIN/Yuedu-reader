import Foundation
import Combine

/// 本地備份 (feedback #158): the whole of this device's data in one zip the reader keeps
/// wherever they like (檔案, AirDrop, a computer), and the restore that reads it back.
///
/// Holds no format of its own: the files are `BackupPayload`'s, the same a WebDAV backup
/// writes, plus the reading setup and the customised look with their fonts and pictures.
/// The views call these two use cases and nothing below them.
@MainActor
final class LocalBackupManager: @MainActor ObservableObject {
    static let shared = LocalBackupManager()

    /// True while a backup is written or a restore applied; the rows are disabled meanwhile.
    @Published private(set) var isWorking = false
    @Published private(set) var lastBackupDate: Date? {
        didSet { UserDefaults.standard.set(lastBackupDate, forKey: Self.lastBackupKey) }
    }

    private static let lastBackupKey = "local_backup_last_date"

    /// Bound at launch so a restore merges into the live shelf (mirrors `WebDAVManager.bind`).
    private weak var boundBookStore: BookStore?

    private init() {
        lastBackupDate = UserDefaults.standard.object(forKey: Self.lastBackupKey) as? Date
    }

    func bind(bookStore: BookStore) {
        boundBookStore = bookStore
    }

    /// Writes a backup zip to a temporary file and returns it, for the share sheet to save.
    func makeBackupFile() async throws -> URL {
        isWorking = true
        defer { isWorking = false }
        let files = try await BackupPayload.collect(includesCustomization: true)
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent(Self.fileName(for: Date()), isDirectory: false)
        BackupPayload.removeTemporaryFile(url)
        try await LocalBackupArchive.write(files, to: url)
        lastBackupDate = Date()
        return url
    }

    /// Replaces this device's data with the backup at `url`, a file the document picker
    /// handed over (security-scoped).
    func restore(from url: URL) async throws {
        isWorking = true
        defer { isWorking = false }
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }
        let files = try await LocalBackupArchive.read(url)
        try await BackupPayload.apply(files, bookStore: boundBookStore)
    }

    /// `Yuedu-Backup-20261212-2145.zip`: sorts by date in 檔案, and stays a plain ASCII name
    /// every place the reader might save it to accepts.
    nonisolated static func fileName(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyyMMdd-HHmm"
        return "Yuedu-Backup-\(formatter.string(from: date)).zip"
    }
}
