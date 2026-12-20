import Foundation

/// Moves an online book's saved reading place from the legacy engine's offsets to the browser
/// engine's (PLAN 3-5c), once the browser engine has laid out the chapter it is in.
///
/// A place has no excerpt: it maps through `LegacyOnlineText` alone, to the next character both
/// texts have. The move is this device's way of reading the record, not reading: it is kept
/// beside the record (`ReadingPositionStore.convertSavedPosition(for:from:to:offsetSpace:)`),
/// so a book opened and closed unread sends nothing to the other devices, and the record is
/// stamped (`StoredPosition.offsetSpace`) only by a place the engine reader saves.
enum LegacyOnlinePosition {
    /// The place `position`, saved in the legacy string `legacy` rebuilds, is in the engine's
    /// text. A chapter's start and end stay so, and a place inside 整章翻譯 goes back to its
    /// paragraph in the book's own text.
    static func moved(_ position: CoreTextReadingPosition, legacy: LegacyOnlineText) -> CoreTextReadingPosition {
        guard let offset = needsText(position) else { return position.withoutTranslation }
        return CoreTextReadingPosition(spineIndex: position.spineIndex,
                                       charOffset: offset == 0 ? 0 : legacy.offset(forLegacy: offset))
    }

    /// The offset to map, nil for a place that moves without its chapter's text: a chapter's
    /// start (0, where a table-of-contents jump opens it) and its end (`chapterEnd`).
    static func needsText(_ position: CoreTextReadingPosition) -> Int? {
        let offset = position.charOffset
        guard offset > 0, offset != CoreTextReadingPosition.chapterEnd(position.spineIndex).charOffset else { return nil }
        return offset
    }

    /// Moves the saved place of an online book the browser engine reads, when the record is
    /// unstamped, before the reader restores it. `legacy` lays out the place's chapter and
    /// rebuilds its legacy string; nil when it cannot (the chapter failed to load, or the
    /// rebuilt string does not follow the engine's text, `LegacyOnlineText.Failure`): the place
    /// is then read as it is, and moves when the reader next opens the book.
    /// - Returns: whether the place the store reads changed, so the reader reads it again.
    @MainActor
    static func convertSavedPosition(
        bookId: String, positions: any ReadingPositionStore,
        legacy: @MainActor (_ spine: Int) async -> LegacyOnlineText?
    ) async -> Bool {
        guard let saved = positions.loadSync(for: bookId), positions.offsetSpace(for: bookId) == nil else { return false }
        let moved: CoreTextReadingPosition
        if needsText(saved) == nil {
            // A chapter's start or end reads the same in both texts; only a translation offset
            // is dropped, and a place without one needs no conversion at all.
            guard saved.translationOffset != nil else { return false }
            moved = saved.withoutTranslation
        } else {
            let start = SourcePerfTrace.now
            guard let text = await legacy(saved.spineIndex) else {
                AppLogger.render("LegacyOnlinePosition saved place left unconverted",
                                 context: ["bookId": bookId, "spine": saved.spineIndex])
                return false
            }
            moved = Self.moved(saved, legacy: text)
            SourcePerfTrace.record("reader.legacyOnline.position", "spine=\(saved.spineIndex)", since: start, thresholdMs: 0)
        }
        do {
            // False: a place saved meanwhile replaced the record, and is read as it is.
            guard try positions.convertSavedPosition(for: bookId, from: saved, to: moved,
                                                     offsetSpace: OffsetSpace.browserText) else { return false }
        } catch {
            AppLogger.render("LegacyOnlinePosition conversion not kept", context: ["bookId": bookId, "error": "\(error)"])
            return false
        }
        return moved != saved
    }
}

private extension CoreTextReadingPosition {
    var withoutTranslation: CoreTextReadingPosition {
        CoreTextReadingPosition(spineIndex: spineIndex, charOffset: charOffset)
    }
}
