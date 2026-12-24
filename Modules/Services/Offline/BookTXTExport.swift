import Foundation

/// 匯出 TXT (feedback #351): an online book's downloaded chapters as one text file, as Legado's
/// 導出 writes it — the name and the author, then each chapter's title and text, 替換規則 applied.
///
/// It reads only what is on this device: a chapter that is not is left out and counted, never
/// fetched behind the person's back.
enum BookTXTExport {
    struct Request: Identifiable, Equatable {
        let id = UUID()
        let bookID: UUID
    }

    struct Result: Equatable, Sendable {
        let fileURL: URL
        let chapterCount: Int
        /// The chapters left out: not downloaded, or with no text to write.
        let missingCount: Int
    }

    struct NothingDownloaded: LocalizedError {
        var errorDescription: String? { localized("沒有已下載的章節。") }
    }

    /// A text book read online, with something of it downloaded.
    static func isOffered(for book: ReadingBook) -> Bool {
        book.isOnline && book.resolvedPipelineKind == .html
            && (book.offlineDownloadState == .available || book.downloadedChapterCount > 0)
    }

    /// Writes the file, a chapter at a time: a book can have thousands. `@concurrent`: a file read
    /// and an HTML pass per chapter, never on the main thread.
    ///
    /// - Parameter book: with its table of contents (`BookStore.readingBook(id:)`).
    @concurrent
    static func write(_ book: ReadingBook, to directory: URL = defaultDirectory) async throws -> Result {
        let startedAt = ProcessInfo.processInfo.systemUptime
        let refs = book.onlineChapters ?? []
        let service = OnlineChapterContentService(book: book, store: nil)
        let rules = ReplaceRuleStore.rules(for: service.replaceRuleScopeURL)

        // One export at a time stands in the folder; the last one was shared already.
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent(filename(for: book))
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else {
            throw CocoaError(.fileWriteUnknown, userInfo: [NSFilePathErrorKey: url.path])
        }
        let file = try FileHandle(forWritingTo: url)
        defer {
            do { try file.close() } catch { AppLogger.error("⟐ TXT export file not closed", error: error) }
        }
        var header = book.title
        if !book.author.isEmpty { header += "\n" + localized("作者") + "：" + book.author }
        try file.write(contentsOf: Data(header.utf8))

        var written = 0, missing = 0
        for (index, ref) in refs.enumerated() {
            try Task.checkCancellation()
            let title = service.title(at: index)
            var section = "\n\n\n" + title
            if !ref.shouldRenderAsVolumeSeparator {
                guard let text = try await text(at: index, from: service, rules: rules) else {
                    missing += 1
                    continue
                }
                section += "\n\n" + body(text, withoutTitle: title)
                written += 1
            }
            try file.write(contentsOf: Data(section.utf8))
        }
        guard written > 0 else { throw NothingDownloaded() }
        try file.write(contentsOf: Data("\n".utf8))
        SourcePerfTrace.record("export.txt", "\(written)/\(written + missing)ch", since: startedAt)
        return Result(fileURL: url, chapterCount: written, missingCount: missing)
    }

    static var defaultDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("BookTXTExport", isDirectory: true)
    }

    /// Nil for a chapter with no text on this device.
    private static func text(
        at index: Int, from service: OnlineChapterContentService, rules: [ReplaceRule]
    ) async throws -> String? {
        let payload: ChapterContentPayload
        do {
            payload = try await service.payload(at: index, policy: .savedText)
        } catch BookContentProviderError.contentNotCached {
            return nil
        }
        let text = ReplaceRuleEngine.apply(rules, to: OnlineChapterTextSource.plainText(of: payload))
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    /// The chapter's page starts with its title, once or twice; the file has written it already.
    static func body(_ text: String, withoutTitle title: String) -> String {
        func key(_ line: Substring) -> String { line.filter { !$0.isWhitespace } }
        let titleKey = key(title[...])
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)[...]
        while let first = lines.first, key(first).isEmpty || key(first) == titleKey { lines.removeFirst() }
        return lines.joined(separator: "\n")
    }

    /// The book's name, without the characters a file name cannot have.
    static func filename(for book: ReadingBook) -> String {
        let name = book.title
            .components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters).union(.newlines))
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        // A name is at most 255 bytes, four to a character at the most.
        return (name.isEmpty ? "book" : String(name.prefix(60))) + ".txt"
    }
}
