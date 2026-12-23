import Foundation

/// Moves the bookmarks and highlights the legacy engine saved in a chapter to the browser
/// engine's offsets (PLAN 3-5b, 4-0c), once the chapter's browser layout exists.
///
/// A place the legacy engine saved counts its string, which `LegacyText` rebuilds from
/// the chapter as it is now and maps onto the engine's text. The excerpt tells how far the
/// string the place was saved in is from that one, and the place moves by as much before it
/// maps:
/// - none, where the excerpt reads there (a highlight's anywhere it fits inside it: a merged
///   one keeps its newest selection's);
/// - to the nearest place it reads, where it reads elsewhere: a setting that adds or drops the
///   legacy string's own characters (對話氣泡, the title's) changed since, or the chapter did;
/// - none, where it reads nowhere or is too short to tell.
///
/// 對話氣泡 turned on or off since is no shift: its breaks fall inside a highlight too, which its saved
/// length counts. A place whose excerpt reads, break for break, where it was saved only in the string
/// with the bubbles the other way (`LegacyText.otherBubbles`) was saved in that one, and is moved from
/// it (`savedString`).
///
/// One whose text the chapter does not hold now is not moved: it ends past the end of the
/// rebuilt string and its excerpt does not read there to its end (a paid chapter fetched again
/// without its login, only the preview left). It stays as it was saved, unstamped, and moves once the chapter
/// is whole again; nothing done on a page changes it until then (`ReadingBook.bookmarksOnPages`).
///
/// A moved bookmark takes the engine's text at its new place as its excerpt, as one made
/// there does, and the stamp `OffsetSpace.browserText`; one whose place does not change takes
/// only the stamp, so the chapter's legacy string is rebuilt for it once, not at every layout.
/// One whose excerpt does not read whole in the rebuilt string keeps it: what the reader marked,
/// and nothing else says it any more.
/// An older build drops the stamp when it writes the record again: the excerpt then still
/// reads at its place in the engine's text, and the bookmark stays. One whose new
/// place has nothing but white space after it (the chapter's end, a 段評 card the engine has no
/// character for) has only its stamp, and moves again once an older build drops it.
///
/// Where it goes wrong: a highlight made with 對話氣泡 the other way whose excerpt cannot say so, every
/// break of its text being past the excerpt's length limit and none before its start, or whose text
/// something else moved too, ends that many characters off, or, on to the chapter's end, stays as it
/// was saved until the bubbles are turned back; so may one made while the bubbles joined adjacent
/// utterances the other way (`mergesAdjacent`), whose string is not rebuilt. One whose excerpt is by
/// chance as many characters from its place as there are breaks before it is taken for one made with
/// the bubbles the other way: past the limit, where another setting moved it, it ends off by the
/// breaks inside it; merged, where another setting moved it or it is past the limit, it is off by the
/// breaks before it. A merged highlight, or one cut at the length
/// limit, made under settings that moved its text so little that the excerpt still falls inside
/// it, keeps its place, off by that much. A legacy page excerpt
/// that reads at its own offset in the engine's text by chance (repeated text) leaves its
/// bookmark unmoved. A merged highlight made on the engine, its excerpt not at its start, moves
/// again once an older build drops its stamp, as does one that kept an excerpt that reads nowhere.
enum LegacyBookmarks {
    /// The book's bookmarks with the legacy engine's in `spine` moved and stamped, or nil when
    /// the chapter holds none.
    /// `indexesReadText` says which this device can show (`Bookmark.indexesReadText`).
    static func moved(_ bookmarks: [Bookmark], spine: Int, legacy: LegacyText, engineText: String,
                      indexesReadText: (Bookmark) -> Bool) -> [Bookmark]? {
        let engine = engineText as NSString
        guard engine.length == legacy.engineLength else {
            AppLogger.render("LegacyBookmarks engine text is not the one the legacy text maps onto",
                             context: ["spine": spine, "engine": engine.length, "mapped": legacy.engineLength])
            return nil
        }
        guard engine.length > 0 else { return nil }
        let texts = Texts(legacy, engine: engine)
        lazy var otherTexts = legacy.otherBubbles.first.map { Texts($0, engine: engine) }
        var changed = false
        let result = bookmarks.map { bookmark -> Bookmark in
            guard bookmark.position.spineIndex == spine, bookmark.offsetSpace == nil, indexesReadText(bookmark)
            else { return bookmark }
            let excerpt = bookmark.excerpt as NSString
            let savedIn = savedString(of: bookmark, excerpt: excerpt, current: texts, otherBubbles: { otherTexts })
            switch outcome(of: bookmark, excerpt: excerpt, texts: savedIn) {
            case .moved(let moved):
                changed = true
                return moved
            case .stays:
                changed = true
                var stamped = bookmark
                stamped.offsetSpace = OffsetSpace.browserText
                return stamped
            case .notInChapter:
                AppLogger.render("LegacyBookmarks text not in the chapter now; left as saved",
                                 context: ["spine": spine, "offset": bookmark.position.charOffset, "length": bookmark.length,
                                           "legacy": savedIn.legacy.length])
                return bookmark
            }
        }
        return changed ? result : nil
    }

