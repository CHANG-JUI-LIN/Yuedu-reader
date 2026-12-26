import Combine
import Foundation
import OSLog
import os
import SwiftSoup
import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import WidgetKit
import ReadiumShared
import YueduCoreText

// Importing and reading TXT and Markdown, and importing manga archives, PDFs and audiobooks.
extension BookStore {
    @MainActor @discardableResult
    func importTxt(url: URL, title: String? = nil, author: String? = nil) async throws -> ReadingBook {
        let fallbackTitle = title ?? url.deletingPathExtension().lastPathComponent
        let filename = "\(UUID().uuidString).txt"
        let destination = documentsURL(for: filename)

        let worker = Task.detached(priority: .userInitiated) {
            try Task.checkCancellation()
            let metadataStart = ProcessInfo.processInfo.systemUptime
            let metadata = try SourcePerfTrace.span(
                "txt.import.metadata",
                "bytes=\((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)"
            ) {
                try TXTMetadataProbe.probe(
                    url: url,
                    fallbackTitle: fallbackTitle
                )
            }
            AppLogger.info(
                "[ImportTrace][BookStore.importTxt] stage=metadataProbe "
                    + "elapsedMs=\(String(format: "%.1f", (ProcessInfo.processInfo.systemUptime - metadataStart) * 1_000))"
            )

            try Task.checkCancellation()
            let persistenceStart = ProcessInfo.processInfo.systemUptime
            try SourcePerfTrace.span(
                "txt.import.persist",
                "bytes=\((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)"
            ) {
                try TXTFilePersistence.persistOriginal(
                    source: url,
                    destination: destination
                )
            }
            AppLogger.info(
                "[ImportTrace][BookStore.importTxt] stage=filePersistence "
                    + "elapsedMs=\(String(format: "%.1f", (ProcessInfo.processInfo.systemUptime - persistenceStart) * 1_000))"
            )
            try Task.checkCancellation()
            return metadata
        }

        let metadata: TXTBookMetadata
        do {
            metadata = try await withTaskCancellationHandler {
                try await worker.value
            } onCancel: {
                worker.cancel()
            }
        } catch {
            if FileManager.default.fileExists(atPath: destination.path) {
                do {
                    try FileManager.default.removeItem(at: destination)
                } catch let cleanupError {
                    AppLogger.error(
                        "Failed to clean cancelled TXT import: \(cleanupError.localizedDescription)"
                    )
                }
            }
            throw error
        }

        var book = ReadingBook(
            title: title ?? metadata.title,
            author: author ?? metadata.author ?? "未知作者",
            source: "local",
            contentFilename: filename
        )
        book.contentPipelineKind = .txt
        let importedBook = book

        do {
            try Task.checkCancellation()
            // The header's 文案 and 标签, beside the copy before it joins the shelf, so the
            // metadata filler (set off by the shelf change) reads them and asks only for the rest.
            if let header = ImportedMetadataCapture.txt(copy: importedBook, metadata: metadata) {
                importedMetadata.write(header)
            }
            records.insert(importedBook, at: 0)
            saveMeta()
        } catch {
            if FileManager.default.fileExists(atPath: destination.path) {
                do {
                    try FileManager.default.removeItem(at: destination)
                } catch let cleanupError {
                    AppLogger.error(
                        "Failed to clean uncommitted TXT import: \(cleanupError.localizedDescription)"
                    )
                }
            }
            throw error
        }
        return importedBook
    }

    @discardableResult
    nonisolated func importLocalManga(
        url: URL,
        title: String? = nil,
        author: String? = nil
    ) async throws -> ReadingBook {
        let info = try await LocalMangaArchive.inspect(url: url)
        let uuid = UUID().uuidString
        let ext = url.pathExtension.lowercased() == "zip" ? "zip" : "cbz"
        let filename = "\(uuid).\(ext)"
        let destURL = documentsURL(for: filename)
        var coverFilename: String?

        func cleanupImportedFiles() {
            try? FileManager.default.removeItem(at: destURL)
            if let coverFilename {
                try? FileManager.default.removeItem(at: StorageLocations.coverFile(coverFilename))
            }
        }

        do {
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try BookFileProtection.copy(from: url, to: destURL)

            let resolvedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? title!.trimmingCharacters(in: .whitespacesAndNewlines)
                : info.title
            let resolvedAuthor = author?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? author!.trimmingCharacters(in: .whitespacesAndNewlines)
                : info.author

            if let cover = await LocalMangaArchive.coverImageData(from: destURL),
               PlatformImage(data: cover.data) != nil {
                let coverExt = cover.fileExtension.isEmpty ? "jpg" : cover.fileExtension
                let candidate = "\(uuid)_cover.\(coverExt)"
                try cover.data.write(to: StorageLocations.coverFile(candidate))
                coverFilename = candidate
            }

            var imported = ReadingBook(
                title: resolvedTitle,
                author: resolvedAuthor,
                source: "local_manga",
                contentFilename: filename
            )
            imported.contentPipelineKind = .manga
            imported.onlineChapters = [
                OnlineChapterRef(index: 0, title: info.chapterTitle, url: filename)
            ]
            imported.coverImagePath = coverFilename
            // Pages are read straight from the archive copied above; nothing is extracted.

            let importedBook = imported
            await MainActor.run {
                self.records.insert(importedBook, at: 0)
                self.saveMeta()
            }
            return importedBook
        } catch {
            cleanupImportedFiles()
            throw error
        }
    }

