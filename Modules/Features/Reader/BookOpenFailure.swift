import Foundation

/// Why the reader could not open a book, worded for the person reading it.
///
/// `ReaderView` keeps one of these from the moment a local EPUB fails to open until the
/// next load starts, and `BookOpenFailureView` shows it. The error itself goes to the log
/// where it was caught: Readium's reasons are written for developers, not for readers.
struct BookOpenFailure: Equatable {
    let message: String

    /// A TXT or Markdown file that could not be read, or a TXT whose chapter index could not
    /// be published without moving saved places (`TXTReaderIndexMigrationService`): every
    /// other failure of that pipeline is one of the index's.
    init(textFileError error: Error, indexesChapters: Bool) {
        let code = (error as? CocoaError)?.code
        if let unreadable = error as? TXTFileReaderError {
            message = unreadable.localizedDescription
        } else if !indexesChapters || code == .fileReadNoSuchFile || code == .fileNoSuchFile {
            // Markdown only reads its file; nothing else of it throws.
            message = localized("找不到這本書的檔案。")
        } else {
            message = localized("為避免閱讀進度或書籤錯移，尚未套用新目錄。原有位置資料已保留。請保留原始 TXT，並匯出診斷記錄以供檢查。")
        }
    }

    init(error: Error) {
        if let remote = error as? RemoteLibraryError {
            // Already written for readers, in every language.
            message = remote.localizedDescription
        } else if case .fileNotFound? = error as? PublicationSessionError {
            message = localized("找不到這本書的檔案。")
        } else {
            // Readium's reasons, such as an archive with no central directory, all come to
            // this for the reader.
            message = localized("檔案可能已損毀，或不是支援的 EPUB 格式。")
        }
    }
}
