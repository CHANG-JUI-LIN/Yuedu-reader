import Foundation
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif
import YueduCoreText
import YueduCoreTextTypography

/// What a chapter's `BrowserLayoutConfig` is made of: plain values the engine reads
/// on the main actor, and the publication's Sendable font resolver.
///
/// `BrowserChapterDocument.evaluate` takes the configuration as `sending`, so it must
/// be disconnected. One made in a main-actor method is not: the closures it forms there
/// (`fontResolver`, `textTransform`) belong to the main actor. `makeConfiguration()` is
/// nonisolated and reads only these Sendable inputs, so what it returns belongs to no one.
struct BrowserLayoutConfigInputs: Sendable {
    var settings: ReaderRenderSettings
    /// The chapter's writing mode, which `settings.writingMode` is not: a publisher EPUB's chapters each
    /// have their own (`BookWritingModes`). The cascade's inputs include it, so an admission evaluation
    /// rebinds only to a configuration in the same mode.
    var writingMode: ReaderWritingMode
    var fontScalePolicy: PublicationFontScalePolicy
    var contentWidth: CGFloat
    var contentHeight: CGFloat
    var textColor: PlatformColor
    var backgroundColor: PlatformColor
    var contentInsets: PlatformEdgeInsets
    var cjkTypographyStyle: CJKTypographyStyle?
    var publicationFontResolver: BrowserFontResolver?
    /// The chapter asks to sit in the middle of its page (`PublicationPageAlignment`). Paged only.
    var centresSinglePage = false
    /// Pages break where the chapter's styles ask for it (`BrowserLayoutResourceProviding.honorsPageBreaks`).
    /// Paged only: the engine ignores them in a scroll column.
    var honorsPageBreaks = false
    /// 整章翻譯's translations, read when the chapter is laid out; nil with translation off.
    var translation: BrowserReaderTranslation? = nil
    /// The chapter's text comes already converted by 繁簡轉換, the reader's replace rules applied
    /// after it (`BrowserLayoutResourceProviding.preparesChapterText`): converting again could
    /// undo what a rule wrote.
    var textIsPrepared = false

