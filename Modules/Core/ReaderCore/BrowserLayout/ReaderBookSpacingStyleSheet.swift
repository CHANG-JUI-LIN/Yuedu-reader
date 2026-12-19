import Foundation

/// 套用書本間距 off, for the EPUB engine that cascades CSS: a last author stylesheet whose
/// `!important` declarations put the reader's 行距, 段距 and 段首縮排 over the book's own.
///
/// The legacy engine does the same on its node tree (`NodeAttributedStringRenderer
/// .withoutBookSpacing`); the two carry one rule:
/// - every element takes the reader's line height;
/// - a `<p>` loses its vertical margins, so only the reader's 段距 separates paragraphs;
/// - a `<p>` takes the reader's 段首縮排.
///
/// Until 2026-11-21 the switch reached only the legacy engine, so on the engine every
/// EPUB opens with it moved nothing.
enum ReaderBookSpacingStyleSheet {
    /// Nil while the book's own spacing is honoured.
    static func css(for settings: ReaderRenderSettings) -> String? {
        guard !settings.usesBookSpacing else { return nil }
        let lineHeight = ReaderStyleSheet.number(max(1, settings.lineHeightMultiple))
        let indent = ReaderStyleSheet.number(settings.firstLineIndentEm)
        return """
        * { line-height: \(lineHeight) !important; }
        p { margin-top: 0 !important; margin-bottom: 0 !important; text-indent: \(indent)em !important; }
        """
    }
}
