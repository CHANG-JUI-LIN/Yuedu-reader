import Foundation

/// Why every laid-out chapter is about to be discarded.
///
/// Bumping the layout generation is the most expensive thing the paging engines do — it
/// throws away every finished layout and cancels every preload in flight. A blind user's
/// export showed the generation climbing 3 → 9 in 53 seconds, with one chapter re-preloaded
/// four times inside a single second; the retries were visible but the cause was not.
/// Naming the caller is what makes that log answerable.
enum LayoutInvalidationCause: String {
    case refreshTransaction
    case engineModeSwitch
    case renderSizeChange
    case fontOrMarginChange
    case cjkFontInstalled
    /// The app changed lifecycle phase and nothing was narrating.
    case appPhaseChange
    case readerTeardown
    case unspecified
}

/// How one attempt to lay a chapter out ended.
///
/// `preloadChapter` used to return `Void` through six different exits, five of them
/// silent. Every caller therefore saw the same thing when a chapter failed to
/// appear — the 載入中 page on screen, the TTS session waiting for text,
/// `notifyChapterDataChanged` — namely "there is no layout", with nothing to say why.
///
/// That is the shape behind three long-standing intermittent reports that are really
/// one bug: 朗讀斷在章末, 劃到下一章卡住轉圈圈, and 往回劃一次再往前就正常了. The
/// last of those is the tell: the second attempt succeeds, so the layout was always
/// buildable and the first attempt died somewhere unrecorded.
///
/// Only `CoreTextPageEngine` distinguishes all of these today; the other engines
/// answer with the two they can actually tell apart.
enum ChapterLayoutOutcome: String, Sendable {
    /// A full (non-partial) layout was already installed.
    case alreadyLaidOut
    /// This attempt built and installed one.
    case laidOut
    /// The generation moved on mid-flight, so this attempt's work was discarded.
    /// Someone called `cancelPendingWork` — its `cause` names who.
    case supersededByGeneration
    /// The task was cancelled.
    case cancelled
    /// The chapter's document could not be built: for an online book, content that
    /// has not been fetched yet. Not an error — but also not something that resolves
    /// on its own for a local book, where no fetch will follow.
    case contentUnavailable
    /// Building the document threw. The error is logged at the point it was caught.
    case buildFailed
    case outOfRange

    /// True when the chapter is renderable now. The three consumers of `layouts` all
    /// branch on exactly this, and everything else is a reason for the log.
    var isReady: Bool { self == .alreadyLaidOut || self == .laidOut }
}

/// Where a char offset sits inside its own chapter, and how many pages that
/// chapter has.
///
/// The reader used to read both straight off `layouts[spine]`. `layouts` is the
/// **legacy paginator's** dictionary: the browser engine renders chapters that
/// never appear in it, so every caller that reached in there saw a chapter with
/// no layout at all — an empty `1/N` footer, "0 pages left", a progress save
/// that silently skipped, and a TTS follow that gave up before it started.
struct ChapterPagination: Equatable {
    /// 0-based page index, within the chapter, of the requested char offset.
    let localPageIndex: Int
    /// Page count for progress math: exact once the chapter is fully
    /// paginated, the extrapolated estimate while it is still partial.
    let displayPageCount: Int
}
