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

extension BookStore: SavedCoverOwner {
    /// Every cover a book shows or keeps for 重設封面 that is not its own download: an
    /// imported book's artwork came out of its file, and a remote-library copy's address
    /// needs its catalog's session. Nil until every record has loaded.
    func irreplaceableCoverFilenames() -> Set<String>? {
        guard recordsLoadedCompletely else { return nil }
        var kept = Set<String>()
        for book in records where !book.downloadsItsCover {
            for name in [book.coverImagePath, book.originalCoverImagePath] {
                if let name, !name.isEmpty { kept.insert(name) }
            }
        }
        return kept
    }

    func downloadedCoversRemoved() {
        Task { await restoreMissingCovers() }
    }
}