    func makeConfiguration() -> BrowserLayoutConfig {
        // Use the same reader-font policy as the EPUB builder before shaping.
        // Snapshot the selection; an in-flight chapter must not read mutable UI state.
        let selectedFont = settings.fontPostScriptName
        let publicationResolver = publicationFontResolver
        let bodyWeight = settings.fontWeight
        // A title in the font picked for it, else the reader's, at exactly 字重 as the legacy
        // engine drew one (`UserReaderFontResolver.titleFont`), from this snapshot.
        let titleFont = settings.chapterTitleStyle.nameFontName() ?? selectedFont
        let numberFont = settings.chapterTitleStyle.numberFontName() ?? selectedFont
        let titleWeight = settings.chapterTitleStyle.weight
        var configuration = BrowserLayoutConfig(
            renderWidth: contentWidth,
            renderHeight: contentHeight,
            rootFontSize: fontScalePolicy.rootFontSize(userSetting: settings.fontSize),
            fontFamilies: settings.fontPostScriptName.map { [$0] } ?? [],
            textColor: textColor,
            backgroundColor: backgroundColor,
            contentInsets: contentInsets,
            lineHeight: settings.lineHeightMultiple,
            lineSpacing: settings.lineSpacing,
            paragraphSpacing: settings.paragraphSpacing,
            letterSpacing: settings.letterSpacing,
            // The engine knows bold or not; 字重's finer steps move the weight each face is
            // resolved at below.
            isBold: bodyWeight >= 600,
            defaultTextAlignment: settings.bodyTextAlignment.nsTextAlignment,
            textTransform: BrowserReaderAttributes.transform(settings: settings),
            fontResolver: { families, weight, italic, size in
                #if os(iOS)
                // A 對話氣泡's own font, named by the bubble's text declarations.
                if let bubbleFont = ReaderDialogueBubbleSegmenter.font(families: families, weight: weight, size: size) {
                    return bubbleFont
                }
                #endif
                // The title's fonts, named by the reader's title sheet (`ReaderChapterTitleStyleSheet`).
                switch families.first {
                case ReaderChapterTitleStyleSheet.fontFamily:
                    return UserReaderFontResolver.namedFont(size: size, weight: titleWeight.uiFontWeight,
                                                            postScriptName: titleFont)
                case ReaderChapterTitleStyleSheet.numberFontFamily:
                    return UserReaderFontResolver.namedFont(size: size, weight: titleWeight.uiFontWeight,
                                                            postScriptName: numberFont)
                default: break
                }
                let shiftedWeight = ReaderBodyFontWeight.shifted(weight, body: bodyWeight)
                return UserReaderFontResolver.epubOverride(postScriptName: selectedFont,
                    size: size, weight: shiftedWeight, italic: italic)
                ?? publicationResolver?(families, shiftedWeight, italic, size)
                ?? BrowserReaderBodyWeightFallback.systemFont(
                    families: families, weight: shiftedWeight, italic: italic, size: size, bodyWeight: bodyWeight)
            },
            writingMode: writingMode,
            cjkTypographyStyle: cjkTypographyStyle,
            // Scroll settings always carry false: a scroll column has no page bottom.
            bottomJustify: settings.bottomJustify,
            centersSinglePage: centresSinglePage,
            honorsPageBreaks: honorsPageBreaks
        )
        // Every character advances its size plus 字距, so an indent of N characters, 段首縮排 or
        // the book's own, counts it too, or the first line leaves the grid (FB-354).
        configuration.letterSpacesTextIndent = true
        #if os(iOS)
        configuration.supportedExternalEmbeds = BrowserExternalEmbedPreparer.supportedKinds
        // A video plays in place, an audio opens the player sheet, a frame's page loads in
        // place (`InlineLiveContent`, `EPUBMediaPlayerView.sheet`).
        configuration.supportedMediaKinds = [.video, .audio, .webPage]
        // 對話氣泡: speech split out of its paragraphs into bubbles, sized against the body
        // text. The Mac app has no 對話氣泡 yet.
        configuration.paragraphSegmenter = ReaderDialogueBubbleSegmenter.segmenter(
            style: settings.dialogueBubbleStyle, columnWidth: contentWidth,
            bodyFontSize: configuration.rootFontSize)
        #endif
        // 整章翻譯: each unit's translation laid out with it, taking no character of the chapter.
        // Offered whenever translation is on, translated or not: the units are also what the
        // chapter is sent to the translator as (`BrowserReaderTranslation.serviceText`).
        if let translation {
            configuration.textSupplements = { translation.supplements($0) }
        }
        // 繁簡轉換: the chapter is laid out, searched and read aloud converted. The conversion
        // keeps every character's UTF-16 width, so stored positions hold.
        let conversion = settings.textConversion
        if conversion != .original, !textIsPrepared {
            configuration.textConversion = BrowserTextConversion(identifier: conversion.rawValue) {
                conversion.apply(to: $0)
            }
        }
        return configuration
    }
}

/// The system font at 字重's weight, for runs the browser engine would otherwise set in the
/// system font itself: it knows only regular and bold, so a body at 300 or 500 would draw at
/// one of those. Families the engine resolves on its own (an installed face, a generic family
/// it picks per language) stay its choice, and at a regular body nothing changes.
enum BrowserReaderBodyWeightFallback {
    private static let genericFamilies: Set<String> = [
        "serif", "sans-serif", "monospace", "cursive", "fantasy", "system-ui", "ui-serif",
        "ui-sans-serif", "ui-monospace", "ui-rounded", "math", "emoji", "fangsong",
    ]

    static func systemFont(families: [String], weight: Int, italic: Bool, size: CGFloat, bodyWeight: Int) -> PlatformFont? {
        guard ReaderBodyFontWeight.clamped(bodyWeight) != ReaderBodyFontWeight.regular else { return nil }
        let resolvesOnItsOwn = families.contains { family in
            let name = family.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "'\"")))
            return genericFamilies.contains(name.lowercased()) || PlatformFont(name: name, size: size) != nil
        }
        guard !resolvesOnItsOwn else { return nil }
        let font = PlatformFont.systemFont(ofSize: size, weight: ReaderBodyFontWeight.uiFontWeight(weight))
        guard italic,
              let descriptor = font.fontDescriptor.withSymbolicTraitsIfAvailable(font.fontDescriptor.symbolicTraits.union(.traitItalic))
        else { return font }
        return PlatformFont.resolving(descriptor, size: size)
    }
}
