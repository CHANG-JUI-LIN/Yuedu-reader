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

// The shelf as sync sends and receives it.
extension BookStore {
    /// Immutable input and encoded output share the same local revision. The worker
    /// never reads the store or writes files, so a late result cannot overwrite a
    /// newer progress save, import, deletion, or another sync application.
    struct SyncSnapshot {
        fileprivate let records: [ReadingBook]
        fileprivate let revision: UInt64
    }

    struct EncodedSyncSnapshot {
        fileprivate let snapshot: SyncSnapshot
        fileprivate let shelfData: Data
        fileprivate let readingData: Data
    }

    nonisolated private static let syncEncodingQueue = DispatchQueue(
        label: "com.yuedu.library.sync-metadata", qos: .utility
    )

    @MainActor
    func snapshotForSync(_ syncedRecords: [ReadingBook], expectedMutationRevision: UInt64? = nil) -> SyncSnapshot? {
        if let expectedMutationRevision, expectedMutationRevision != mutationRevision { return nil }
        // The table of contents is this device's own: `chapterStore` keeps it, and the
        // record's summary is derived from it. A synced copy carries none, except one a build
        // before the store uploaded — an older list, taken only by a device that has none.
        let localRecords = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // A version whose shelf book the merge no longer has — deleted on a build from before
        // versions synced, which leaves them behind — is a shelf book again: nothing would list
        // it otherwise.
        let shelfIDs = Set(syncedRecords.filter { $0.versionOf == nil }.map(\.id))
        let shelf = syncedRecords.map { book in
            // What each device keeps for itself stays this device's: a merged copy carries none,
            // or, from a build before 2026-11-05, the other device's (`withDeviceLocalState`). A
            // book new here takes what arrived, which from a current build is that state reset.
            var merged = book.withoutTableOfContents()
            if let local = localRecords[book.id] {
                merged = merged.withDeviceLocalState(of: local).keepingBookmarkStamps(of: local)
            }
            if let shelfID = merged.versionOf, !shelfIDs.contains(shelfID) { merged.versionOf = nil }
            merged.isInBookshelf = merged.versionOf == nil
            // A module's book whose record came back from a build before `module` existed:
            // that build kept every field it knew and dropped this one, and without it the
            // book reads as a browser import. Only an online book with no source of its own
            // takes it back, as nothing else could have been that book. Delete once no build
            // from before module ecosystem M5b (2026-10) syncs.
            if merged.module == nil, merged.isOnline, merged.bookSourceId == nil,
               let local = localRecords[book.id]?.module {
                merged.module = local
            }
            // A video whose record came back from a build before `.video` existed: that build
            // decodes the unknown kind by inference (online → `.html`) and, once the book changes
            // there, uploads it so. A type-4 source's book is a video on every build that knows
            // the kind, so only that pair is taken back. Delete once no build from before video
            // sources (2026-11) syncs.
            if merged.isOnline, merged.contentPipelineKind == .html,
               let sourceID = merged.bookSourceId,
               BookSourceStore.shared.source(id: sourceID)?.bookSourceType == 4 {
                merged.contentPipelineKind = .video
            }
            if let incoming = book.onlineChapters, !incoming.isEmpty, !chapterStore.hasList(for: book.id) {
                merged.onlineChapters = incoming
                merged.applyChapterSummary(from: incoming)
            } else {
                merged.totalChapterNum = localRecords[book.id]?.totalChapterNum
                merged.latestChapterTitle = localRecords[book.id]?.latestChapterTitle
            }
            return merged
        }.sorted { lhs, rhs in
            (lhs.lastOpenedDate ?? lhs.addedDate) > (rhs.lastOpenedDate ?? rhs.addedDate)
        }
        // The copies only read stay as they are; a version is the merge's like a shelf book, so
        // one deleted on another device goes here too.
        let ids = Set(shelf.map(\.id))
        return SyncSnapshot(records: shelf + records.filter { !$0.isInBookshelf && $0.versionOf == nil && !ids.contains($0.id) },
                            revision: mutationRevision)
    }