    /// A string the bookmark may have been saved in, and the engine's text it maps onto.
    private struct Texts {
        let map: LegacyText
        let legacy: NSString
        let legacyVisible: VisibleText
        let engine: NSString

        init(_ map: LegacyText, engine: NSString) {
            self.map = map
            legacy = map.text as NSString
            legacyVisible = VisibleText(legacy)
            self.engine = engine
        }
    }

    private enum Outcome {
        case moved(Bookmark)
        /// Its place reads the same in the engine's text: only the stamp is new.
        case stays
        /// The chapter as it is now does not hold its text.
        case notInChapter
    }

    /// The fewest visible characters an excerpt needs to say where its text went.
    private static let evidence = 8
    /// How much of an excerpt is read: enough to tell one place from another.
    private static let readLength = 48

    /// The string the bookmark was saved in: the one with the bubbles the other way where its excerpt,
    /// long enough to tell, reads at its very place there, white space for white space, and not in
    /// `current`; else `current`. A merged highlight's excerpt, its newest selection, reads further on
    /// inside it, and a selection's past the white space it began with. Only so far for one past the
    /// length limit: anywhere inside it, another setting moved it, or the other string's breaks did,
    /// and there is room for either. An excerpt longer than its highlight is the page's opening, kept
    /// for selected white space (`shift`): where it reads says nothing of the highlight.
    private static func savedString(of bookmark: Bookmark, excerpt: NSString, current: Texts,
                                    otherBubbles: () -> Texts?) -> Texts {
        let saved = bookmark.position.charOffset
        guard saved >= 0, bookmark.length == 0 || excerpt.length <= bookmark.length,
              VisibleText.key(of: excerpt, length: evidence).count == evidence else { return current }
        if saved < current.legacy.length {
            var room = min(max(0, bookmark.length - excerpt.length), current.legacy.length - saved)
            if bookmark.excerpt.count >= Bookmark.highlightExcerptLength {
                room = VisibleText.invisibleRun(in: current.legacy, from: saved, backwards: false, limit: room)
            }
            if (saved...saved + room).contains(where: { reads(excerpt, in: current.legacy, at: $0) }) { return current }
        }
        guard let other = otherBubbles(), reads(excerpt, in: other.legacy, at: saved) else { return current }
        return other
    }

