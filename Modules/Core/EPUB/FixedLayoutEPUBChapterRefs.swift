import Foundation

// A fixed-layout EPUB's pages as the chapter list its book keeps (`ReadingBook.onlineChapters`),
// read at import. Apart from the WebView renderer in `FixedLayoutEPUBPageProvider.swift`, so
// an import builds where WebKit rendering is not ported.

@MainActor
enum FixedLayoutEPUBPageProvider {
    nonisolated static func chapterRefs(from session: PublicationSession) -> [OnlineChapterRef] {
        session.chapters.map { descriptor in
            let title = descriptor.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return OnlineChapterRef(
                index: descriptor.index,
                title: title.isEmpty ? "Page \(descriptor.index + 1)" : title,
                url: descriptor.href
            )
        }
    }
}
