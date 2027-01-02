import SwiftUI
import UIKit

extension ReaderView {

    /// Only the bottom panel is drawn here — the top chrome is a real `.toolbar`
    /// (`modernToolbarContent`), which on iOS 26 already renders as floating glass
    /// controls and before it stands on the bar's own background (`readerTopBarBackground`).
    ///
    /// The glass follows the *system* appearance, not the reader theme, so a
    /// night-theme page under a light system would get light chrome. Pin the
    /// scheme to the theme.
    var readerChrome: some View {
        modernBottomBar
            .environment(\.colorScheme, readerColorScheme)
    }

    /// The appearance the reading menu's glass is drawn in: the reader theme's, never the
    /// system's. The bottom bar, the navigation bar and the book card's popover each have to
    /// be told separately — the bar is UIKit's and the popover is a presentation of its own,
    /// so neither inherits it from the bottom bar's environment. Pinning only the bottom bar
    /// put a light book card over a dark bottom bar (feedback #78).
    var readerColorScheme: ColorScheme {
        readerTheme == .night ? .dark : .light
    }

    // MARK: - Top chrome

    /// The chrome colours 自定義 can override; see `ReaderChromePalette`.
    var modernPalette: ReaderChromePalette {
        ReaderChromePalette(theme: readerTheme, settings: settings)
    }

