import Foundation

#if DEBUG
/// A shelf for UI tests (`-seed-shelf grouped|ungrouped`), written over `books_meta.json`
/// before `BookStore` first reads it. A fresh simulator has an empty shelf, and the shelf's
/// gesture tests need books in rows: `ungrouped` is twelve books on 全部 alone, `grouped`
/// adds two groups of two ahead of them, so 全部 leads with two folders and the shelf pages.
/// The books have no content file; the tests swipe and tap menus, they never open one.
enum BookStoreTestSeed {
    static func writeShelf(_ layout: String) {
        let groups: [String]
        switch layout {
        case "grouped": groups = ["甲組", "乙組"]
        case "ungrouped": groups = []
        default:
            AppLogger.error("-seed-shelf: unknown layout \(layout); expected grouped or ungrouped")
            return
        }
        // The groups first, so in manual order their folders lead 全部; then enough books for
        // 全部 to scroll on any phone.
        var books: [ReadingBook] = []
        for group in groups {
            for index in 1...2 {
                var book = ReadingBook(title: "\(group)書\(index)", author: "測試作者", contentFilename: "")
                book.group = group
                books.append(book)
            }
        }
        books += (1...12).map { ReadingBook(title: "測試書\($0)", author: "測試作者", contentFilename: "") }
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(books).write(to: StorageLocations.booksMetadataFile, options: .atomic)
        } catch {
            AppLogger.error("-seed-shelf: the shelf was not written: \(error)")
        }
    }

    /// A shelf of one local text book for UI tests (`-seed-local-book <path>`): the file at
    /// `path` copied into the library as a TXT-kind book, read as Markdown by its extension, as
    /// an import would leave it. A UI test opens it through the reader's own UI.
    static func writeLocalBook(from path: String) {
        let source = URL(fileURLWithPath: path)
        let filename = "\(UUID().uuidString).\(source.pathExtension.lowercased())"
        var book = ReadingBook(title: source.deletingPathExtension().lastPathComponent, author: "測試作者",
                               source: "local", contentFilename: filename)
        book.contentPipelineKind = .txt
        do {
            try FileManager.default.createDirectory(at: StorageLocations.bookFile(filename).deletingLastPathComponent(),
                                                    withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: source, to: StorageLocations.bookFile(filename))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode([book]).write(to: StorageLocations.booksMetadataFile, options: .atomic)
        } catch {
            AppLogger.error("-seed-local-book: \(path) was not put on the shelf: \(error)")
        }
    }
}
#endif
