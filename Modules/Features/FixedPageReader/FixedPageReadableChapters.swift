import Foundation

// MARK: - Chapters the reader can open
//
// A source's table of contents mixes volume headings (「单行本」) in with the chapters. A
// heading has no pages, and the fetcher refuses it (`FetchError.volumeSeparator`), so this is
// the one place that answers which chapter to open, turn to, join on or prefetch (FB-264).
// Every index is the chapter's own place in the whole list, headings counted.

struct FixedPageReadableChapters {
    let chapters: [OnlineChapterRef]
    /// Only an online list has headings: a local archive's chapters carry no URL, and one
    /// titled 番外 would read as a heading.
    let isOnline: Bool

    /// The first readable chapter below `index`.
    func next(after index: Int) -> Int? {
        chapters.indices.first { $0 > index && isReadable($0) }
    }

    /// The first readable chapter above `index`.
    func previous(before index: Int) -> Int? {
        chapters.indices.last { $0 < index && isReadable($0) }
    }

    /// The chapter opened for `index`: itself, or for a heading the chapter after it — the one
    /// before it when the heading ends the book. Nil when the list holds nothing to read.
    func opening(_ index: Int) -> Int? {
        guard chapters.indices.contains(index) else { return nil }
        return isReadable(index) ? index : next(after: index) ?? previous(before: index)
    }

    private func isReadable(_ index: Int) -> Bool {
        !isOnline || !chapters[index].shouldRenderAsVolumeSeparator
    }
}
