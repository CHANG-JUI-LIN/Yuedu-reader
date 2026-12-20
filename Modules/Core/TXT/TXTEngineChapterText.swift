import Foundation

/// A TXT chapter's text as the browser engine holds it (`TXTChapterHTML`), with no layout: its
/// heading's text, then each paragraph's, nothing between them. And the same with a line break
/// after the heading and after each paragraph (`lined`), the form `TXTLocationMigration` reads a
/// chapter in, as the legacy builder's string had them; with the offsets of one in the other.
///
/// What a re-split of the chapter index (`TXTReaderIndexMigrationService`) reads a place saved
/// in the engine's text by (`OffsetSpace.browserText`), as it reads one the legacy engine saved
/// by the legacy builder's string.
struct TXTEngineChapterText: Equatable {
    /// Which of two places one offset of the engine's text stands for, where nothing stands
    /// between them: a paragraph's end and the next one's start, the heading's end and the
    /// body's start.
    enum Side {
        /// What starts there: a reading position, a highlight's start.
        case start
        /// What ends there: a highlight's end.
        case end
    }

    /// The engine's text of the chapter.
    let text: String
    /// `text` with a line break after the heading, when there is one, and after each paragraph.
    let lined: String
    /// The UTF-16 length of the heading's text, which both begin with.
    let titleLength: Int
    /// Where the body starts in `lined`.
    let linedBodyStart: Int
    /// The UTF-16 length of each paragraph's text.
    let paragraphLengths: [Int]

    init(titleText: String, paragraphs: [[RenderableNode]]) {
        let texts = paragraphs.map { TXTChapterHTML.bodyText([$0]) }
        let heading = titleText.isEmpty ? "" : titleText + "\n"
        text = titleText + texts.joined()
        lined = heading + texts.map { $0 + "\n" }.joined()
        titleLength = (titleText as NSString).length
        linedBodyStart = (heading as NSString).length
        paragraphLengths = texts.map { ($0 as NSString).length }
    }

    /// Chapter `index` of `chapters` as the engine lays it out under `settings`, with `rules`.
    /// Nil for a chapter there is not.
    @MainActor
    static func chapter(_ index: Int, of chapters: TXTBookChapters, settings: ReaderRenderSettings,
                        rules: [ReplaceRule]) async throws -> TXTEngineChapterText? {
        guard let body = chapters.text(at: index, conversion: settings.textConversion, rules: rules) else { return nil }
        let title = try await TXTChapterHTML.title(chapters.title(at: index), settings: settings)
        return TXTEngineChapterText(titleText: try TXTChapterHTML.engineText(ofTitleHTML: title.html, settings: settings),
                                    paragraphs: TXTChapterHTML.paragraphs(of: body))
    }

    /// Where `offset` in `text` stands in `lined`. Where two places meet, `side` picks: the start
    /// of what follows, past the line breaks of empty paragraphs (a line that held only a note),
    /// or the end of what came before. A start past the last paragraph is the last one's end, and
    /// one at the body's start with no paragraph to start is the heading's end.
    func linedOffset(forEngineOffset offset: Int, side: Side) -> Int {
        if offset < titleLength { return offset }
        if offset == titleLength, side == .end || paragraphLengths.allSatisfy({ $0 == 0 }) { return offset }
        var engine = titleLength
        var lined = linedBodyStart
        var lastEnd = titleLength
        for length in paragraphLengths {
            if offset < engine + length { return lined + (offset - engine) }
            if offset == engine + length, side == .end { return lined + length }
            lastEnd = lined + length
            engine += length
            lined += length + 1
        }
        return lastEnd
    }

    /// Where `offset` in `lined` stands in `text`. A line break is the end of what it follows.
    func engineOffset(forLinedOffset offset: Int) -> Int {
        if offset <= titleLength { return offset }
        var engine = titleLength
        var lined = linedBodyStart
        for length in paragraphLengths {
            if offset <= lined + length { return engine + max(0, offset - lined) }
            engine += length
            lined += length + 1
        }
        return engine
    }
}
