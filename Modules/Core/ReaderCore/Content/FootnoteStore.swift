import YueduCoreText
import Foundation
import os

/// Per-chapter index of duokan-style popup footnotes.
///
/// 多看 EPUBs mark a footnote reference as `<sup><a class="duokan-footnote" href="#note_1">
/// <img/></a></sup>` and place the note body in `<ol class="duokan-footnote-content">
/// <li class="duokan-footnote-item" id="note_1">…</li></ol>` at the end of the chapter. The
/// reader follows the convention of showing the note in a popup instead of yanking the reader to
/// the chapter tail. This store holds `noteID → text`, populated while a chapter's AST is built
/// and queried when a footnote link is tapped.
enum FootnoteStore {
    /// `spineIndex → noteID → text`. Written from chapter builds, read on footnote taps.
    private static let bySpine = OSAllocatedUnfairLock(initialState: [Int: [String: String]]())

    /// Records an already-collected `noteID → text` map. The browser-layout
    /// engine builds its own tree (`ComputedStyleNode`, not `ElementNode`), so
    /// it collects the notes while parsing and publishes them here — same store,
    /// same popup, one convention for both engines.
    static func index(notes: [String: String], spineIndex: Int) {
        bySpine.withLock { $0[spineIndex] = notes.isEmpty ? nil : notes }
    }

    /// Footnote body text for a tapped href (`#note_1`) within a given spine, or nil if the href
    /// is not a known footnote (callers then fall back to ordinary internal-link navigation).
    static func text(spineIndex: Int, href: String) -> String? {
        let id = noteID(fromHref: href)
        guard !id.isEmpty else { return nil }
        return bySpine.withLock { $0[spineIndex]?[id] }
    }

    /// The fragment id of a same-document link (`Text/00.xhtml#note_1` → `note_1`).
    static func noteID(fromHref href: String) -> String {
        guard let hash = href.lastIndex(of: "#") else { return "" }
        return String(href[href.index(after: hash)...])
    }
}