    /// Import a PDF as a `.fixedPage` book: the file stays in Documents, the whole
    /// document is one chapter (so page numbers stay absolute), and the PDF's own
    /// bookmarks become the reader's table of contents.
    @discardableResult
    nonisolated func importLocalPDF(
        url: URL,
        title: String? = nil,
        author: String? = nil
    ) async throws -> ReadingBook {
        try Task.checkCancellation()
        let info = try LocalPDFArchive.inspect(url: url)
        let uuid = UUID().uuidString
        let filename = "\(uuid).pdf"
        let destURL = documentsURL(for: filename)
        var coverFilename: String?

        func cleanupImportedFiles() {
            try? FileManager.default.removeItem(at: destURL)
            if let coverFilename {
                try? FileManager.default.removeItem(at: StorageLocations.coverFile(coverFilename))
            }
        }

        do {
            if FileManager.default.fileExists(atPath: destURL.path) {
                try FileManager.default.removeItem(at: destURL)
            }
            try BookFileProtection.copy(from: url, to: destURL)

            let resolvedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? title!.trimmingCharacters(in: .whitespacesAndNewlines)
                : info.title
            let resolvedAuthor = author?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? author!.trimmingCharacters(in: .whitespacesAndNewlines)
                : info.author

            if let coverData = LocalPDFArchive.coverImageData(from: destURL) {
                let candidate = "\(uuid)_cover.jpg"
                try coverData.write(to: StorageLocations.coverFile(candidate))
                coverFilename = candidate
            }

            var imported = ReadingBook(
                title: resolvedTitle,
                author: resolvedAuthor,
                source: "local_pdf",
                contentFilename: filename
            )
            imported.contentPipelineKind = .fixedPage
            imported.onlineChapters = [
                LocalPDFArchive.chapterRef(
                    for: info,
                    filename: filename,
                    bookTitle: resolvedTitle
                )
            ]
            imported.coverImagePath = coverFilename

            let importedBook = imported
            try await MainActor.run {
                try Task.checkCancellation()
                self.records.insert(importedBook, at: 0)
                self.saveMeta()
            }
            return importedBook
        } catch {
            cleanupImportedFiles()
            throw error
        }
    }

    @discardableResult
    nonisolated func importLocalAudiobook(
        url: URL,
        title: String? = nil,
        author: String? = nil
    ) async throws -> ReadingBook {
        let info = try await LocalAudiobookArchive.inspect(url: url)
        let uuid = UUID().uuidString
        let contentFilename = info.isArchive
            ? "local_audio/\(uuid)"
            : "\(uuid).\(url.pathExtension.lowercased())"
        let contentURL = documentsURL(for: contentFilename)
        var coverFilename: String?

        func cleanupImportedFiles() {
            try? FileManager.default.removeItem(at: contentURL)
            if let coverFilename {
                try? FileManager.default.removeItem(at: StorageLocations.coverFile(coverFilename))
            }
        }

        do {
            let resolvedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? title!.trimmingCharacters(in: .whitespacesAndNewlines)
                : info.title
            let resolvedAuthor = author?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? author!.trimmingCharacters(in: .whitespacesAndNewlines)
                : info.author

            let chapters: [OnlineChapterRef]
            if info.isArchive {
                let extracted = try await LocalAudiobookArchive.extractAudioEntries(from: url, to: contentURL)
                chapters = extracted.enumerated().map { index, chapter in
                    OnlineChapterRef(
                        index: index,
                        title: chapter.title,
                        url: "local_audio/\(uuid)/\(chapter.filename)"
                    )
                }
            } else {
                if FileManager.default.fileExists(atPath: contentURL.path) {
                    try FileManager.default.removeItem(at: contentURL)
                }
                try BookFileProtection.copy(from: url, to: contentURL)
                chapters = info.chapterSeeds.enumerated().map { index, seed in
                    OnlineChapterRef(
                        index: index,
                        title: seed.title,
                        url: contentFilename,
                        audioStartSeconds: seed.audioStartSeconds,
                        audioDurationSeconds: seed.audioDurationSeconds
                    )
                }
            }

            if let data = info.coverImageData,
               let image = PlatformImage(data: data),
               let jpeg = image.jpegData(compressionQuality: 0.88) {
                let candidate = "\(uuid)_cover.jpg"
                try jpeg.write(to: StorageLocations.coverFile(candidate))
                coverFilename = candidate
            }

            var imported = ReadingBook(
                title: resolvedTitle,
                author: resolvedAuthor,
                source: "local_audio",
                contentFilename: contentFilename
            )
            imported.contentPipelineKind = .audio
            imported.onlineChapters = chapters
            imported.coverImagePath = coverFilename

            let importedBook = imported
            await MainActor.run {
                self.records.insert(importedBook, at: 0)
                self.saveMeta()
            }
            return importedBook
        } catch {
            cleanupImportedFiles()
            throw error
        }
    }

