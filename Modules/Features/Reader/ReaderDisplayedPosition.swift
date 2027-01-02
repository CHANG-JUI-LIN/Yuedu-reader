import Foundation
import Observation

/// Resolves presentation from the active mode's position owner. Scroll commits
/// deliberately leave the paged engine's current page unchanged.
@MainActor
enum ReaderDisplayedPosition {
    static func resolve(
        engine: any PagedReaderEngine,
        currentPage: Int,
        isScrolling: Bool,
        sessionLocation: ReaderLocation?
    ) -> CoreTextReadingPosition {
        if isScrolling, let sessionLocation {
            return sessionLocation.coreTextPosition
        }
        let page = max(0, min(currentPage, engine.totalPages - 1))
        let position = engine.charOffset(forPage: page)
        return CoreTextReadingPosition(spineIndex: position.spineIndex, charOffset: position.charOffset)
    }

    /// Reader positions use UTF-16 offsets; snippets must preserve complete
    /// graphemes even when a stored offset lands inside a composed character.
    static func excerpt(in text: String, charOffset: Int, maxLength: Int = 30) -> String {
        let source = text as NSString
        guard charOffset >= 0, charOffset < source.length else { return "" }
        let start = source.rangeOfComposedCharacterSequence(at: charOffset).location
        return String(source.substring(from: start).prefix(maxLength))
    }
}

/// The chapter going by at the top of the page in scroll mode since the session last moved.
///
/// The session's position is the one saved, and it moves only when the text comes to rest. The
/// fixed 頁眉／頁腳 name this chapter meanwhile; everything else, a bookmark and the saved place
/// among them, stays on the session's. Only the bars read it, so a chapter passing redraws them
/// and not the reader.
@MainActor
@Observable
final class ReaderPassingChapter {
    private(set) var position: CoreTextReadingPosition?

    func show(_ position: CoreTextReadingPosition, session: CoreTextReadingPosition?) {
        replace(with: position == session ? nil : position)
    }

    /// The session moved: its position is what is on screen now.
    func clear() { replace(with: nil) }

    private func replace(with new: CoreTextReadingPosition?) {
        guard position != new else { return }
        position = new
    }
}