    /// Three glass islands: 返回 (circle) · 書名 (capsule) · 封面 (circle), each in
    /// its own placement.
    ///
    /// Each one needs its own placement. Putting all three in `.topBarLeading` and
    /// splitting them with `ToolbarSpacer` does not spread them: the leading group is
    /// width-constrained, so the three ended up crushed together against the left edge
    /// with the title truncated to one character. Nor are they one `ToolbarItemGroup`
    /// with `Spacer()`s, even though that is how the bookshelf's multi-select bottom bar
    /// builds the same shape. That works in `.bottomBar`, which hands the group the full
    /// width; the navigation bar's `.principal` region sizes to its content, so the
    /// spacers collapsed and took 書名 and 封面 with them — the device showed a bare
    /// chevron floating mid-bar and nothing else. Verified twice on hardware. Do not
    /// merge these back into one group.
    ///
    /// Separate placements are also what centres 書名: `.principal` is the only one
    /// that does, and a flexible `ToolbarSpacer` in the leading group only pushes to
    /// that group's own trailing edge. The catch is that a principal item is the
    /// bar's title view and never takes the glass by itself, so the title capsule
    /// draws its own (`ReaderTitleCapsuleButtonStyle`). `.plain` is the opposite lever
    /// — an opt-out — which the cover uses so the artwork itself is the circle.
    @ToolbarContentBuilder
    var modernToolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            modernBackButton
        }
        ToolbarItem(placement: .principal) {
            modernTitleButton
        }
        ToolbarItem(placement: .topBarTrailing) {
            modernCoverButton
        }
    }

    private var modernBackButton: some View {
        Button {
            closeReader()
        } label: {
            // An imported icon is artwork in its own colours, as in the bottom bar.
            if let custom = settings.readerChromeIconImage(for: ReaderChromeControlItem.back) {
                Image(uiImage: custom)
                    .renderingMode(.original)
                    .resizable()
                    .scaledToFit()
                    .frame(width: DSLayout.readerModernToolGlyphHeight, height: DSLayout.readerModernToolGlyphHeight)
            } else {
                Label(localized("退出閱讀"), systemImage: ReaderChromeControlItem.back.defaultSystemImage)
                    .labelStyle(.iconOnly)
                    .foregroundStyle(modernPalette.topIcon)
            }
        }
        .accessibilityIdentifier("reader_back_button")
        .accessibilityLabel(localized("退出閱讀"))
    }

    /// Every book changes source (maintainer 2026-10-26: 「書架導入的書長按書名膠囊為什麼不能直接
    /// 換源」): a 來源配置's, a module's, a library's, an imported file. The book card's 換源 uses
    /// the same condition.
    var canChangeModernSource: Bool {
        book != nil
    }

    /// 書名 over where it is read from, in one glass capsule never narrower than
    /// `readerModernTitleMinWidth`. A tap opens the book card the cover does; a long
    /// press opens 換源, which the card also offers for anyone who does not know the
    /// gesture.
    private var modernTitleButton: some View {
        Button {
            openModernBookCard()
        } label: {
            VStack(spacing: 0) {
                Text(modernBookTitle)
                    .font(DSFont.subheadline)
                    .foregroundStyle(modernPalette.topIcon)
                Text(modernSourceText)
                    .font(DSFont.caption2)
                    .foregroundStyle(modernPalette.topIcon.opacity(0.62))
            }
            .lineLimit(1)
            .frame(minWidth: DSLayout.readerModernTitleMinWidth)
        }
        .buttonStyle(ReaderTitleCapsuleButtonStyle(
            onLongPress: canChangeModernSource ? { showChangeSourceSheet = true } : nil
        ))
        .accessibilityLabel(
            [modernBookTitle, modernBookAuthor, modernSourceText]
                .filter { !$0.isEmpty }
                .joined(separator: ", ")
        )
        .accessibilityHint(localized("書本選單"))
        .accessibilityIdentifier("reader_title_capsule")
        .accessibilityActions {
            if canChangeModernSource {
                Button(localized("換源")) { showChangeSourceSheet = true }
            }
        }
    }

    private var modernCoverButton: some View {
        Button {
            openModernBookCard()
        } label: {
            modernCoverThumbnail
        }
        // `.plain` so the cover *is* the control: a bordered/glass toolbar button
        // would draw its own circle and inset the artwork inside it, which is the
        // small-square-in-a-circle look this replaces.
        .buttonStyle(.plain)
        .accessibilityLabel(localized("書本選單"))
        // On the cover, not on 書名: a popover anchored to the bar's principal item ran
        // off the trailing edge of the screen on iOS 27. The card filling the popover's
        // whole width is what keeps the two side margins equal; see
        // `DSLayout.readerModernBookCardMaxWidth`.
        //
        // A plain system popover, its own surface included. Both zooms look done in
        // ~0.4 s, but UIKit only finishes the one out of the cover ~1.0 s after it
        // starts and the one back ~1.2 s after it starts (iOS 27.2 simulator, Debug).
        // A blank popover here, without `preferredColorScheme`, measured the same.
        // Until the dismissal finishes `showModernBookCard` is still true; see
        // `openModernBookCard` for what a tap in that window does.
        .popover(isPresented: $showModernBookCard, arrowEdge: .bottom) {
            modernBookCard
                // Keep it a popover on iPhone too — the card belongs to the cover it
                // hangs off, which a sheet would break.
                .presentationCompactAdaptation(.popover)
                // `.popover` has no `onDismiss`; the card's disappearance is the real
                // dismissal the deferred route waits on. After a tap outside it comes when
                // UIKit finishes that ~1.2 s dismissal; an action asks for the card to close
                // without animation, which iOS 27 honours, so there it is at once (see
                // `closeModernBookCard`).
                .onDisappear(perform: presentDeferredModernBookCardRoute)
                // The popover starts from the system appearance, so it is told the
                // reader's. The preference, not `.environment(\.colorScheme)`: on iOS 27
                // the popover's glass follows the presentation's UIKit trait, and stayed
                // light over a night page (FB-239). It stops at the popover.
                .preferredColorScheme(readerColorScheme)
        }
    }

    /// The cover fills the whole control as a circle. It used to be a 30pt rounded
    /// square sitting inside the toolbar button's own circular chrome, which read as
    /// a small picture in a ring rather than as the book.
    private var modernCoverThumbnail: some View {
        Group {
            if let modernCoverImage {
                Image(uiImage: modernCoverImage)
                    .resizable()
                    .scaledToFill()
            } else {
                GeneratedBookCover(title: modernBookTitle, author: modernBookAuthor)
            }
        }
        .frame(
            width: DSLayout.readerModernCoverButtonSize,
            height: DSLayout.readerModernCoverButtonSize
        )
        .clipShape(Circle())
        // A hairline keeps a pale cover from dissolving into a pale page.
        .overlay(Circle().stroke(modernPalette.topIcon.opacity(0.25), lineWidth: 0.5))
        .contentShape(Circle())
    }

    var modernBottomBar: some View {
        ReaderModernBottomControlBar(
            readerTheme: readerTheme,
            overlayContentMaxWidth: overlayContentMaxWidth,
            canGoPrevChapter: canGoPrevChapter,
            canGoNextChapter: canGoNextChapter,
            progressText: readerProgressText,
            chapterSliderProgressValue: { chapterSliderProgressValue() },
            applyChapterSliderProgress: { await applyChapterSliderProgress($0) },
            chapterTitleForProgress: { chapterTitle(forProgress: $0).converted(to: settings.textConversion) },
            isCurrentPageBookmarked: isCurrentPageBookmarked,
            onPrevChapter: { jumpToChapter(currentChapterIndex - 1) },
            onNextChapter: { jumpToChapter(currentChapterIndex + 1) },
            onOpenTOC: { showTOC = true },
            onOpenSettings: { showQuickThemePanel = true },
            onListen: { handleListeningAction() },
            onToggleDarkMode: { toggleReaderDarkMode() },
            onOpenBookmarks: { showBookmarkList = true },
            onToggleBookmark: { toggleCurrentPageBookmark() },
            moreActions: settings.visibleReaderSecondaryActions(readerMoreActions),
            sourceActions: readerSourceDebugActions
        )
    }

    var modernBookCard: some View {
        ReaderModernBookCard(
            coverImage: modernCoverImage,
            bookTitle: modernBookTitle,
            author: modernBookAuthor,
            formatText: modernFormatText,
            progressText: modernChapterProgressText,
            // Reversed: the list is built most-specific-first (下載 … 刷新) and reads
            // better the other way round.
            // `visibleReaderSecondaryActions` then drops whatever 自定義 switched off.
            actions: settings.visibleReaderSecondaryActions(readerSecondaryActions.reversed()).map { action in
                // Every one of these opens its own sheet, and iOS won't present a modal from
                // a popover that is still up — nor from one that is still dismissing, which
                // is why running the action in the same turn as `showModernBookCard = false`
                // left 聽書 (then in the card) dead: the card slid back into the thumbnail and
                // no panel came up.
                ReaderSecondaryAction(id: action.id, icon: action.icon, label: action.label, isLocked: action.isLocked) {
                    closeModernBookCard(opening: .secondary(action.id))
                }
            },
            palette: modernPalette,
            // `ReaderBookSearchView` is a sheet too.
            onOpenSearch: { closeModernBookCard(opening: .search) },
            onOpenDetail: book == nil ? nil : { closeModernBookCard(opening: .bookDetail) }
        )
    }

    /// Closes the book card for one of its actions; the popover's real dismissal opens
    /// `route` (`presentDeferredModernBookCardRoute`).
    ///
    /// Without animation. Animated, the card looks gone in ~0.4 s but UIKit finishes the
    /// dismissal only ~1.2 s in, and the page waited for that: ~1.45 s from the tap to
    /// its first frame. Closed in place, the dismissal finishes in the same turn and the
    /// page starts ~0.24 s after the tap, still sliding up as usual (iOS 27.2 simulator).
    /// iOS 26.5 ignores the request: the popover still dismisses animated and finishes
    /// ~0.9 s after the tap, the same as without it, and the page still opens then.
    /// The wait for the real dismissal stays: asked for in the same turn, the page was
    /// dropped even with the card closed in place, unless it lost its own animation too.
    private func closeModernBookCard(opening route: ReaderModernBookCardRoute) {
        modernBookCardPresentation.select(route)
        withTransaction(\.disablesAnimations, true) {
            showModernBookCard = false
        }
    }

    /// Opens the book card from the cover or 書名.
    ///
    /// After the card closes, `showModernBookCard` stays true until UIKit finishes the
    /// popover's dismissal — ~1.2 s after the card starts closing, ~0.8 s after it looks
    /// gone (iOS 27.2) — so setting it again in that window changed nothing and the tap
    /// was lost: the cover looked dead. The tap is kept instead and the card opens again
    /// from that same real dismissal. While the card is open its dimming view takes every
    /// tap, so the flag being set here can only mean that tail. An action the card is
    /// already on its way to open wins over reopening it.
    func openModernBookCard() {
        guard showModernBookCard else {
            showModernBookCard = true
            return
        }
        if modernBookCardPresentation.pendingRoute == nil {
            modernBookCardPresentation.select(.reopen)
        }
    }

    /// Opens whatever the 現代 book card was asked for, once the popover is actually gone.
    func presentDeferredModernBookCardRoute() {
        guard let route = modernBookCardPresentation.consumeAfterDismissal() else { return }
        switch route {
        case .reopen:
            showModernBookCard = true
        case .bookDetail:
            openWorkDetail()
        case .secondary(let id):
            readerSecondaryActions.first { $0.id == id }?.action()
        case .search:
            bookSearchRoute = ReaderBookSearchRoute()
        }
    }

    var modernBookTitle: String {
        book?.title.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    var modernBookAuthor: String {
        book?.author.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// The title capsule's second line: where the book is read from (`BookOriginName`).
    var modernSourceText: String {
        guard let book else { return "" }
        return BookOriginName.of(book)
    }

    /// The 格式 chip. Online books resolve to `.html` internally, which is true but
    /// meaningless to a reader, so they get 「線上」 instead of "HTML".
    var modernFormatText: String {
        guard let book else { return "" }
        return book.displayFormatLabel
    }

    /// "current chapter / total chapters" — the 進度 chip in the book card. Chapters,
    /// not pages: pages shift as chapters load, chapter position doesn't. Counted in 目錄
    /// entries, as 目錄 lists them: an EPUB's spine index counts files, not those entries.
    /// A position before the first entry (a cover) is 0.
    var modernChapterProgressText: String {
        guard !chapters.isEmpty else { return "" }
        let current = chapters.firstIndex { $0.id == currentTOCChapterID }.map { $0 + 1 } ?? 0
        return "\(current) / \(chapters.count)"
    }

    /// Reads the book's cover off disk for the top bar's cover button. Same file the TTS
    /// now-playing artwork uses; kept in `modernCoverImage` so neither the top bar nor
    /// the book card decodes it during layout.
    func loadModernCoverImage() {
        guard let coverPath = book?.coverImagePath else {
            modernCoverImage = nil
            return
        }
        modernCoverImage = loadTOCStyleCoverImage(filename: coverPath)
    }

    /// The book card's actions. 聽書 is not one of them — it is in the bottom bar — and
    /// the AI ones are in 更多 (`readerMoreActions`).
    var readerSecondaryActions: [ReaderSecondaryAction] {
        var actions: [ReaderSecondaryAction] = []

        if book?.isOnline == true {
            actions.append(
                ReaderSecondaryAction(
                    id: .download,
                    icon: downloadButtonIcon,
                    label: localized("下載"),
                    action: { handleDownloadAction() }
                )
            )
        }

        if canChangeModernSource {
            actions.append(
                ReaderSecondaryAction(
                    id: .changeSource,
                    icon: "arrow.left.and.right",
                    label: localized("換源"),
                    action: { showChangeSourceSheet = true }
                )
            )
        }

        if let source = readerSource,
           !source.loginUrl.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            actions.append(
                ReaderSecondaryAction(
                    id: .sourceLogin,
                    icon: "person.crop.circle",
                    label: localized("來源配置登入"),
                    action: { sourceLoginTarget = source }
                )
            )
        }

        if currentOnlineChapter != nil {
            actions.append(
                ReaderSecondaryAction(
                    id: .openWebPage,
                    icon: "globe",
                    label: localized("開啟網頁"),
                    action: { openCurrentChapterWebPage() }
                )
            )
        }

        if SourceCallBackService.showsCustomButton(readerSource) {
            actions.append(
                ReaderSecondaryAction(
                    id: .sourceCustomButton,
                    icon: "hand.tap",
                    label: localized("自訂按鈕"),
                    action: { runSourceCustomButton() }
                )
            )
        }

        if !(book?.onlineChapters?.isEmpty ?? true) {
            actions.append(
                ReaderSecondaryAction(
                    id: .refresh,
                    icon: "arrow.clockwise",
                    label: localized("刷新"),
                    action: { refreshCurrentChapter() }
                )
            )
        }

        return actions
    }

    /// AI 助手 and AI 翻譯, which 更多 in the bottom bar lists under 書籤.
    var readerMoreActions: [ReaderSecondaryAction] {
        // Shown whatever the AI settings are: hiding it when unconfigured would leave a
        // reader with no way to discover the feature exists. The panel itself explains what
        // to fill in. Without Pro both are marked and open the paywall.
        let aiLocked = !readerPremiumVisibility.allowsAI
        var actions = [
            ReaderSecondaryAction(
                id: .aiAssistant,
                icon: "sparkles",
                label: localized("AI 助手"),
                isLocked: aiLocked,
                action: { openAIAssistant() }
            )
        ]

        // 整章翻譯 lays translations into reflowed text; a fixed-layout page has none.
        if !isFixedLayoutEPUB {
            actions.append(
                ReaderSecondaryAction(
                    id: .translation,
                    icon: "translate",
                    label: localized("AI 翻譯"),
                    isLocked: aiLocked,
                    action: { openTranslationSheet() }
                )
            )
        }

        return actions
    }

    var currentOnlineChapter: OnlineChapterRef? {
        guard let book, book.isOnline, let chapters = book.onlineChapters,
              chapters.indices.contains(currentChapterIndex) else { return nil }
        return chapters[currentChapterIndex]
    }

    /// 開啟網頁: the current chapter's page, with its source's headers and cookies
    /// (`SourceWebPage.open`).
    func openCurrentChapterWebPage() {
        guard let book, let chapter = currentOnlineChapter else { return }
        let source = book.bookSourceId.flatMap { id in
            BookSourceStore.shared.source(id: id)
        }
        SourceWebPage.open(chapter.url, title: chapter.title, source: source)
    }

    /// 複製正文網址 and 調試正文, a group of their own in 更多 (`ReaderSourceDebugActions`).
    var readerSourceDebugActions: [ReaderSecondaryAction] {
        let source = readerSource
        let chapterURL = currentOnlineChapter?.url
        return ReaderSourceDebugActions.ids(chapterURL: chapterURL, hasSource: source != nil).compactMap { id in
            guard let source, let chapterURL else { return nil }
            switch id {
            case .copyChapterURL:
                return ReaderSecondaryAction(id: id, icon: "link", label: localized("複製正文網址")) {
                    SourceWebPage.copy(chapterURL)
                }
            case .debugContent:
                return ReaderSecondaryAction(id: id, icon: "ladybug", label: localized("調試正文")) {
                    contentDebugTarget = ReaderContentDebugTarget(source: source, chapterURL: chapterURL)
                }
            default:
                return nil
            }
        }
    }

    /// AI 助手, or the paywall without Pro.
    func openAIAssistant() {
        guard readerPremiumVisibility.allowsAI else {
            paywallFeature = .aiReading
            return
        }
        aiAssistantRoute = ReaderAIAssistantRoute()
    }

    /// 整章翻譯's sheet, or the paywall without Pro.
    func openTranslationSheet() {
        guard readerPremiumVisibility.allowsAI else {
            paywallFeature = .aiReading
            return
        }
        showTranslationSheet = true
    }

    /// The close button. A book not on the shelf is offered to it by the page the reader closes
    /// onto (`readerShelvePrompt`), which a swipe back reaches too.
    func closeReader() {
        dismissReaderPresentation()
    }

    /// All pushed-reader exits must pass through the coordinator so the custom close
    /// animator, UIKit stack, and retained reader state agree.
    func dismissReaderPresentation() {
        // Only the chapter on screen was worth translating; what finished is kept.
        AIChapterTranslationService.shared.cancel(book: bookId)
        if let navigator = readerNavigator {
            // endRead goes out from the coordinator's close (`readerClosingHandler`), which a
            // swipe back reaches too.
            navigator.close()
        } else {
            notifySourceEndRead()
            presentationMode.wrappedValue.dismiss()
        }
    }

    var quickPageTurnOption: ReaderQuickPageTurnOption {
        if settings.scrollMode {
            return .scroll
        }
        switch settings.pageTurnStyle {
        case .slide: return .slide
        case .cover: return .cover
        case .curl: return .curl
        case .ripple: return .ripple
        case .none: return .fastFade
        }
    }

    func applyQuickPageTurnOption(_ option: ReaderQuickPageTurnOption) {
        switch option {
        case .slide:
            settings.scrollMode = false
            settings.pageTurnStyle = .slide
        case .cover:
            settings.scrollMode = false
            settings.pageTurnStyle = .cover
        case .curl:
            settings.scrollMode = false
            settings.pageTurnStyle = .curl
        case .ripple:
            settings.scrollMode = false
            settings.pageTurnStyle = .ripple
        case .fastFade:
            settings.scrollMode = false
            settings.pageTurnStyle = .none
        case .scroll:
            settings.scrollMode = true
        }
    }

    func ttsJumpPromptView(alignment: Alignment) -> some View {
        HStack(spacing: 8) {
            Button {
                jumpBackToTTSChapter()
            } label: {
                Label(localized("原進度"), systemImage: "arrow.uturn.backward")
                    .font(DSFont.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            .buttonStyle(.borderless)

            Divider()
                .frame(height: 18)
                .overlay(Color.white.opacity(0.18))

            Button {
                startTTSFromPromptChapter()
            } label: {
                Label(localized("從本章開始聽"), systemImage: "headphones")
                    .font(DSFont.subheadline.weight(.semibold))
                    .lineLimit(1)
            }
            .buttonStyle(.borderless)
        }
        .foregroundColor(.white)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.black.opacity(0.48), in: Capsule())
        .frame(maxWidth: 520, alignment: alignment)
        .accessibilityLabel(ttsJumpPromptMessage)
    }

    var ttsJumpPromptCollapsedBottomPadding: CGFloat {
        let estimatedPromptHeight: CGFloat = 36
        return footerBandBottomPadding(forHeight: estimatedPromptHeight)
    }

    /// The bottom padding that centres a floating control `height` tall on the page's footer
    /// band, so with the chrome down it covers the band rather than the page's last lines.
    func footerBandBottomPadding(forHeight height: CGFloat) -> CGFloat {
        let footerBandBottomFromBottom = max(
            0,
            readerConfig.footerBottomPadding
        )
        let footerBandCenterFromBottom = footerBandBottomFromBottom
            + ReaderLayoutMetrics.footerHeight / 2
        return max(8, footerBandCenterFromBottom - height / 2)
    }

    var ttsJumpPromptMessage: String {
        guard let ttsChapterIndex, spineChapters.indices.contains(ttsChapterIndex) else {
            return localized("你已移到其他章節，可以選擇回到正在朗讀的位置，或從目前章節重新開始。")
        }
        return String(
            format: localized("聽書仍在「%@」，可以選擇回去，或改從目前章節開始。"),
            chapterTitle(forSpineIndex: ttsChapterIndex).converted(to: settings.textConversion)
        )
    }

}

/// The title capsule: a tap is the button's action, a long press is `onLongPress`.
/// Primitive, so the two cannot both fire — a long-press gesture added to a plain
/// button would still open the book card on the release that ends it. Same reason as
/// 外觀's theme tiles.
///
/// It draws its own Liquid Glass because a `.principal` toolbar item is the bar's
/// title view and never gets the treatment on its own. Before iOS 26 there is no
/// glass: the bar's background is behind it, as behind the buttons beside it
/// (`readerTopBarBackground`).
private struct ReaderTitleCapsuleButtonStyle: PrimitiveButtonStyle {
    /// Nil when there is nothing to do on a long press.
    let onLongPress: (() -> Void)?

    func makeBody(configuration: Configuration) -> some View {
        ReaderTitleCapsuleButtonBody(configuration: configuration, onLongPress: onLongPress)
    }
}

private struct ReaderTitleCapsuleButtonBody: View {
    let configuration: PrimitiveButtonStyleConfiguration
    let onLongPress: (() -> Void)?

    var body: some View {
        let capsule = configuration.label
            .padding(.horizontal, DSSpacing.lg)
            .frame(minHeight: DSLayout.minimumTapTarget)
            .contentShape(Capsule())
            .titleCapsuleGlass()
        if let onLongPress {
            if #available(iOS 18.0, *) {
                // One gesture with the long press first, so exactly one of the two can win.
                // `.onTapGesture` plus `.onLongPressGesture` stacked as two modifiers gave the
                // inner tap precedence: a hold never reached the long press, and lifting the
                // finger still counted as a tap, so holding the capsule opened the book card.
                capsule.gesture(
                    LongPressGesture()
                        .exclusively(before: TapGesture())
                        .onEnded { gesture in
                            switch gesture {
                            case .first: onLongPress()
                            case .second: configuration.trigger()
                            }
                        }
                )
            } else {
                // iOS 17: the exclusive gesture above never ends in its tap here — on 17.5 a
                // tap on the capsule reached the app and opened nothing. iOS 17 keeps the two
                // stacked gestures 外觀's theme tiles use. Delete this branch once the
                // deployment target is iOS 18.
                capsule
                    .onTapGesture { configuration.trigger() }
                    .onLongPressGesture(minimumDuration: 0.5, perform: onLongPress)
            }
        } else {
            capsule.onTapGesture { configuration.trigger() }
        }
    }
}

