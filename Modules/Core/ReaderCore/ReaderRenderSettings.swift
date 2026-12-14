#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreText

struct ReaderRenderSettings: Equatable {
    let theme: String
    var textColor: PlatformColor
    var backgroundColor: PlatformColor
    let fontSize: CGFloat
    let lineHeightMultiple: CGFloat
    let lineSpacing: CGFloat
    let paragraphSpacing: CGFloat
    let letterSpacing: CGFloat
    /// The reader's 左右邊距 as laid out, measured from the window's side safe areas. The page's
    /// side insets, safe area included, are `contentInsets.left` and `.right`, which can differ.
    let marginH: CGFloat
    let marginV: CGFloat
    let footerHeight: CGFloat
    let contentInsets: PlatformEdgeInsets
    var writingMode: ReaderWritingMode = .horizontal
    /// PostScript name of the user-selected reader font (nil = publication default
    /// for EPUB, system font for plain text). EPUB resolvers consume this snapshot
    /// before measurement; equality also invalidates layout when the font changes.
    var fontPostScriptName: String? = nil
    var isBold: Bool = false
    /// 字重 as stored (FB-71), CSS-scaled. `isBold` stays the 粗體 flag; the body is set at
    /// `fontWeight`, which both decide.
    var bodyFontWeight: Int = ReaderBodyFontWeight.regular
    // In-content chapter title (rendered at the top of each chapter). The full
    // ChapterTitleStyle (size/spacing/weight/alignment/split/fonts) drives the
    // paged & scroll TXT and online builders; the EPUB <h1> path reads only
    // visible/size/bottomSpacing. Included here so a change re-triggers
    // pagination via the relayout dedup check (ChapterTitleStyle is Equatable).
    var chapterTitleStyle: ChapterTitleStyle = .default
    /// Optional user-selected reader background. The URL stays value-semantic so
    /// layout invalidation can distinguish a new imported image without retaining
    /// UIKit image objects in persisted render settings.
    var readerBackgroundImageURL: URL? = nil
    /// Immutable regex rules used by every attributed-string build path.
    var regexHighlightConfiguration: RegexHighlightConfiguration = .disabled
    /// Selects the light/dark rule style without consulting mutable UI state.
    var readerStyleAppearance: ReaderStyleAppearance = .light
    /// Invalidates draw-only image decoration snapshots after asset mutations.
    var readerStyleAssetRevision: UInt64 = 0
    /// 對話氣泡. Lives here rather than being read from settings at draw time so
    /// that switching it on re-runs layout: the bubble's side, width and padding
    /// are baked into paragraph indents while the string is built.
    var dialogueBubbleStyle: ReaderDialogueBubbleStyle = .default
    /// 繁簡轉換. Applied while the string is built — ahead of replace rules, as legado
    /// does — so switching it re-runs layout rather than repainting.
    var textConversion: TextConversion = .original
    /// 整章翻譯. Translations are spliced into the chapter documents, so switching it re-runs
    /// layout; a chapter's translations arriving refreshes that chapter alone.
    var translation: ReaderTranslationPresentation = .off
    /// The book being laid out. `CJKTypographyStyleResolver` keeps one CJK typography
    /// style per book, so its titles and chapters are set alike. Nil outside a book.
    var bookID: UUID? = nil
    /// 底部對齊: spread each filled page's leftover space over its lines so the last line
    /// sits on the content bottom. Paged surface only; the scroll surface always carries false.
    var bottomJustify: Bool = false
    /// 套用書本間距: an EPUB's stylesheet line height and paragraph margins win over the
    /// reader's 行距／段距 (on), or are dropped so the reader's apply everywhere (off).
    /// Read by the EPUB builder alone; baked into paragraph styles, so a change re-runs layout.
    var usesBookSpacing: Bool = true
    /// 段首縮排 in characters of the body size, for the formats whose paragraphs the reader
    /// sets itself (TXT, online chapters). An EPUB's indent is its stylesheet's.
    var firstLineIndentEm: CGFloat = ReaderFirstLineIndent.default
    /// 對齊 for body paragraphs that carry no alignment of their own.
    var bodyTextAlignment: ReaderBodyTextAlignment = .justified
    /// Pixels per point of the window the reader is in: tables, formulas and media placeholders
    /// are drawn into bitmaps at this density, so moving to a screen of another density re-runs
    /// layout. The reader passes its own (`ReaderRenderSettingsSnapshotInput.displayScale`);
    /// the default only serves tests and previews that lay a chapter out with no window.
    var displayScale: CGFloat = 1

    /// The weight the body is laid out at: `bodyFontWeight` on the side of bold `isBold` says.
    var fontWeight: Int {
        ReaderBodyFontWeight.effective(weight: bodyFontWeight, isBold: isBold)
    }
}