    nonisolated static func encodeSyncSnapshot(_ snapshot: SyncSnapshot) async throws -> EncodedSyncSnapshot {
        try await withCheckedThrowingContinuation { continuation in
            syncEncodingQueue.async {
                dispatchPrecondition(condition: .notOnQueue(.main))
                do {
                    let result = try SourcePerfTrace.span("sync.encode.books", "count=\(snapshot.records.count) main=false") {
                        try encodeSyncSnapshotData(snapshot)
                    }
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    nonisolated private static func encodeSyncSnapshotData(_ snapshot: SyncSnapshot) throws -> EncodedSyncSnapshot {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try EncodedSyncSnapshot(snapshot: snapshot,
            shelfData: encoder.encode(snapshot.records.filter(\.isInBookshelf)),
            readingData: encoder.encode(snapshot.records.filter { !$0.isInBookshelf }))
    }

    /// Applies a merge encoded off the main thread and queues its write without waiting for
    /// it. Waiting put the main thread behind every write already queued — the scene's own
    /// flush is queued on the same trip — with the changed tables of contents flushed first:
    /// in the field `library.chapters.write 178ms bytes=20183991 main=true` inside
    /// `sync.apply.books`, during the iCloud sync a trip to the background starts (3.0.0
    /// (129), iPhone 11), while the 10 s scene-update watchdog was counting. Readers of the
    /// files wait for the queue (`queuedWritesLanded`, a store opening them).
    @discardableResult
    @MainActor
    func applySyncSnapshot(_ prepared: EncodedSyncSnapshot) -> Bool {
        applySyncSnapshot(prepared, inBackground: true)
    }

    @MainActor
    private func applySyncSnapshot(_ prepared: EncodedSyncSnapshot, inBackground: Bool) -> Bool {
        guard prepared.snapshot.revision == mutationRevision else { return false }
        replaceRecords(prepared.snapshot.records)
        cancelPendingMetadataSave()
        let bookIDs = Set(records.map(\.id))
        if recordsLoadedCompletely {
            chapterStore.removeChapters(notIn: bookIDs)
            importedMetadata.remove(notIn: bookIDs)
            // Outside this guard it dropped the settings of every book only read whenever the
            // reading records had not loaded (feedback #74).
            readerSettings.removeSettings(notIn: bookIDs)
        }
        persistMetadata(prepared.shelfData, readingData: prepared.readingData, inBackground: inBackground)
        return true
    }

    /// Books added on devices still on a build from before the iCloud sync split
    /// (2026-10-05), taken onto the shelf under the id they carry, so a book is one book
    /// when those devices update. Only ids with no record here: a book this device holds,
    /// on the shelf or only read, stays as it is.
    ///
    /// - Returns: how many were taken.
    @discardableResult
    @MainActor
    func adoptBooksAddedByOlderBuilds(_ books: [ReadingBook]) -> Int {
        var known = recordIDs
        let adopted = books.compactMap { book -> ReadingBook? in
            guard known.insert(book.id).inserted else { return nil }
            var shelved = book
            shelved.isInBookshelf = true
            return shelved
        }
        guard !adopted.isEmpty else { return 0 }
        records = adopted + records
        saveMeta()
        return adopted.count
    }

    /// The books only read here, which no merge carries, follow a source that a sync kept under
    /// another id; the merged ones do in the merge (`ReadingBook.underCurrentSourceID`).
    @MainActor
    func moveUnsyncedBooksToCurrentSources(in sources: BookSourceStore = .shared) {
        var moved = records
        var count = 0
        for index in moved.indices where !moved[index].isInBookshelf && moved[index].versionOf == nil {
            let book = moved[index].underCurrentSourceID(in: sources)
            guard book.bookSourceId != moved[index].bookSourceId else { continue }
            moved[index] = book
            count += 1
        }
        guard count > 0 else { return }
        records = moved
        saveMeta()
        AppLogger.sync("⟐ books only read, moved to their source's id: \(count)", level: .notice)
    }

    /// Writes on the calling (main) thread, behind every write already queued, so the files
    /// hold the merge when it returns. Only tests seed shelves with it: both cloud syncs use
    /// snapshot → worker encoding → revision-checked application (`applySyncSnapshot`).
    @discardableResult
    @MainActor
    func replaceBooksFromSync(_ syncedBooks: [ReadingBook], expectedMutationRevision: UInt64? = nil) -> Bool {
        guard let snapshot = snapshotForSync(syncedBooks, expectedMutationRevision: expectedMutationRevision),
              let prepared = try? Self.encodeSyncSnapshotData(snapshot) else { return false }
        return applySyncSnapshot(prepared, inBackground: false)
    }
}

extension ReadingBook {
    /// This book under the id its source has now (`BookSourceStore.currentID(for:)`).
    func underCurrentSourceID(in sources: BookSourceStore) -> ReadingBook {
        guard let sourceID = bookSourceId else { return self }
        let currentID = sources.currentID(for: sourceID)
        guard currentID != sourceID else { return self }
        var copy = self
        copy.bookSourceId = currentID
        return copy
    }
}
