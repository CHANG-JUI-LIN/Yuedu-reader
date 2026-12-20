import CryptoKit
import Foundation
import os

/// Which chapter index a saved TXT place was read through (FB-296). A reading position and a
/// bookmark are a chapter number and an offset into that chapter's rendering; they sync, and
/// the index they count in does not: each device builds its own from its own chapter rules
/// (`TXTTocRuleStore`, not synced) and parser version. So every place saved from here on
/// carries the stamp of its index, and a device reads a place as its own only when the stamp
/// is its index's, or when the place fits its index (`TXTReaderIndexMigrationService`).
///
/// The stamp is of the index itself, not of the rules that built it: two rule lists that split
/// a book the same way give the same places, and one list can split two builds' books apart.
enum TXTIndexIdentity {
    /// The stamp of `indexes` as cache version `version` renders them: v5/v6 render Aozora
    /// markup as text, v7 removes it, so the same chapters are other offsets.
    static func stamp(of indexes: [TXTMappedChapterIndex], version: Int) -> String {
        var hasher = SHA256()
        hasher.update(data: Data("v\(version)\n".utf8))
        for entry in indexes {
            // The title is rendered at the chapter's head: it is part of every offset.
            hasher.update(data: Data("\(entry.byteRange.lowerBound)\u{1F}\(entry.byteRange.upperBound)\u{1F}\(entry.title)\u{1E}".utf8))
        }
        return hasher.finalize().prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// The index each TXT's reader opened with in this process, and the saved places it keeps
/// apart: ones another device read through another index, which here would land on other
/// words. They stay as they were saved, are not restored, drawn or jumped to, and reach the
/// other devices unchanged. Filled by `TXTReaderIndexMigrationService` as a reader opens; a
/// book with no entry (not a TXT, or not opened yet) is neither stamped nor checked, as with
/// `ConvertedTextVersions`.
final class TXTIndexIdentities: Sendable {
    static let shared = TXTIndexIdentities()

    private struct Entry {
        var stamp: String
        var positionIsApart = false
        var apartBookmarks: Set<UUID> = []
        /// Stamped with another index and found to fit this one all the same, as they stood
        /// when looked at: the other device can move one and keep its id.
        var fittingBookmarks: [UUID: Bookmark] = [:]
    }

    private let entries = OSAllocatedUnfairLock<[String: Entry]>(initialState: [:])
    /// The index 作品詳情's 目錄 last listed for a book with no reader open: a chapter picked
    /// from that list counts in it, whether or not it is published yet.
    private let listed = OSAllocatedUnfairLock<[String: String]>(initialState: [:])

    func list(bookId: String, stamp: String) {
        listed.withLock { $0[bookId] = stamp }
    }

    /// The stamp for a chapter chosen outside the reader: the open reader's index, or the
    /// one the list it was picked from showed.
    func stampForChosenChapter(of bookId: String) -> String? {
        stamp(for: bookId) ?? listed.withLock { $0[bookId] }
    }

    /// The stamp for a place saved now.
    func stamp(for bookId: String) -> String? {
        entries.withLock { $0[bookId]?.stamp }
    }

    func open(bookId: String, stamp: String, positionIsApart: Bool = false, apartBookmarks: Set<UUID> = [],
              fittingBookmarks: [UUID: Bookmark] = [:]) {
        entries.withLock {
            $0[bookId] = Entry(stamp: stamp, positionIsApart: positionIsApart, apartBookmarks: apartBookmarks,
                               fittingBookmarks: fittingBookmarks)
        }
    }

    /// A bookmark found to fit this index (`fittingBookmarks`), moved by a conversion here into
    /// the browser engine's text (`LegacyBookmarks`): it fits as moved, and is no other device's
    /// move.
    func bookmarkWasConverted(from original: Bookmark, to converted: Bookmark, bookId: String) {
        entries.withLock {
            guard let fitted = $0[bookId]?.fittingBookmarks[original.id], fitted.txtIndex == original.txtIndex,
                  fitted.position == original.position, fitted.length == original.length else { return }
            $0[bookId]?.fittingBookmarks[original.id] = converted
        }
    }

    /// Before a reader decides again: until it has, the saved places are read as stored.
    func close(bookId: String) {
        entries.withLock { $0[bookId] = nil }
    }

    /// The saved position counts in another index: not restored, and replaced only by reading
    /// done here (`positionWasReplaced`).
    func positionIsApart(bookId: String) -> Bool {
        entries.withLock { $0[bookId]?.positionIsApart ?? false }
    }

    func positionWasReplaced(bookId: String) {
        entries.withLock { $0[bookId]?.positionIsApart = false }
    }

    /// A bookmark the open found apart, or one that arrived since (a sync merged it in while
    /// the reader stayed open) stamped with another index: nothing has checked that it fits.
    func isApart(_ bookmark: Bookmark, bookId: String) -> Bool {
        entries.withLock {
            guard let entry = $0[bookId] else { return false }
            if entry.apartBookmarks.contains(bookmark.id) { return true }
            guard let stamp = bookmark.txtIndex, stamp != entry.stamp else { return false }
            guard let fitted = entry.fittingBookmarks[bookmark.id] else { return true }
            return fitted.txtIndex != stamp || fitted.position != bookmark.position || fitted.length != bookmark.length
        }
    }
}