    private static func outcome(of bookmark: Bookmark, excerpt: NSString, texts: Texts) -> Outcome {
        let legacy = texts.map
        let saved = bookmark.position.charOffset
        let length = bookmark.length
        // A chapter's end (`chapterEnd`) reads the same in both texts, as in `LegacyPosition`.
        guard saved >= 0, saved != CoreTextReadingPosition.chapterEnd(bookmark.position.spineIndex).charOffset
        else { return .stays }
        if isEnginePlace(bookmark, excerpt: excerpt, in: texts.engine) {
            // An older build wrote the record again without its stamp.
            return .stays
        }
        let found = shift(of: bookmark, excerpt: excerpt, texts: texts)
        // `shift` finds the excerpt by its opening. The chapter may hold that and not the rest (a
        // preview that ends inside the highlight).
        let readsWhole = found.occurrence.map { texts.legacyVisible.end(of: excerpt, at: $0) != nil } ?? found.reads
        let saysItsEnd = found.occurrence.map { spans(excerpt, length: length, at: $0, texts: texts) } ?? false
        let (foundEnd, overflow) = (saved + found.shift).addingReportingOverflow(length)
        if !saysItsEnd, overflow || foundEnd > texts.legacy.length { return .notInChapter }
        var start = max(0, saved + found.shift)
        var end = start + length
        if length > 0, let index = found.occurrence {
            (start, end) = highlight(from: start, excerpt: excerpt, length: length, at: index, texts: texts) ?? (start, end)
        }
        let mapped = start == 0 ? 0 : legacy.offset(forLegacy: start)
        let location: Int
        let newLength: Int
        if length > 0 {
            location = min(mapped, legacy.engineLength - 1)
            newLength = max(1, min(legacy.endOffset(forLegacy: max(end, start + 1)), legacy.engineLength) - location)
        } else {
            location = mapped
            newLength = 0
        }
        guard location != saved || newLength != length || bookmark.position.translationOffset != nil else { return .stays }
        let text: String
        if !readsWhole {
            text = bookmark.excerpt
        } else if length > 0 {
            text = String(texts.engine.substring(with: NSRange(location: location, length: newLength))
                .prefix(Bookmark.highlightExcerptLength))
        } else {
            text = String(texts.engine.substring(from: location).prefix(Bookmark.pageExcerptLength))
        }
        // `CoreTextReadingPosition(spineIndex:charOffset:)` has no translation: a place the legacy
        // engine saved inside one goes back to its paragraph in the book's own text.
        return .moved(Bookmark(
            chapterIndex: bookmark.chapterIndex, chapterTitle: bookmark.chapterTitle,
            position: CoreTextReadingPosition(spineIndex: bookmark.position.spineIndex, charOffset: location),
            length: newLength, kind: bookmark.kind, note: bookmark.note, excerpt: text,
            id: bookmark.id, date: bookmark.date,
            annotationStyle: bookmark.annotationStyle, annotationColor: bookmark.annotationColor,
            textVersion: bookmark.textVersion, txtIndex: bookmark.txtIndex, offsetSpace: OffsetSpace.browserText
        ))
    }

    /// Whether the excerpt, reading whole at the visible character `index`, is all of a highlight of
    /// `length` but the white space around it. One cut at its length limit, or a merged highlight's
    /// newest selection, is not: the text past it may be missing from the chapter.
    private static func spans(_ excerpt: NSString, length: Int, at index: Int, texts: Texts) -> Bool {
        let visible = texts.legacyVisible
        guard let end = visible.end(of: excerpt, at: index) else { return false }
        let extra = length - excerpt.length
        guard extra > 0 else { return true }
        let first = visible.offsets[index] - VisibleText.leadingInvisible(in: excerpt)
        return extra <= VisibleText.invisibleRun(in: texts.legacy, from: first, backwards: true, limit: extra)
            + VisibleText.invisibleRun(in: texts.legacy, from: end, backwards: false, limit: extra)
    }

    /// The range of the rebuilt string a highlight takes, its excerpt reading at the visible
    /// character `index`, from `start`, where its place moved by the shift; nil where the excerpt
    /// does not read there in full. A setting changed since adds or drops the legacy string's own
    /// characters inside a highlight too (對話氣泡's breaks), which its saved length counts, so
    /// it ends no earlier than the excerpt does. Where it holds visible characters before the
    /// excerpt, they are a merged highlight's older selection, or the text moved by less than the
    /// white space trimmed off the selection the excerpt was cut from; trimmed, the white space
    /// is there around the excerpt in the rebuilt string too, and the highlight starts at it.
    private static func highlight(from start: Int, excerpt: NSString, length: Int, at index: Int,
                                  texts: Texts) -> (start: Int, end: Int)? {
        let visible = texts.legacyVisible
        guard let excerptEnd = visible.end(of: excerpt, at: index) else { return nil }
        let first = visible.offsets[index] - VisibleText.leadingInvisible(in: excerpt)
        let extra = length - excerpt.length
        guard extra > 0 else { return (first, excerptEnd) }
        let end = max(start + length, excerptEnd)
        guard start < first, visible.firstIndex(atOrAfter: start) < visible.firstIndex(atOrAfter: first) else {
            return (start, end)
        }
        let leading = VisibleText.invisibleRun(in: texts.legacy, from: first, backwards: true, limit: extra)
        let trailing = extra - leading
        guard VisibleText.invisibleRun(in: texts.legacy, from: excerptEnd, backwards: false, limit: trailing) == trailing else {
            return (start, end)
        }
        return (first - leading, excerptEnd + trailing)
    }

