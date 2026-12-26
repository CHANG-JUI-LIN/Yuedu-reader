import AppKit
import Combine
import Observation
import SwiftUI

/// The reader's settings as the open books wear them: 閱讀設定 as every screen of the app keeps it
/// (`GlobalSettings`, `ReaderConfig`), put together into one value a book window follows.
///
/// A book can have a reading setup of its own (只套用到這本書) and a 排版基準 of its own, and the
/// settings hold one book's at a time, as on iOS. With several books open that is the book whose
/// window was in front last (`bringToFront`); the others keep the setup they last wore, and take
/// only the background, which every book shares.
@MainActor
@Observable
final class MacReaderAppearance {
    @ObservationIgnored private let settings = GlobalSettings.shared
    @ObservationIgnored private let config = ReaderConfig.shared
    /// `ReaderConfig` and the palette a background paints are not observable: a change to either
    /// raises this, which `style` reads.
    private var revision = 0
    /// The book whose setup the settings hold.
    private var frontBook: UUID?
    /// What the books behind it last wore.
    private var worn: [UUID: MacReaderStyle] = [:]

    @ObservationIgnored private var deviceAppearance: NSKeyValueObservation?
    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []

    init() {
        config.objectWillChange.sink { [weak self] in
            // Sent before the value changes.
            Task { @MainActor in self?.configChanged() }
        }.store(in: &subscriptions)
        SubscriptionStore.shared.$isProActive.dropFirst().removeDuplicates().sink { [weak self] _ in
            Task { @MainActor in self?.wearBackground() }
        }.store(in: &subscriptions)
        followBackground()
    }

    // MARK: - What the books wear

    /// What the window of `book` lays out and draws with: the settings as they are for the book in
    /// front, and for a file outside the library (nil).
    func style(for book: UUID?) -> MacReaderStyle {
        guard let book, book != frontBook, var kept = worn[book] else { return style }
        let current = style
        kept.theme = current.theme
        kept.input.wearBackground(of: current.input)
        kept.documentStyle = current.documentStyle
        return kept
    }

    /// The settings as they are.
    var style: MacReaderStyle {
        _ = revision
        let theme = config.theme
        let resolution = settings.readerBackgroundResolution(mode: settings.readerMode, wornTheme: theme)
        return MacReaderStyle(
            theme: theme,
            input: ReaderRenderSettingsSnapshotInput(
                theme: theme.epubJSName,
                textColor: theme.uiTextColor,
                backgroundColor: theme.uiBackgroundColor,
                fontSize: config.fontSize,
                lineHeightMultiple: max(1, config.lineHeightMultiple),
                lineSpacing: config.lineSpacing,
                paragraphSpacing: config.paragraphSpacing,
                letterSpacing: config.letterSpacing,
                marginH: config.pageMarginH,
                writingMode: settings.readerWritingMode,
                fontPostScriptName: UserReaderFontResolver.postScriptName(settings.selectedReaderFontPostScript),
                isBold: config.readerFontBold,
                bodyFontWeight: config.readerFontWeight,
                chapterTitleStyle: config.chapterTitleStyle,
                readerBackgroundImageURL: settings.readerBackgroundImageURL(wearing: resolution),
                regexHighlightConfiguration: settings.regexHighlightConfiguration,
                readerStyleAppearance: theme == .night ? .dark : .light,
                readerStyleAssetRevision: settings.readerStyleAssetRevision,
                dialogueBubbleStyle: settings.dialogueBubbleStyle,
                displayScale: 2,
                textConversion: settings.textConversion,
                bottomJustify: settings.readerBottomJustify,
                usesBookSpacing: settings.readerUsesBookSpacing,
                firstLineIndentEm: settings.readerFirstLineIndent,
                bodyTextAlignment: settings.readerTextAlignment
            ),
            bars: MacReaderBars(
                layout: settings.readerBarLayout,
                showsHeader: config.readerHeaderVisible, showsFooter: config.readerFooterVisible,
                headerTopPadding: config.readerHeaderTopPadding, footerBottomPadding: config.footerBottomPadding,
                headerHorizontalPadding: config.readerHeaderHorizontalPadding,
                footerHorizontalPadding: config.readerFooterHorizontalPadding,
                marginH: config.pageMarginH, marginV: config.pageMarginV,
                marginTop: config.pageMarginTop, marginBottom: config.pageMarginBottom
            ),
            documentStyle: ReaderDocumentStyleFingerprint(settings: settings, theme: theme),
            allowsTwoPages: allowsTwoPages,
            scrolls: settings.scrollMode
        )
    }

    /// `book`'s window came to the front, or `book` is about to be laid out: the settings take its
    /// 排版基準 and the setup of its own it may have.
    func bringToFront(_ book: ReadingBook, in library: BookStore, chapterTitles: [String], isVertical: Bool) {
        guard frontBook != book.id else { return }
        if let frontBook { worn[frontBook] = style }
        let id = book.id
        settings.readingBaseline = library.readingBaseline(of: book, chapterTitles: chapterTitles, isVertical: isVertical,
                                                           conversion: settings.textConversion)
        settings.setBookReadingOverride(library.readerSettings.readingOverride(for: id), bookID: id) {
            library.readerSettings.setReadingOverride($0, for: id)
        }
        frontBook = id
        worn[id] = nil
    }

