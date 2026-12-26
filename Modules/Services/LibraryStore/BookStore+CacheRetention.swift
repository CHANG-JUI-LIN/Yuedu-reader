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

extension BookStore: CacheRetentionOwner {
    /// Kept: every book on the shelf with an offline download (done, running, paused, failed
    /// partway: the user asked for it), and every book open in a reader, shelf or not.
    func cacheRetention() -> CacheRetention? {
        guard recordsLoadedCompletely else { return nil }
        var kept = Set<UUID>()
        var lastOpened: [UUID: Date] = [:]
        for book in records {
            if let opened = book.lastOpenedDate { lastOpened[book.id] = opened }
            if book.isInBookshelf, book.offlineDownloadState != .none || book.offlineDownloadTask != nil {
                kept.insert(book.id)
            }
        }
        kept.formUnion(ReadingResourceUsage.shared.booksInUse)
        return CacheRetention(keptBooks: kept, lastOpened: lastOpened)
    }
}
