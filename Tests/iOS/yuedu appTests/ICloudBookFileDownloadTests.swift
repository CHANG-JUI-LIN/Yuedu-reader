import CloudKit
import Foundation
import Testing
@testable import yuedu_app

/// The book files an iCloud sync brings: in which order, and what ends the run.
@Suite("iCloud book files")
struct ICloudBookFileDownloadTests {
    @Test("covers come before every book's file, each once")
    func coversComeFirst() {
        var first = ReadingBook(title: "一", author: "", contentFilename: "first.epub")
        first.coverImagePath = "first_cover.jpg"
        let bare = ReadingBook(title: "二", author: "", contentFilename: "bare.txt")
        var online = ReadingBook(title: "三", author: "", source: "https://example.com/book", contentFilename: "")
        online.isOnline = true
        online.coverImagePath = "online_cover.jpg"

        let names = ICloudSyncManager.bookFilePayloads([first, bare, online, online]).map(\.localURL.lastPathComponent)

        #expect(names == ["first_cover.jpg", "online_cover.jpg", "first.epub", "bare.txt"])
    }

    @Test("only CloudKit being out of reach ends the run")
    func oneFileDoesNotEndTheRun() {
        #expect(ICloudSyncManager.stopsFileDownloads(CKError(.networkUnavailable)))
        #expect(ICloudSyncManager.stopsFileDownloads(CancellationError()))
        #expect(!ICloudSyncManager.stopsFileDownloads(CKError(.assetFileNotFound)))
        #expect(!ICloudSyncManager.stopsFileDownloads(CocoaError(.fileReadNoSuchFile)))
    }
}