    /// TXT copies imported before `TXTMetadataProbe` read the header's credit line, 文案 and
    /// 标签 (2026-10-17) have their file's header read again, once: an author is written only
    /// over the 未知作者 placeholder (one the reader typed stays), and 文案／标签 go beside the
    /// copy as an import's do. A copy still 未知作者 is read at every launch (its first 128 KB).
    /// The main actor only hands over the shelf (a copy-on-write copy) and, when a header
    /// named an author, writes it back; the filtering, the files and the sidecars stay off
    /// it (a 5000-book shelf's filter costs ~5 ms, too much for launch).
    nonisolated func rereadTXTHeaders() async {
        let placeholder = "未知作者"
        let done = Set(UserDefaults.standard.stringArray(forKey: Self.txtHeadersReadKey) ?? [])
        let shelf = await MainActor.run { records }
        let candidates = shelf.filter {
            $0.source == "local" && $0.resolvedPipelineKind == .txt
                && ($0.author == placeholder || !done.contains($0.id.uuidString))
        }.map { (book: $0, url: documentsURL(for: $0.contentFilename)) }
        guard !candidates.isEmpty else { return }
        let read = await Task.detached(priority: .utility) { () -> [UUID: TXTBookMetadata] in
            var found: [UUID: TXTBookMetadata] = [:]
            for candidate in candidates {
                do {
                    found[candidate.book.id] = try TXTMetadataProbe.probe(url: candidate.url, fallbackTitle: candidate.book.title)
                } catch {
                    AppLogger.error("TXT header could not be read again", context: [
                        "book": candidate.book.id.uuidString, "error": "\(error)",
                    ], level: .warning)
                }
            }
            return found
        }.value
        let authors = read.compactMapValues(\.author)
        // Written against the shelf as it is now, not the copy read before the files were.
        let named = authors.isEmpty ? 0 : await MainActor.run { () -> Int in
            var updated = records
            var named = 0
            for index in updated.indices {
                guard updated[index].author == placeholder, let author = authors[updated[index].id] else { continue }
                updated[index].author = author
                named += 1
            }
            if named > 0 {
                records = updated
                saveMeta()
            }
            return named
        }
        for candidate in candidates where !done.contains(candidate.book.id.uuidString) {
            guard let header = read[candidate.book.id] else { continue }
            var book = candidate.book
            if book.author == placeholder, let author = header.author { book.author = author }
            guard let captured = ImportedMetadataCapture.txt(copy: book, metadata: header) else { continue }
            // Only what the sidecar has none of: a value filled or typed since stays.
            let existing = Set(importedMetadata.read(copyID: book.id)?.values.map(\.field) ?? [])
            let fresh = captured.values.filter { !existing.contains($0.field) }
            if !fresh.isEmpty {
                importedMetadata.write(ImportedMetadata(copyID: captured.copyID, sourceItem: captured.sourceItem,
                                                        identifiers: [], values: fresh))
            }
        }
        UserDefaults.standard.set(Array(done.union(read.keys.map(\.uuidString))), forKey: Self.txtHeadersReadKey)
        AppLogger.info("TXT headers read again: \(read.count) book(s), \(named) named their author")
    }

    nonisolated func content(for book: ReadingBook) -> String {
        let url = documentsURL(for: book.contentFilename)
        if book.resolvedPipelineKind == .txt {
            return (try? TXTFileReader.readTextFile(url: url)) ?? ""
        }
        return (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    @discardableResult
    func importMarkdown(
        url: URL,
        title: String? = nil,
        author: String = "未知作者"
    ) async throws -> ReadingBook {
        let bookTitle = title ?? url.deletingPathExtension().lastPathComponent
        let ext = normalizedMarkdownExtension(url.pathExtension.lowercased())
        return try await importLocalTextFile(
            url: url,
            title: bookTitle,
            author: author,
            fileExtension: ext
        )
    }

    private func importLocalTextFile(
        url: URL,
        title: String,
        author: String,
        fileExtension: String
    ) async throws -> ReadingBook {
        let filename = "\(UUID().uuidString).\(fileExtension)"
        let destURL = documentsURL(for: filename)
        try await Self.persistOriginalOffMain(source: url, destination: destURL)

        var book = ReadingBook(title: title, author: author, source: "local", contentFilename: filename)
        book.contentPipelineKind = .txt
        records.insert(book, at: 0)
        saveMeta()
        return book
    }

    /// The copy of a text book into the library, off the main actor: a file a provider has
    /// not downloaded blocks its reader until the download ends, which on the main thread
    /// is the scene-update watchdog (Crashlytics e592cad9).
    @concurrent
    private nonisolated static func persistOriginalOffMain(source: URL, destination: URL) async throws {
        try TXTFilePersistence.persistOriginal(source: source, destination: destination)
    }

    private func normalizedMarkdownExtension(_ ext: String) -> String {
        switch ext {
        case "markdown":
            return "markdown"
        default:
            return "md"
        }
    }
}