    /// `book`'s window closed: the library's own setup is worn again.
    func close(_ book: UUID) {
        settings.clearBookReadingOverride(bookID: book)
        worn[book] = nil
        if frontBook == book { frontBook = nil }
    }

    // MARK: - 閱讀背景

    /// Follows the Mac's light and dark appearance from here on. Called once the app has finished
    /// launching: before that the application does not know its appearance, and a reader set
    /// against the device would take the wrong one for the device coming round to it.
    func followDevice() {
        deviceAppearance = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.alignWithDevice() }
        }
    }

    private func alignWithDevice() {
        settings.alignReaderDarkMode(deviceIsDark: Self.deviceIsDark, in: .active)
    }

    private func configChanged() {
        revision += 1
        wearBackground()
    }

    /// Wears the background the settings ask for, now and each time one of them changes.
    private func followBackground() {
        withObservationTracking {
            wearBackground()
        } onChange: { [weak self] in
            Task { @MainActor in self?.followBackground() }
        }
    }

    /// Puts the background of the reader's mode in place: the built-in one it sits on, and the
    /// palette a saved background or the appearance theme paints over it
    /// (`ReaderView.syncActiveThemePreset`).
    private func wearBackground() {
        let resolution = settings.readerBackgroundResolution(mode: settings.readerMode, wornTheme: config.theme)
        let preset = settings.readerPreset(for: resolution, isProActive: SubscriptionStore.shared.hasAccess(.readerThemePacks))
        if AppearanceThemePreset.activeReaderTheme != preset {
            AppearanceThemePreset.activeReaderTheme = preset
            revision += 1
        }
        if config.theme != resolution.theme { config.theme = resolution.theme }
    }

    /// The background on screen, for the panel to mark.
    var background: ReaderBackgroundResolution {
        _ = revision
        return settings.readerBackgroundResolution(mode: settings.readerMode, wornTheme: config.theme)
    }

    var savedBackgrounds: [ReaderCustomBackground] { settings.readerCustomBackgrounds }

    /// A built-in background picked in the panel. 黑色 is the reader's dark mode; the light one stays
    /// the light mode's and comes back with it.
    func pick(_ theme: ReaderTheme) {
        settings.appearanceBindReaderTheme = false
        settings.setReaderDarkMode(theme == .night, deviceIsDark: Self.deviceIsDark)
        if theme != .night { settings.readerCustomBackgroundID = nil }
        config.theme = theme
    }

    /// A saved background picked in the panel.
    func pick(_ background: ReaderCustomBackground) {
        config.theme = settings.wearReaderCustomBackground(background, over: config.theme, deviceIsDark: Self.deviceIsDark)
    }

    private static var deviceIsDark: Bool {
        NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    // MARK: - 字體大小

    var fontSize: CGFloat {
        get {
            _ = revision
            return config.fontSize
        }
        set {
            if newValue != config.fontSize { config.fontSize = newValue }
        }
    }

    /// 放大 and 縮小: `delta` points larger (negative: smaller), kept in range.
    func stepFontSize(by delta: CGFloat) {
        fontSize = ReaderFontSizeSetting.stepped(fontSize, by: delta)
    }

    /// 實際大小.
    func resetFontSize() {
        fontSize = ReaderFontSizeSetting.defaultValue
    }

    var canEnlargeFont: Bool { fontSize < ReaderFontSizeSetting.range.upperBound }
    var canShrinkFont: Bool { fontSize > ReaderFontSizeSetting.range.lowerBound }

    // MARK: - 雙頁 and 捲動

    /// 雙頁: two pages side by side in a window wide enough for them.
    var allowsTwoPages: Bool {
        get { settings.readerSpreadMode.normalizedForUserSelection == .doublePage }
        set {
            guard newValue != allowsTwoPages else { return }
            settings.readerSpreadMode = newValue ? .doublePage : .singlePage
        }
    }

    /// 捲動: the book as one column, scrolled.
    var scrolls: Bool {
        get { settings.scrollMode }
        set {
            if newValue != settings.scrollMode { settings.scrollMode = newValue }
        }
    }
}

private extension ReaderRenderSettingsSnapshotInput {
    /// This setup in the colours and picture of `other`.
    mutating func wearBackground(of other: Self) {
        self = Self(
            theme: other.theme, textColor: other.textColor, backgroundColor: other.backgroundColor,
            fontSize: fontSize, lineHeightMultiple: lineHeightMultiple, lineSpacing: lineSpacing,
            paragraphSpacing: paragraphSpacing, letterSpacing: letterSpacing, marginH: marginH, writingMode: writingMode,
            fontPostScriptName: fontPostScriptName, isBold: isBold, bodyFontWeight: bodyFontWeight,
            chapterTitleStyle: chapterTitleStyle, readerBackgroundImageURL: other.readerBackgroundImageURL,
            regexHighlightConfiguration: regexHighlightConfiguration, readerStyleAppearance: other.readerStyleAppearance,
            readerStyleAssetRevision: other.readerStyleAssetRevision, dialogueBubbleStyle: dialogueBubbleStyle,
            displayScale: displayScale, textConversion: textConversion, bottomJustify: bottomJustify,
            usesBookSpacing: usesBookSpacing, firstLineIndentEm: firstLineIndentEm, bodyTextAlignment: bodyTextAlignment
        )
    }
}
