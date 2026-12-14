import Foundation

/// The one way the app's own flows write or delete a saved cover: download
/// (`downloadAndSave`), 相簿 / 封面搜索 picks and 重設封面 (`BookStore`).
///
/// A write creates the directory first, since 快取管理 or the system may have removed
/// it since launch, and replaces the file atomically, so a decode running at the
/// same moment reads the old bytes or the new ones, never half of each. A failed
/// write throws and leaves the previous file and its cached bitmap untouched; a
/// successful one invalidates that filename, so the shelf redraws it without a
/// restart, and a load that read the old bytes cannot publish them afterwards.
struct BookCoverFileStore: Sendable {
    let root: URL
    let pipeline: CoverImagePipeline

    static var live: BookCoverFileStore {
        BookCoverFileStore(root: StorageLocations.applicationSupportRoot, pipeline: .shared)
    }

    func location(of filename: String) -> URL {
        StorageLocations.coverFileLocation(filename, in: root)
    }

    func write(_ data: Data, filename: String) throws {
        let url = location(of: filename)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try data.write(to: url, options: .atomic)
        pipeline.invalidate([.bookCover(filename: filename)])
    }

    /// Deletes a saved cover. A file already gone is not an error; anything else is
    /// logged. The bitmap is invalidated either way, so nothing keeps drawing a file
    /// the book no longer points at.
    func remove(filename: String) {
        do {
            try FileManager.default.removeItem(at: location(of: filename))
        } catch CocoaError.fileNoSuchFile {
            // Already gone: the state the caller wanted.
        } catch {
            AppLogger.cache("⟐ cover file could not be removed", error: error)
        }
        pipeline.invalidate([.bookCover(filename: filename)])
    }
}
