import Foundation

/// A chapter's text for whole-book work — 全書搜尋, the AI index, 人物卡 — straight from the
/// book's own content, with no layout and no network.
///
/// Whole-book work cannot read the laid-out text: the layout cache holds a few chapters, so a
/// reader 94% of the way through a novel was indexing five chapters of it. Kept apart from the
/// layout engines, so it stays when the legacy engine goes. Every format the browser engine
/// lays out reads it here.
@MainActor
protocol ChapterTextSource: AnyObject {
    /// `applyingReplaceRules: false` is the text before 替換規則, for 全書搜尋's switch. A book
    /// whose text no rule ever touches (EPUB) returns the same either way.
    func localChapterText(at index: Int, applyingReplaceRules: Bool) async -> AILocalChapterText
    /// Whether 替換規則 change this book's text on screen, so a search can offer to skip them.
    var appliesReplaceRules: Bool { get }
}

/// An EPUB chapter's XHTML as plain text, read from the archive.
@MainActor
final class EPUBChapterTextSource: ChapterTextSource {
    private let session: PublicationSession

    init(session: PublicationSession) {
        self.session = session
    }

    var appliesReplaceRules: Bool { false }

    func localChapterText(at index: Int, applyingReplaceRules: Bool) async -> AILocalChapterText {
        // Remote publication reads can issue HTTP requests; local AI coverage must never trigger them.
        guard session.sourceURL.isFileURL else { return .init(text: nil, status: .notDownloaded) }
        do {
            let html = try await session.chapterHTML(at: index)
            let text = await Task.detached(priority: .utility) { ChapterPlainText.fromHTML(html) }.value
            return .extracted(text)
        } catch {
            AppLogger.error("AI local EPUB extraction failed",
                            context: ["chapter": "\(index)", "error": String(describing: error)])
            return .init(text: nil, status: .extractionFailed)
        }
    }
}
