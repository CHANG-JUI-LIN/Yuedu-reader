import SwiftUI

/// 書籍類型 on the shelf (feedback #190, #93): what kind of book it is, for the filter in the
/// shelf's ••• menu. Every book is exactly one: a comic, an audiobook or a video goes by its
/// kind wherever it came from; a book to read is 網路書籍 when a source serves it and 本地書籍
/// otherwise (an imported file, a PDF, a copy from OPDS or WebDAV). Derived from the book on
/// every read, so nothing is stored on the book and nothing syncs.
enum BookshelfCategory: String, CaseIterable, Identifiable, Sendable {
    case all
    case online
    case local
    case comic
    case audio
    case video

    /// The filter the shelf shows, kept across launches.
    static let storageKey = "bookshelfCategory"

    var id: String { rawValue }

    init(_ book: ReadingBook) {
        switch ContentKind(book.resolvedPipelineKind) {
        case .comic: self = .comic
        case .audio: self = .audio
        case .video: self = .video
        case .text: self = book.isOnline ? .online : .local
        }
    }

    func includes(_ book: ReadingBook) -> Bool {
        self == .all || Self(book) == self
    }

    var title: String {
        switch self {
        case .all: localized("全部類型")
        case .online: localized("網路書籍")
        case .local: localized("本地書籍")
        case .comic: localized("漫畫")
        case .audio: localized("有聲書")
        case .video: localized("影片")
        }
    }

    var systemImage: String {
        switch self {
        case .all: "books.vertical"
        case .online: "globe"
        case .local: "doc.text"
        case .comic: "photo.on.rectangle"
        case .audio: "headphones"
        case .video: "play.rectangle"
        }
    }

    /// The filters worth offering for `books`: 全部類型, then each kind at least one book is,
    /// plus `current` so the filter in use can always be turned back.
    static func offered(for books: [ReadingBook], current: BookshelfCategory) -> [BookshelfCategory] {
        let present = Set(books.map(Self.init))
        return allCases.filter { $0 == .all || $0 == current || present.contains($0) }
    }
}
