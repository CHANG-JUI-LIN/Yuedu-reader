import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

/// A module's comments on a chapter, on the chapter's own paragraphs: 段評 bubbles, 熱評
/// cards and the cards after the chapter (作者說, 本章說). What to draw and what a tap opens,
/// not how: the browser engine draws them (`BrowserChapterAdditions`).
struct ReaderCommentPlacements: Equatable, Sendable {
    /// A count at the end of a paragraph.
    struct Bubble: Equatable, Sendable {
        var count: Int
        /// `ReaderHTMLUtilities.moduleReviewHref`: what the tap opens.
        var href: String
        var title: String
        var traits: CommentBubbleTraits = .plain
    }

    /// A card on a line of its own.
    struct Card: Equatable, Sendable {
        var content: ReviewCardContent
        var href: String
    }

    /// By the paragraph's position in the list the source was asked with.
    var bubbles: [Int: Bubble] = [:]
    /// Under a paragraph, by the same position.
    var cards: [Int: [Card]] = [:]
    /// After the chapter's last paragraph.
    var chapterEnd: [Card] = []

    var isEmpty: Bool { bubbles.isEmpty && cards.values.allSatisfy(\.isEmpty) && chapterEnd.isEmpty }
}

/// What a chapter is given beside its own text: a module's 段評 bubbles, 熱評 and 本章說 cards
/// (maintainer, 2026-11-15: these belong in the text, as a 來源配置's own are). However they are
/// drawn, none owns a character of the chapter: a bookmark, a highlight or the reading position
/// is where it was whether the comments have arrived, are off, or change.
@MainActor
protocol ReaderChapterDecorationSource: AnyObject {
    /// The chapter's comments on `paragraphs` — the chapter's paragraphs' text, in order, its
    /// title among them or not — or nil when it has none yet. A source that does not have a
    /// chapter's asks for them and says so later (the reader then lays the chapter out again).
    func placements(forSpine spineIndex: Int, title: String, paragraphs: [String]) -> ReaderCommentPlacements?
}