    /// How far the legacy string the bookmark was saved in is from the rebuilt one where it
    /// is, from where its excerpt reads in the rebuilt one (`occurrence`, the index of its first
    /// visible character there); 0 where that cannot tell. `reads` is false where the excerpt has
    /// visible characters and the rebuilt string has them neither at the place nor, for one long
    /// enough to tell, anywhere.
    private static func shift(of bookmark: Bookmark, excerpt: NSString, texts: Texts)
        -> (shift: Int, occurrence: Int?, reads: Bool) {
        let saved = bookmark.position.charOffset
        let length = bookmark.length
        let visible = texts.legacyVisible
        if length > 0, NSMaxRange(NSRange(location: saved, length: length)) <= texts.legacy.length,
           visible.firstIndex(atOrAfter: saved) >= visible.firstIndex(atOrAfter: saved + length) {
            // Selected white space only: the reader saved the page's opening as its excerpt.
            return (0, nil, true)
        }
        let key = VisibleText.key(of: excerpt, length: readLength)
        guard key.count >= evidence else {
            return (0, nil, key.isEmpty || visible.reads(key, at: visible.firstIndex(atOrAfter: saved)))
        }
        // Where the excerpt's first visible character was in the string it was cut from: as far
        // past the bookmark's start as in the excerpt, and for a highlight up to as many more
        // characters as the excerpt is shorter than it (the white space trimmed off a
        // selection, a merged highlight's older part, what the length limit cut).
        let low = saved + VisibleText.leadingInvisible(in: excerpt)
        let high = low + max(0, length - excerpt.length)
        var nearest: (distance: Int, shift: Int, occurrence: Int)?
        for index in visible.occurrences(of: key) {
            let offset = visible.offsets[index]
            let delta = offset < low ? offset - low : (offset > high ? offset - high : 0)
            if delta == 0 { return (0, index, true) }
            if abs(delta) < nearest?.distance ?? .max { nearest = (abs(delta), delta, index) }
        }
        return nearest.map { ($0.shift, $0.occurrence, true) } ?? (0, nil, false)
    }

    /// Whether the bookmark's place is already the engine's: its excerpt is the engine's text
    /// there, as a moved one's or one made on the engine is. A highlight's spans it, up to the
    /// excerpt's length limit: a legacy one's excerpt, trimmed or a merged one's newest
    /// selection, can read at the place by chance where the legacy string runs that many
    /// characters ahead, but then falls short of the highlight's end.
    private static func isEnginePlace(_ bookmark: Bookmark, excerpt: NSString, in engine: NSString) -> Bool {
        let place = NSRange(location: bookmark.position.charOffset, length: bookmark.length)
        guard bookmark.position.translationOffset == nil, NSMaxRange(place) <= engine.length,
              reads(excerpt, in: engine, at: place.location) else { return false }
        return place.length == 0 || excerpt.length == place.length
            || bookmark.excerpt.count >= Bookmark.highlightExcerptLength
    }

    /// Whether `text` at `offset` reads as `excerpt`, white space for white space and a curled
    /// quote for a straight one; never for an excerpt of white space alone. All of it: a legacy
    /// highlight across paragraphs reads as the engine's up to the first break only it has.
    private static func reads(_ excerpt: NSString, in text: NSString, at offset: Int) -> Bool {
        let count = excerpt.length
        guard count > 0, offset <= text.length - count else { return false }
        var shows = false
        for index in 0..<count {
            let expected = VisibleText.folded(excerpt.character(at: index))
            guard VisibleText.folded(text.character(at: offset + index)) == expected else { return false }
            if expected != 0x20 { shows = true }
        }
        return shows
    }
}