extension View {
    /// What the reading menu's top bar stands on, in the reader theme's appearance.
    ///
    /// From iOS 26 each control carries its own glass, so the bar has no background. Older
    /// systems draw the controls bare, and with the background hidden there too the page's
    /// text ran through 書名, the source and 返回 (FB-299): they get the material the
    /// bottom bar's capsules are made of there (`FrostedGlassBackground`). The bar's default
    /// background is near white over a coloured page and did not match them. Inline, because
    /// a reader opened full screen (iPad) otherwise keeps an empty large-title row, 52pt of
    /// background over the page's first lines.
    @ViewBuilder
    func readerTopBarBackground(_ colorScheme: ColorScheme) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            toolbarBackground(.hidden, for: .navigationBar)
                .toolbarColorScheme(colorScheme, for: .navigationBar)
        } else {
            toolbarBackground(.regularMaterial, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
                .toolbarColorScheme(colorScheme, for: .navigationBar)
                .navigationBarTitleDisplayMode(.inline)
        }
        #else
        toolbarBackground(.regularMaterial, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbarColorScheme(colorScheme, for: .navigationBar)
            .navigationBarTitleDisplayMode(.inline)
        #endif
    }
}

private extension View {
    @ViewBuilder
    func titleCapsuleGlass() -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            glassEffect(.regular.interactive(), in: Capsule())
        } else {
            self
        }
        #else
        self
        #endif
    }
}
