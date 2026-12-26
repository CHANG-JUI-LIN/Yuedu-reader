import Foundation

/// What the bar's menu and the audiobook player's ••• do to the book playing — one path for
/// both. Presenting what they open is each host's own.
@MainActor
enum NowPlayingBookActions {
    /// A shelf book's link, or its file for a local one: what 分享 hands on.
    static func shareURL(for book: ReadingBook, store: BookStore) -> URL? {
        if let file = store.shareableFileURL(for: book) { return file }
        guard let url = URL(string: book.bookInfoURL ?? book.source),
              let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https"
        else { return nil }
        return url
    }

    /// 作品詳情 of a shelf book, frozen at the navigation boundary: the page never re-resolves
    /// it from what is playing.
    static func workDetailRoute(for record: ReadingBook, store: BookStore) -> WorkDetailRoute? {
        guard let route = ShelfProvider(store: store).items([record]).first.flatMap(WorkDetailRoute.init) else {
            AppLogger.info("⟐ now playing workDetail no route bookID=\(record.id)")
            return nil
        }
        return route
    }

    /// 標記為已讀完. Paused first: a place saved while it plays would write the progress back.
    static func markFinished(bookId: UUID, store: BookStore) {
        NowPlayingHub.shared.pause()
        store.markFinished(bookId: bookId)
    }

    /// 移除書架: what plays stops with the book. `close` takes the page acting on it away
    /// before the book goes.
    static func removeFromShelf(bookId: UUID, store: BookStore, closing close: () -> Void = {}) {
        let record = store.readingBook(id: bookId)
        NowPlayingHub.shared.stop()
        close()
        if let record {
            SourceCallBackService.notify(.delBookShelf, book: record)
        }
        store.delete(bookId: bookId)
    }

    /// 加入書架 for the audiobook playing without being shelved. The shelf book it became, or
    /// nil when it did not — said in a toast either way.
    static func addPlayingAudiobookToShelf(store: BookStore, dependencies: AppDependencies) async -> UUID? {
        let player = AudiobookPlayer.shared
        do {
            try await player.addPlayingBookToShelf(dependencies: dependencies)
            guard let id = player.bookId, store.shelfRecord(id: id) != nil else { return nil }
            BookSourceFormLoginView.presentToastAlert(message: localized("已加入書架"))
            return id
        } catch {
            AppLogger.error("now playing add to shelf failed", error: error)
            BookSourceFormLoginView.presentToastAlert(message: error.localizedDescription)
            return nil
        }
    }

    /// legado's startRead and endRead for the audiobook playing, as its `AudioPlayActivity`
    /// sends them when the player screen comes and goes: here as the player opens out of the
    /// root's bar and folds back into it.
    static func notifyPlayerScreen(_ event: SourceCallBackEvent, store: BookStore) {
        let player = AudiobookPlayer.shared
        guard let id = player.bookId, let book = store.readingBook(id: id) else { return }
        let chapter = player.chapters.indices.contains(player.chapterIndex)
            ? SourceCallBackService.chapterSnapshot(player.chapters[player.chapterIndex]) : nil
        SourceCallBackService.notify(event, book: book, chapter: chapter)
    }
}