/// A text's visible characters, each with its offset: white space, the word joiner a 段評
/// was glued with and U+FFFC left out, curled quotes straightened, as the legacy string and
/// the engine's text may differ in them alone.
private struct VisibleText {
    let units: [UInt16]
    let offsets: [Int]

    init(_ text: NSString) {
        var units: [UInt16] = []
        var offsets: [Int] = []
        units.reserveCapacity(text.length)
        offsets.reserveCapacity(text.length)
        for offset in 0..<text.length {
            guard let unit = Self.visible(text.character(at: offset)) else { continue }
            units.append(unit)
            offsets.append(offset)
        }
        self.units = units
        self.offsets = offsets
    }

    /// How many characters `excerpt` starts with that are not visible.
    static func leadingInvisible(in excerpt: NSString) -> Int {
        var offset = 0
        while offset < excerpt.length, visible(excerpt.character(at: offset)) == nil { offset += 1 }
        return offset
    }

    /// The first `length` visible characters of `excerpt`.
    static func key(of excerpt: NSString, length: Int) -> [UInt16] {
        var key: [UInt16] = []
        for offset in 0..<excerpt.length where key.count < length {
            if let unit = visible(excerpt.character(at: offset)) { key.append(unit) }
        }
        return key
    }

    static func visible(_ unit: UInt16) -> UInt16? {
        switch unit {
        case 0x09...0x0D, 0x20, 0xA0, 0x1680, 0x2000...0x200B, 0x2028, 0x2029, 0x202F, 0x205F, 0x2060, 0x3000,
             0xFEFF, 0xFFFC:
            nil
        default:
            folded(unit)
        }
    }

    /// White space as a space, curled quotes straight.
    static func folded(_ unit: UInt16) -> UInt16 {
        switch unit {
        case 0x09...0x0D, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000: 0x20
        case 0x201C, 0x201D: 0x22
        case 0x2018, 0x2019: 0x27
        default: unit
        }
    }

    /// The index of the first visible character at or after `offset`; the count past the last.
    func firstIndex(atOrAfter offset: Int) -> Int {
        var low = 0, high = offsets.count
        while low < high {
            let middle = (low + high) / 2
            if offsets[middle] < offset { low = middle + 1 } else { high = middle }
        }
        return low
    }

    /// How many characters of `text` that are not visible run from `offset` (before it, when
    /// `backwards`), up to `limit`.
    static func invisibleRun(in text: NSString, from offset: Int, backwards: Bool, limit: Int) -> Int {
        var count = 0
        while count < limit {
            let at = backwards ? offset - 1 - count : offset + count
            guard at >= 0, at < text.length, visible(text.character(at: at)) == nil else { break }
            count += 1
        }
        return count
    }

    /// Just past `excerpt` read from the visible character at `index`, its trailing white space
    /// included; nil where its visible characters do not all read there.
    func end(of excerpt: NSString, at index: Int) -> Int? {
        let all = Self.key(of: excerpt, length: .max)
        guard !all.isEmpty, index + all.count <= units.count,
              all.indices.allSatisfy({ units[index + $0] == all[$0] }) else { return nil }
        var trailing = 0
        while trailing < excerpt.length, Self.visible(excerpt.character(at: excerpt.length - 1 - trailing)) == nil {
            trailing += 1
        }
        return offsets[index + all.count - 1] + 1 + trailing
    }

    /// Whether the visible characters from `index` on are `key`.
    func reads(_ key: [UInt16], at index: Int) -> Bool {
        index + key.count <= units.count && key.indices.allSatisfy { units[index + $0] == key[$0] }
    }

    /// Where `key` starts, in order.
    func occurrences(of key: [UInt16]) -> [Int] {
        guard let head = key.first, key.count <= units.count else { return [] }
        return (0...(units.count - key.count)).filter { units[$0] == head && reads(key, at: $0) }
    }
}
