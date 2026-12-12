import SwiftUI
import UIKit

// MARK: - Design System: Color Tokens

enum DSColor {
    // ── Brand ──
    /// Primary accent (buttons, links, selected state)
    static let accent = Color.accentColor
    /// Success state
    static let success = Color.green
    /// Warning state
    static let warning = Color.orange
    /// Destructive / delete
    static let destructive = Color.red
    /// 回饋中心's 需要你補充資訊 badge: a request, set apart from 排隊中's warning orange.
    static let feedbackNeedsInfo = Color(uiColor: .systemTeal)
    /// A swipe action's fill, for an action that is not destructive and has no colour of its
    /// own: the system blue, whatever the theme. The system draws a swipe action's symbol and
    /// title white and gives no way to change them — `.tint` is its only documented lever — so
    /// the fill cannot follow the accent: an imported pack's near-white accent put white on
    /// F5F5F5 at 1.09 (feedback #77; maintainer's call, 2026-10-26).
    static let swipeAction = Color(uiColor: .systemBlue)

    // ── Custom explore layouts ──
    /// Each layout's hue on its tile in 新增元件, one per layout.
    static let layoutFeaturedCards = Color(uiColor: .systemBlue)
    static let layoutRanking = Color(uiColor: .systemTeal)
    static let layoutGrid = Color(uiColor: .systemGreen)
    static let layoutCarousel = Color(uiColor: .systemCyan)
    static let layoutPagedRanking = Color(uiColor: .systemIndigo)
    static let layoutMultiCategoryRanking = Color(uiColor: .systemOrange)
    static let layoutWaterfall = Color(uiColor: .systemPink)

    // ── Text ──
    // Themed the same way the surfaces below are: an appearance theme (or an
    // imported appearance pack) may author all three levels, and anything that
    // does not resolves to the exact system label colors it used before —
    // `Color.primary` is `.label` and `Color.secondary` is `.secondaryLabel`, so
    // a theme without text colors paints identically to the old constants.
    // Each is made once, like the `DSUIColor` it wraps (see there).
    /// Primary text (auto-adapts to light/dark mode)
    static let textPrimary = Color(uiColor: DSUIColor.textPrimary)
    /// Text on an accent fill (`DSColor.accent`): white, or black where the accent is too
    /// light for white — see `OnAccentTextStyle`.
    static let textOnAccent = OnAccentTextStyle()
    /// Text on a strong fill whose colour does not follow the theme's accent: the rank
    /// badges, the destructive count, a cover's tint, a photo or the dim over one.
    static let textOnFixedFill = Color.white
    /// Behind a video's picture, letterbox included: black in every theme, as every player's.
    static let videoPlayerBackground = Color.black
    /// The dim under the video player's controls, so white controls read over any picture.
    static let videoControlScrim = Color.black.opacity(0.55)

    // ── Audiobook player (Apple Books' audiobook player, measured on its 2026-11-05 recording) ──
    // White over the cover's colour, at the strengths the recording's pixels give on its ground.
    /// The book's title, play / pause and the active sleep timer's countdown.
    static let audiobookPlayerPrimary = Color.white
    /// The author line.
    static let audiobookPlayerSecondary = Color.white.opacity(0.75)
    /// 「1倍」, the skip buttons, the moon, the speakers and AirPlay.
    static let audiobookPlayerControl = Color.white.opacity(0.8)
    /// The times and the chapter's title under the timeline.
    static let audiobookPlayerTertiary = Color.white.opacity(0.4)
    /// The played part of the timeline and of the volume.
    static let audiobookPlayerTrackFill = Color.white.opacity(0.85)
    /// The rest of the timeline and of the volume.
    static let audiobookPlayerTrack = Color.white.opacity(0.3)
    /// The ••• disc and the pill beside it.
    static let audiobookPlayerChip = Color.white.opacity(0.2)
    /// The grabber at the top of the page.
    static let audiobookPlayerGrabber = Color.white.opacity(0.5)
    /// The `+0:15` bubble a skip leaves over the timeline.
    static let audiobookPlayerSkipBubble = Color.black.opacity(0.35)
    /// The cover's shadow on the ground.
    static let audiobookPlayerCoverShadow = Color.black.opacity(0.35)
    /// The now-playing bar's 加入書架 pill: Apple Books' price pill, ink on paper — black in
    /// the light, white in the dark.
    static var nowPlayingPillFill: Color { Color(uiColor: .label) }
    static var nowPlayingPillText: Color { Color(uiColor: .systemBackground) }
    /// `DSUIColor.nowPlayingBarControl`.
    static var nowPlayingBarControl: Color { Color(uiColor: DSUIColor.nowPlayingBarControl) }
    /// The glow round 「1.5倍」 while the speed is not 1, and round the moon while a sleep
    /// timer runs: Apple Books lights a control that is changing playback.
    static let audiobookPlayerActiveGlow = Color.white.opacity(0.5)
    /// The speed popover's preset discs, and the chosen one with its dark 「1.5倍」.
    static let audiobookSpeedPresetFill = Color.white.opacity(0.15)
    static let audiobookSpeedSelectedFill = Color.white.opacity(0.75)
    static let audiobookSpeedSelectedText = Color.black.opacity(0.55)
    /// The least contrast white text on an accent fill may have before it turns black:
    /// WCAG's floor for UI components and large text (user's call, 2026-10-25). Blue and
    /// violet accents keep white; 琥珀金, 苔原綠's derived dark accent and the near-white
    /// accents imported packs bring take black (feedback #77).
    static let onAccentMinimumWhiteContrast = 3.0

    /// Whether text on a fill of `accent` is black rather than white.
    static func prefersDarkText(onAccent accent: CoverTint.RGB) -> Bool {
        // Resolved colours can be extended-range; luminance is defined on 0...1.
        let clamped = CoverTint.RGB(
            red: min(max(accent.red, 0), 1),
            green: min(max(accent.green, 0), 1),
            blue: min(max(accent.blue, 0), 1)
        )
        return CoverTint.contrastWithWhite(clamped) < onAccentMinimumWhiteContrast
    }
    /// 精簡閱讀卡片's ground until its cover's colour is known: dark enough for white text.
    static let coverTintPlaceholder = CoverTint.placeholder.color
    /// Secondary text (captions, subtitles)
    static let textSecondary = Color(uiColor: DSUIColor.textSecondary)
    /// Third-level text (footnotes, metadata) — the level iOS calls `tertiaryLabel`.
    static let textTertiary = Color(uiColor: DSUIColor.textTertiary)
    /// Disabled text — 弱文字, the level iOS gives tertiary content. This was
    /// `Color.secondary` at half opacity: the same 30% of the label colour that
    /// `tertiaryLabel` is, so a theme without text colours draws exactly what it did.
    static let textDisabled = textTertiary

    // ── Background ──
    // When an app appearance theme is active these retint the whole app; with
    // no theme (classic) they resolve to the exact system colors as before.
    /// Page background
    static let background = Color(uiColor: DSUIColor.background)
    /// Group / card background
    static let surface = Color(uiColor: DSUIColor.surface)
    /// Tertiary background (nested groups)
    static let surfaceTertiary = Color(uiColor: DSUIColor.surfaceTertiary)
    /// Grouped content background
    static let groupedBackground = Color(uiColor: DSUIColor.groupedBackground)
    /// The dim over the store behind the public-library card carousel.
    static let cardCarouselDim = Color.black
    /// A carousel card's primary action, white with black text in every card colour
    /// and appearance, as Apple Books' 取得.
    static let cardPrimaryActionFill = Color.white
    static let cardPrimaryActionLabel = Color.black
    /// A card that sits quietly on the page, as Apple Books' store draws a reader's review: a
    /// translucent system fill, so it differs from whatever page background a theme paints.
    static let quietCardFill = Color(uiColor: .tertiarySystemFill)
    /// Neutral gray fill for controls that must not inherit an appearance-theme tint.
    static let neutralControlFill = Color(uiColor: DSUIColor.neutralControlFill)
    /// Pressed-state fill layered inside `neutralControlFill` controls (pre-iOS 26 fallback).
    static let neutralControlPressedFill = Color(uiColor: .systemGray3)

    // ── Borders & Separators ──
    /// Thin separator
    static let separator = Color(uiColor: DSUIColor.separator)
    /// Light border
    static let border = Color(uiColor: DSUIColor.border)

    // ── Functional ──
    /// Light label / selected background
    static let accentLight = Color.accentColor.opacity(0.08)
    /// Over a comment's last picture thumbnail, under the count of the ones not shown.
    static let commentImageMoreScrim = Color.black.opacity(0.45)
    /// That count.
    static let commentImageMoreText = Color.white
    /// Card shadow
    static let shadow = Color.black.opacity(0.05)
    /// Drop shadow under a hero book cover. Deeper than `shadow` because the
    /// cover has to lift off a blurred wash of itself rather than a flat card.
    /// Decorative only — it carries no state, so it may go unnoticed against a
    /// dark backdrop without costing the user anything.
    static let coverHeroShadow = Color.black.opacity(0.3)
    /// Shadow under a detail page's cover (Editorial Minimalism, 2026-10-12): a light
    /// lift, as Apple Books draws its book page, not the deep drop `coverHeroShadow` gives.
    static let bookDetailCoverShadow = Color.black.opacity(0.16)
    /// Shadow under a cover in the 搜索 page's lists: the short, soft shadow Apple Books'
    /// search draws under each cover, measured off its screenshots. Decorative, like
    /// `coverHeroShadow`.
    static let searchListCoverShadow = Color.black.opacity(0.35)
    /// Selected highlight
    static let highlight = Color.accentColor.opacity(0.15)
    /// The 全書搜尋 hit washed on the reading page — the browser layout's read-aloud yellow,
    /// a little stronger, so it reads on white, sepia and black pages alike.
    static let readerSearchHit = Color(uiColor: DSUIColor.readerSearchHit)

    /// Shadow under an app icon shown in the app.
    static let appIconShadow = Color.black.opacity(0.12)

    /// A site with no icon on the browser's start page: its first letter, white on grey,
    /// as Safari draws one. The tile is decorative — the site's name sits under it.
    static let browserMonogramFill = Color(uiColor: .systemGray2)
    static let browserMonogramForeground = Color.white
    /// A 首頁配置 without a photo: the first letter of its name, white on grey, the same tile.
    static let homeConfigurationMonogramFill = Color(uiColor: .systemGray2)
    static let homeConfigurationMonogramForeground = Color.white
    /// 編輯首頁's frame round a section, the section drawn on it as on the home: a grey a step
    /// darker than the page, as the maintainer's reference (2026-10-27), so a white card in the
    /// section stands apart from it. A system fill, so a theme's page background shows through;
    /// a darker one in dark mode, where the lighter one is a card's own #1C1C1E.
    static let homeEditorFrame = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? .systemFill : .tertiarySystemFill
    })
    /// What a section of 探索's home deepens to at its foot, from nothing at its head, so each
    /// section stands apart from the next (maintainer, 2026-11-14, after Apple Books' store: its
    /// sections run #FEFEFE to #EEEEEE, measured from a recording). Laid over the page, so a
    /// theme's page colour or picture shows through. Dark has no reference: a lightening of the
    /// same perceived step (L* about 6).
    static let homeSectionShade = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.07) : UIColor(white: 0, alpha: 0.065)
    })

    /// Ring and check of the selection mark on a shelf cover — white, as Apple Books
    /// draws it, whatever the cover and appearance.
    static let coverSelectionMarkForeground = Color.white
    /// Disc inside a selected cover's mark, behind the white check.
    static let coverSelectionMarkFill = Color.black
    /// Soft halo behind the mark, so the white ring still reads on a white cover.
    static let coverSelectionMarkShadow = Color.black.opacity(0.35)

    /// Confetti for the moment Pro unlocks: the accent leads, system colors around it,
    /// so it follows the app theme and reads in light and dark.
    static let celebration: [Color] = [
        Color.accentColor, Color.pink, Color.orange, Color.yellow, Color.green, Color.teal, Color.purple,
    ]

    // ── Book Cover Gradient Palette ──
    static let coverGradients: [[Color]] = [
        [Color(red: 0.2, green: 0.3, blue: 0.7), Color(red: 0.1, green: 0.6, blue: 0.8)],
        [Color(red: 0.6, green: 0.1, blue: 0.1), Color(red: 0.9, green: 0.4, blue: 0.1)],
        [Color(red: 0.1, green: 0.4, blue: 0.2), Color(red: 0.3, green: 0.7, blue: 0.4)],
        [Color(red: 0.4, green: 0.0, blue: 0.5), Color(red: 0.7, green: 0.2, blue: 0.6)],
        [Color(red: 0.1, green: 0.1, blue: 0.15), Color(red: 0.3, green: 0.3, blue: 0.5)],
    ]

    /// Under a 大圖卡片's white name on the reader's photo: the photo darkened towards the card's
    /// foot, so the name reads on any picture. Fixed, in dark mode too.
    static let photoNameScrim = Color.black.opacity(0.55)

    /// 分類卡's designed faces (maintainer, 2026-10-27: 「根據分類作默認的圖片設計」), after Apple
    /// Books' category cards: a ground, and the drawing on it in a light tint of the ground's hue.
    /// Every ground holds the card's white name at 5.8:1 or more. Fixed, in dark mode too, as a
    /// cover is. Rose, coral, plum, indigo, slate, teal, forest, amber.
    static let categoryArtPalette: [(ground: Color, art: Color)] = [
        (Color(red: 0xA2 / 255, green: 0x3B / 255, blue: 0x72 / 255), Color(red: 0xF2 / 255, green: 0xA7 / 255, blue: 0xCF / 255)),
        (Color(red: 0xB2 / 255, green: 0x3A / 255, blue: 0x48 / 255), Color(red: 0xF4 / 255, green: 0xA3 / 255, blue: 0xA8 / 255)),
        (Color(red: 0x7B / 255, green: 0x3F / 255, blue: 0x8C / 255), Color(red: 0xD9 / 255, green: 0xB8 / 255, blue: 0xE3 / 255)),
        (Color(red: 0x3F / 255, green: 0x4C / 255, blue: 0x9A / 255), Color(red: 0xA9 / 255, green: 0xB6 / 255, blue: 0xF2 / 255)),
        (Color(red: 0x2E / 255, green: 0x5E / 255, blue: 0x8C / 255), Color(red: 0x9C / 255, green: 0xC7 / 255, blue: 0xEE / 255)),
        (Color(red: 0x1F / 255, green: 0x6F / 255, blue: 0x6B / 255), Color(red: 0x8F / 255, green: 0xD3 / 255, blue: 0xCB / 255)),
        (Color(red: 0x2F / 255, green: 0x6B / 255, blue: 0x3A / 255), Color(red: 0xA6 / 255, green: 0xD9 / 255, blue: 0xA0 / 255)),
        (Color(red: 0x8A / 255, green: 0x4B / 255, blue: 0x12 / 255), Color(red: 0xF2 / 255, green: 0xB8 / 255, blue: 0x72 / 255)),
    ]

    // ── Search Engine Brand Colors ──
    static let brandBaidu = Color(red: 0.1, green: 0.4, blue: 0.9)
    static let brandBing = Color(red: 0.0, green: 0.5, blue: 0.7)
}

/// `DSColor`'s tokens that follow the appearance, as the dynamic `UIColor`s the SwiftUI
/// ones wrap. UIKit takes these — never `UIColor(DSColor.x)` for any of them.
///
/// On iOS 17, `UIColor(_:)` does not hand back the `UIColor` a `Color(uiColor:)` holds: it
/// returns a new colour. Resolved away from a SwiftUI-hosted view, that colour asks the held
/// one for light at standard contrast, whatever it is asked to resolve in. Measured
/// 2026-10-26 on iOS 17.5; iOS 18.6 and 27 hand back the colour itself.
/// - Traits built by hand — `UITraitCollection(userInterfaceStyle: .dark)`, or a builder
///   setting the style and `AppThemesTrait` — reach the held colour as light, standard
///   contrast. The battery SVG preview resolved `UIColor(DSColor.textPrimary)` this way.
/// - In a plain UIKit window in dark, with no SwiftUI host, a view given
///   `UIColor(DSColor.groupedBackground)` drew 242,242,247, and `textPrimary` drew black.
///
/// Inside a SwiftUI-hosted view, where SwiftUI's environment travels in the traits, these
/// tokens have not been measured. The accent there resolves right (below).
///
/// The accent and `highlight` are left out on purpose: UIKit inside a SwiftUI view takes
/// `UIColor(DSColor.accent)`, which resolves from the environment SwiftUI hands that view —
/// theme, a screen's own `.accentColor`, dark, Increase Contrast — as its SwiftUI neighbours
/// do. iOS 17 resolves it from the SwiftUI environment in the view's traits; iOS 27 hands
/// back `UITintColor`, the view's `tintColor`, which SwiftUI sets. Measured 2026-10-26 in a
/// dark window on iOS 17.5 and 27: the 簡介 link, the iOS 17 search selection and the 青空
/// index drew 暮色橙's dark accent and the dark system blue (`UIKitAccentTests`). Only away
/// from a hosted view — an image renderer, traits built by hand — does it come out the
/// light system blue on iOS 17 and miss the theme; `UIColor.tintColor` gives the system
/// accent there.
///
/// Each themed colour is made once. A dynamic `UIColor` equals only itself, so one made per
/// read handed every body a colour SwiftUI took for a change: on 來源配置管理, a body that ran
/// as the keyboard went down redrew 全選 and 反選 apart from their row, the text on its own
/// path and 反選's clipped by its button (FB-303 follow-up, measured on iOS 27.2).
enum DSUIColor {
    /// `DSColor.textPrimary`.
    static let textPrimary = themedText(\.primary, fallback: .label)
    /// `DSColor.textSecondary`.
    static let textSecondary = themedText(\.secondary, fallback: .secondaryLabel)
    /// `DSColor.textTertiary`.
    static let textTertiary = themedText(\.tertiary, fallback: .tertiaryLabel)

    /// `DSColor.background`.
    static let background = themed(\.appPageBackground, fallback: .systemBackground)
    /// `DSColor.surface`.
    static let surface = themed(\.appCardBackground, fallback: .secondarySystemGroupedBackground)
    /// `DSColor.surfaceTertiary`.
    static let surfaceTertiary = themed(\.appSecondaryBackground, fallback: .tertiarySystemBackground)
    /// `DSColor.groupedBackground`.
    static let groupedBackground = themed(\.appPageBackground, fallback: .systemGroupedBackground)
    /// `DSColor.neutralControlFill`.
    static let neutralControlFill = UIColor.systemGray5

    /// `DSColor.separator`.
    static let separator = themed(\.appSeparator, fallback: .separator)
    /// `DSColor.border`.
    static let border = themed(\.appBorder, fallback: .systemGray4)

    /// `DSColor.readerSearchHit`.
    static let readerSearchHit = UIColor.systemYellow.withAlphaComponent(0.4)

    /// A 段評 bubble the site marks hot: the app's own bubbles, and a style's empty emphasis
    /// slot. One fixed colour, as it is baked into the bubble's picture on a day or a night page.
    static let commentBubbleHot = UIColor(red: 0xF0 / 255.0, green: 0x60 / 255.0, blue: 0x60 / 255.0, alpha: 1)

    /// The now-playing bar's ⏸ and ⏭: ink like its title, as Apple Books and Apple Music draw
    /// them, never the accent the bar would otherwise take from the window.
    static let nowPlayingBarControl = UIColor.label

    /// Resolves one authored text level as a **dynamic** color, falling back to the
    /// system label for any appearance whose theme did not author the trio. Kept
    /// separate from `themed(_:fallback:)` because text colors are optional on the
    /// preset: a theme opts in, where every theme always has surface colors.
    private static func themedText(
        _ keyPath: KeyPath<AppearanceThemeTextColors, UIColor>,
        fallback: UIColor
    ) -> UIColor {
        UIColor { traits in
            traits[AppThemesTrait.self].theme(for: traits.userInterfaceStyle)?
                .authoredTextColors?[keyPath: keyPath] ?? fallback.resolvedColor(with: traits)
        }
    }

    /// Resolves a themed surface color as a **dynamic** color.
    ///
    /// Both the theme and the light or dark palette are read from the trait collection in
    /// effect when a view actually draws (`AppThemesTrait`), never captured when the
    /// color is made. Captured, the color depended on when things ran: dark mode could
    /// paint light-mode surfaces if a screen re-rendered before `ContentView.body` did,
    /// and a view SwiftUI did not rebuild kept the old theme after a switch.
    ///
    /// - Parameter fallback: the system color for an appearance with no theme (classic),
    ///   or with 默認 whose 背景 is as shipped (`keepsSystemBackgrounds`).
    private static func themed(
        _ keyPath: KeyPath<AppearanceThemePreset, UIColor>,
        fallback: UIColor
    ) -> UIColor {
        UIColor { traits in
            guard let theme = traits[AppThemesTrait.self].theme(for: traits.userInterfaceStyle),
                  !theme.keepsSystemBackgrounds
            else { return fallback.resolvedColor(with: traits) }
            return theme[keyPath: keyPath]
        }
    }
}

/// `DSColor.textOnAccent`: white on the accent, black once the accent is too light for
/// white (`DSColor.prefersDarkText(onAccent:)`).
///
/// It was `Color.white`, and an imported pack whose dark accent is near white drew the
/// selected shelf chip white on white (feedback #77, 玉桂狗). The accent is read from the
/// environment it draws in, the one `Color.accentColor` — and so the fill — resolves
/// from, never from the theme on its own: a view hosted by UIKit (the screenshot prompt,
/// a sheet a presenter puts up) has the theme but not its tint and fills with the
/// system blue, and its text has to answer that blue.
struct OnAccentTextStyle: ShapeStyle {
    func resolve(in environment: EnvironmentValues) -> Color.Resolved {
        let accent = Color.accentColor.resolve(in: environment)
        let rgb = CoverTint.RGB(red: Double(accent.red), green: Double(accent.green), blue: Double(accent.blue))
        return (DSColor.prefersDarkText(onAccent: rgb) ? Color.black : Color.white).resolve(in: environment)
    }
}

// MARK: - Design System: Font Tokens

@MainActor
enum DSFont {
    /// Smallest label (11pt)
    static var caption2: Font { GlobalAppTypography.font(.caption2) }
    /// Small caption (12pt)
    static var caption: Font { GlobalAppTypography.font(.caption) }
    /// Footnote (13pt)
    static var footnote: Font { GlobalAppTypography.font(.footnote) }
    /// Subheadline (15pt)
    static var subheadline: Font { GlobalAppTypography.font(.subheadline) }
    /// Callout (16pt)
    static var callout: Font { GlobalAppTypography.font(.callout) }
    /// Body (17pt)
    static var body: Font { GlobalAppTypography.font(.body) }
    /// Body bold
    static var bodyBold: Font { GlobalAppTypography.font(.body, weight: .semibold) }
    /// Headline (17pt bold)
    static var headline: Font { GlobalAppTypography.font(.headline) }
    /// Title 3 (20pt)
    static var title3: Font { GlobalAppTypography.font(.title3) }
    /// Title 2 (22pt)
    static var title2: Font { GlobalAppTypography.font(.title2) }
    /// Title (28pt)
    static var title: Font { GlobalAppTypography.font(.title) }
    /// Large title (34pt)
    static var largeTitle: Font { GlobalAppTypography.font(.largeTitle) }
    /// A `ContentUnavailableView` title, in the style the view gives it itself, which it
    /// draws over the app's font. Measured 2026-10-28 (`GlobalAppTypographyTests`): Title 2
    /// through iOS 26, Title 3 on iOS 27. The view applies its own weight on top.
    static var unavailableTitle: Font {
        if #available(iOS 27, *) {
            return GlobalAppTypography.font(.title3, weight: .bold)
        }
        return GlobalAppTypography.font(.title2, weight: .bold)
    }
    /// A `ContentUnavailableView` description, in the style the view gives it: Subheadline
    /// through iOS 26, Title 3 on iOS 27 (measured as above).
    static var unavailableDescription: Font {
        if #available(iOS 27, *) {
            return GlobalAppTypography.font(.title3)
        }
        return GlobalAppTypography.font(.subheadline)
    }
    /// A `ContentUnavailableView` action's label: Subheadline, on iOS 17 through 27
    /// (measured as above).
    static var unavailableAction: Font { GlobalAppTypography.font(.subheadline) }
    /// A section title the way Apple Books heads its sections: Title 2 in bold, set in
    /// the system serif (New York). A chosen interface font draws it like any other style.
    static var serifSectionTitle: Font {
        GlobalAppTypography.font(.title2, weight: .bold, systemDesign: .serif)
    }
    /// 分類卡片's list name, as Apple Books' More to Explore sets its categories: Title 3 in
    /// semibold, in the system serif. Chinese and Japanese draw in the system's own face, as
    /// Apple Books' do.
    static var serifCardTitle: Font {
        GlobalAppTypography.font(.title3, weight: .semibold, systemDesign: .serif)
    }
    /// A ranking's place, as Apple Books' Top Charts numbers its books (maintainer, 2026-10-27,
    /// 1:1): Title in regular, in the system serif.
    static var serifChartRank: Font {
        GlobalAppTypography.font(.title, weight: .regular, systemDesign: .serif)
    }
    /// 新手導覽's app name on its welcome page: Large Title in bold, in the system serif.
    static var onboardingAppName: Font {
        GlobalAppTypography.font(.largeTitle, weight: .bold, systemDesign: .serif)
    }
    /// 新手導覽's page titles: Title in bold, in the system serif.
    static var onboardingTitle: Font {
        GlobalAppTypography.font(.title, weight: .bold, systemDesign: .serif)
    }
    /// A book's title in the shelf's list: Subheadline in medium, so it follows the reader's
    /// text size (feedback #110 — it was a fixed 15pt).
    static var bookshelfRowTitle: Font {
        GlobalAppTypography.font(.subheadline, weight: .medium)
    }
    /// A book's title under its cover in the shelf's grid: Footnote in semibold, Caption in
    /// the five-column grid. Both follow the reader's text size.
    static func bookshelfGridTitle(compact: Bool) -> Font {
        GlobalAppTypography.font(compact ? .caption : .footnote, weight: .semibold)
    }

    /// Existing fixed-size UI typography. Monospaced content intentionally
    /// remains system monospaced even when a global interface font is active.
    static func fixed(
        size: CGFloat,
        weight: Font.Weight = .regular,
        design: Font.Design = .default
    ) -> Font {
        GlobalAppTypography.fixedFont(
            size: size,
            weight: weight,
            systemDesign: design
        )
    }

    /// Monospaced font for code, rules, and URLs
    static func monospaced(size: CGFloat = 13) -> Font {
        .system(size: size, design: .monospaced)
    }

    /// Toolbar icon font
    static let toolbarIcon = Font.system(size: 16)
    /// Toolbar large icon
    static let toolbarIconLarge = Font.system(size: 18, weight: .semibold)
}

// MARK: - Design System: Spacing Tokens

enum DSSpacing {
    /// Compact ambient reader information.
    static let readerBarComponentGap: CGFloat = 2
    /// 2pt — between the stacked text lines of a dense row (a ranking's title, author
    /// and intro beside a cover)
    static let xxs: CGFloat = 2
    /// 4pt — extra-small (between compact elements)
    static let xs: CGFloat = 4
    /// 8pt — small (within elements)
    static let sm: CGFloat = 8
    /// 12pt — medium (between elements)
    static let md: CGFloat = 12
    /// 16pt — large (between groups / blocks)
    static let lg: CGFloat = 16
    /// 24pt — extra-large (page padding)
    static let xl: CGFloat = 24
    /// 32pt — maximum (region separation)
    static let xxl: CGFloat = 32
}

// MARK: - Design System: Layout Tokens

enum DSLayout {
    /// Smallest comfortable hit target for any control (HIG default). Reach for
    /// it when a control's own content is shorter than a finger — a bare menu
    /// label, an icon button — rather than relying on the row's padding.
    static let minimumTapTarget: CGFloat = 44
    /// 回饋中心: a picked attachment's square in the form and the composer.
    static let feedbackThumbnailSide: CGFloat = 72
    /// 回饋中心: an attachment's square inside a message bubble.
    static let feedbackBubbleAttachmentSide: CGFloat = 88
    /// 回饋中心: the unread dot before a report's title in 我的回饋.
    static let feedbackUnreadDot: CGFloat = 8
    /// 回饋中心: the status badge's fill, the status colour at this opacity.
    static let feedbackBadgeFillOpacity: Double = 0.15
    /// 回饋中心: the dark disc behind an attachment's remove button, legible on any picture.
    static let feedbackRemoveButtonBackdropOpacity: Double = 0.6
    /// 回饋中心: the info disc at the front of the 問題回報 capsule (截圖後顯示意見回饋入口).
    static let feedbackScreenshotPromptIconSide: CGFloat = 40
    /// Visible width of the tab a tucked-away mini-player leaves on the screen edge. The
    /// tab stays thin so it does not cover text; its hit region is `minimumTapTarget`.
    static let miniPlayerEdgeHandleWidth: CGFloat = 20
    /// Visible height of that edge tab — the mini-player's cover height, so the tab reads
    /// as the same object tucked away.
    static let miniPlayerEdgeHandleHeight: CGFloat = 56
    /// The most a dragged mini-player gives past the edge of where it may rest.
    static let miniPlayerDragMaximumGive: CGFloat = 48

    // ── The app root's now-playing bar (`NowPlayingPopupHost`): LNPopupUI's bar, which sizes
    // itself; these are what Yuedu puts in it.
    /// Height of the bar's 加入書架 pill, Apple Books' price pill.
    static let nowPlayingPillHeight: CGFloat = 28
    /// The width a book without a cover has its title card drawn at for the bar's artwork,
    /// which the bar then scales down: about the bar's own cover, at full size.
    static let nowPlayingArtworkRenderWidth: CGFloat = 64

    // ── Audiobook player: Apple Books' audiobook player, measured from its recording on a
    // 440 × 956 pt phone (maintainer, 2026-11-05: 1:1). Vertical gaps shrink with a shorter
    // window (`audiobookPlayerReferenceHeight`); horizontal positions are fractions of the width.
    static let audiobookPlayerReferenceHeight: CGFloat = 956
    /// A thumbless `ScrubSlider`'s dot before iOS 26, which has no thumbless slider.
    static let scrubSliderLegacyThumbSide: CGFloat = 10
    /// The narrowest a shorter window squeezes the vertical gaps to.
    static let audiobookPlayerMinimumVerticalScale: CGFloat = 0.6
    /// On iPad and in wide windows the page is a phone-wide column.
    static let audiobookPlayerMaximumColumnWidth: CGFloat = 480
    static let audiobookPlayerGrabberSize = CGSize(width: 60, height: 4)
    /// From the safe area's top to the grabber.
    static let audiobookPlayerGrabberTopInset: CGFloat = 7
    /// From the grabber to the cover.
    static let audiobookPlayerCoverTopGap: CGFloat = 38
    /// The least room kept between the cover and the title.
    static let audiobookPlayerCoverMinimumBottomGap: CGFloat = 24
    static let audiobookPlayerCoverHorizontalInset: CGFloat = 35
    static let audiobookPlayerCoverCornerRadius: CGFloat = 9
    /// The cover while paused: 275 of its 371 pt.
    static let audiobookPlayerPausedCoverScale: CGFloat = 0.74
    static let audiobookPlayerCoverShadowRadius: CGFloat = 24
    static let audiobookPlayerHorizontalMargin: CGFloat = 32
    static let audiobookPlayerTitleFontSize: CGFloat = 20
    static let audiobookPlayerTitleRowHeight: CGFloat = 48
    /// The ••• disc's diameter, and the height of the pill beside it.
    static let audiobookPlayerMoreButtonSide: CGFloat = 34
    static let audiobookPlayerPillHeight: CGFloat = 28
    static let audiobookPlayerPillHorizontalPadding: CGFloat = 14
    static let audiobookPlayerPillFontSize: CGFloat = 15
    static let audiobookPlayerChipSpacing: CGFloat = 7
    /// How strongly the player's popovers tint their glass with the cover's tone.
    static let audiobookPlayerPopoverTint: Double = 0.6
    /// How far the scrolling title fades out at either end.
    static let audiobookPlayerMarqueeFade: CGFloat = 16
    /// The gap between the scrolling title's end and its next start.
    static let audiobookPlayerMarqueeGap: CGFloat = 40
    /// Points a second the scrolling title moves.
    static let audiobookPlayerMarqueeSpeed: CGFloat = 30
    /// Seconds the scrolling title rests at its start each time round.
    static let audiobookPlayerMarqueePause: Double = 2.5
    /// From the title row to the timeline's centre.
    static let audiobookPlayerTimelineTopGap: CGFloat = 33
    static let audiobookPlayerTrackHeight: CGFloat = 7
    /// The slider's touch height around its 7 pt track.
    static let audiobookPlayerSliderHeight: CGFloat = 30
    static let audiobookPlayerTimeFontSize: CGFloat = 12
    /// From the timeline's centre to the times under it.
    static let audiobookPlayerTimeLabelGap: CGFloat = 19
    /// From the times to the centre of play / pause.
    static let audiobookPlayerTransportTopGap: CGFloat = 90
    /// The centres of 「1倍」, back 15, play / pause, forward 15 and the moon, across the width.
    static let audiobookPlayerTransportCenters: [CGFloat] = [0.126, 0.300, 0.500, 0.698, 0.902]
    static let audiobookPlayerSpeedFontSize: CGFloat = 17
    static let audiobookPlayerSkipIconSize: CGFloat = 26
    static let audiobookPlayerPlayIconSize: CGFloat = 36
    static let audiobookPlayerSleepIconSize: CGFloat = 19
    /// From play / pause's centre to the volume's.
    static let audiobookPlayerVolumeTopGap: CGFloat = 98
    static let audiobookPlayerSpeakerIconSize: CGFloat = 13
    static let audiobookPlayerVolumeLeadingInset: CGFloat = 32
    static let audiobookPlayerVolumeTrailingInset: CGFloat = 35
    static let audiobookPlayerVolumeSpacing: CGFloat = 13
    static let audiobookPlayerQuietSpeakerWidth: CGFloat = 12
    static let audiobookPlayerLoudSpeakerWidth: CGFloat = 18
    /// From the volume's centre to the bottom row's.
    static let audiobookPlayerBottomRowTopGap: CGFloat = 41
    /// The centres of AirPlay and 目錄 across the width.
    static let audiobookPlayerBottomRowCenters: [CGFloat] = [0.286, 0.713]
    static let audiobookPlayerBottomIconSize: CGFloat = 20
    /// From the bottom row's centre to the safe area's bottom.
    static let audiobookPlayerBottomInset: CGFloat = 42
    /// A drag down the page this far, or flung, closes it.
    static let audiobookPlayerDismissDistance: CGFloat = 140
    /// Seconds the `+0:15` bubble stays after the last skip.
    static let audiobookPlayerSkipBubbleDuration: Double = 1.5
    /// How far above the timeline's centre the bubble sits.
    static let audiobookPlayerSkipBubbleRise: CGFloat = 22
    /// The play / pause button's square: larger than the others, as the glyph is.
    static let audiobookPlayerPlayButtonSide: CGFloat = 60
    /// Room the chapter's title leaves for the times at either end.
    static let audiobookPlayerChapterTitleInset: CGFloat = 64
    /// 目錄 with no chapters to list.
    static let audiobookPlayerDisabledOpacity: Double = 0.35
    /// The speed popover: the preset discs, the selected one, and the ruler's ticks.
    static let audiobookSpeedPresetSide: CGFloat = 28
    static let audiobookSpeedSelectedPresetSide: CGFloat = 34
    /// From one preset's centre to the next (Apple Books, measured): the popover is six of
    /// these and a margin either side.
    static let audiobookSpeedPresetPitch: CGFloat = 42
    static let audiobookSpeedTickSpacing: CGFloat = 8
    static let audiobookSpeedTickHeight: CGFloat = 26
    static let audiobookSpeedCenterTickHeight: CGFloat = 32
    /// How far a finger moves on the presets before they give way to the ruler.
    static let audiobookSpeedRulerDragThreshold: CGFloat = 10
    static let audiobookSpeedPopoverWidth: CGFloat = 276
    static let audiobookSpeedPresetFontSize: CGFloat = 13
    static let audiobookSpeedSelectedPresetFontSize: CGFloat = 11
    static let audiobookSpeedCaptionFontSize: CGFloat = 13
    static let audiobookSpeedAnimalIconSize: CGFloat = 15
    static let audiobookSpeedTickWidth: CGFloat = 1.5
    static let audiobookSpeedCenterTickWidth: CGFloat = 2.5
    static let audiobookSpeedTickOpacity: Double = 0.45
    static let audiobookSpeedNeighbourTickOpacity: Double = 0.8
    /// 自訂睡眠計時器's popover: its title and 完成, the count-down wheel, and its width.
    static let audiobookSleepTitleFontSize: CGFloat = 17
    static let audiobookSleepWheelHeight: CGFloat = 150
    static let audiobookSleepPopoverWidth: CGFloat = 260
    /// The ground under white is the cover's colour darkened until white on it has this much
    /// contrast: what the recording's ground gives (white on #6B695E).
    static let audiobookPlayerBackgroundContrast: Double = 5.3
    /// The foot of the ground, this much darker than the cover's foot (#54564F under #6B695E).
    static let audiobookPlayerBackgroundFootShade: Double = 0.8
    /// How far the reading assistant keeps the reader's own turn from the leading edge.
    /// The answer uses the full width as plain prose; the question stays a narrower
    /// bubble on the trailing side, so the two never read as the same kind of text.
    static let aiChatBubbleLeadingInset: CGFloat = 48
    /// 人物關係圖: the ring's height, how far related characters sit inside its edge, the
    /// spoke width, and the widest the relation line under a name may get.
    static let relationshipMapHeight: CGFloat = 340
    static let relationshipNodeInset: CGFloat = 52
    static let relationshipLineWidth: CGFloat = 1
    static let relationshipLabelWidth: CGFloat = 96
    /// Source-login controls: visible outlines and tactile feedback over themed artwork.
    static let loginControlBorder: CGFloat = 0.5
    static let loginControlContrastBorder: CGFloat = 2
    static let loginControlPressedScale: CGFloat = 0.96
    static let loginControlDisabledOpacity: Double = 0.5
    /// Search-result cover width shared by native list renderers.
    static let searchResultCoverWidth: CGFloat = 72
    /// Search-result cover height shared by native list renderers.
    static let searchResultCoverHeight: CGFloat = 96
    /// The 搜索 page's lists — results, 最近搜索, 最近閱讀 — as Apple Books lays out its
    /// search, measured off its iOS 26 screenshots on a 402pt-wide iPhone (2026-10-02):
    /// the inset from both edges, the 2:3 cover, and the gap from cover to text, which is
    /// also where a row's separator starts.
    static let searchListHorizontalInset: CGFloat = 29
    static let searchListCoverWidth: CGFloat = 48
    static let searchListCoverHeight: CGFloat = 72
    static let searchListCoverTextSpacing: CGFloat = 14
    /// The shadow under a search-list cover: short and soft, falling below it.
    static let searchListCoverShadowRadius: CGFloat = 5
    static let searchListCoverShadowY: CGFloat = 4
    /// The grey tag after a title (有聲書), drawn as Apple Books draws its language tag:
    /// the padding beside its text, and above and below the text's cap height.
    static let titleTagHorizontalPadding: CGFloat = 3
    static let titleTagVerticalPadding: CGFloat = 2.5
    /// The 搜索 page's progress ring, drawn as the App Store draws a download: its
    /// diameter, the width of its track and arc, and the pause or play glyph inside.
    /// Fixed like the bar it sits in; its tap area is `minimumTapTarget`.
    static let searchProgressRingSize: CGFloat = 28
    static let searchProgressRingLineWidth: CGFloat = 2.5
    static let searchProgressRingGlyphSize: CGFloat = 10
    /// Width of the cover hero at the top of 書籍資訊. 2:3 like the shelf grid,
    /// so the same artwork is not re-cropped between the two screens.
    static let bookCoverHeroWidth: CGFloat = 176
    /// Height of the cover hero at the top of 書籍資訊.
    static let bookCoverHeroHeight: CGFloat = 264
    /// Cover in a 探索 shelf (a featured category's horizontal row), 2:3 like Apple
    /// Books' store shelves.
    static let discoverShelfCoverWidth: CGFloat = 112
    static let discoverShelfCoverHeight: CGFloat = 168
    /// Cover in a 探索 chart row or 查看全部 list row.
    static let discoverRowCoverWidth: CGFloat = 52
    static let discoverRowCoverHeight: CGFloat = 78
    /// How far the next chart column peeks in from the trailing edge, so the row
    /// reads as something to swipe — Apple Books' Top Charts.
    static let discoverChartPeek: CGFloat = 32
    /// A 探索 cover that takes the width it is offered (a grid cell, a waterfall card)
    /// keeps the 2:3 of the fixed-size ones.
    static let discoverCoverAspectRatio: CGFloat = 2.0 / 3.0
    /// Apple Books reference: 32pt outer margins, two 167pt jackets on a 414pt
    /// phone, with the next jacket peeking past the trailing margin.
    static let publicLibraryMargin: CGFloat = 32
    static let publicLibraryMinimumCoverWidth: CGFloat = 148
    static let publicLibraryFeaturedAspect: CGFloat = 1.46
    static let publicLibraryFeaturedRotation: Double = -16
    /// A cover in a row of Explore's home (unified library 5c), 2:3. Between Apple Books'
    /// two jackets to a phone (`publicLibraryMinimumCoverWidth`) and Emby's three: about two
    /// and a half on a 402pt phone, the next one peeking past the edge. Scaled with Dynamic Type.
    static let homeCardCoverWidth: CGFloat = 140
    /// The widest a home cover grows at accessibility text sizes, so one still fits a phone.
    static let homeCardCoverMaxWidth: CGFloat = 240
    /// The reading-progress bar along the bottom of a 繼續閱讀 cover, as Emby marks a
    /// resumable item.
    static let homeCardProgressHeight: CGFloat = 3
    /// The home's other layouts (unified library 5d-3), all 2:3 and scaled with Dynamic Type.
    /// 大型閱讀卡片's cover, beside its text.
    static let homeReadingCardCoverWidth: CGFloat = 110
    /// How much of the next 大型閱讀卡片 shows past the edge, so the row reads as one to swipe.
    static let homeReadingCardPeek: CGFloat = 40
    /// A cover in 多行橫向輪播, and the narrowest a 固定封面網格 column gets: three to a
    /// 402pt phone.
    static let homeCompactCoverWidth: CGFloat = 100
    /// A cover in 圖文資訊清單, beside its text.
    static let homeListCoverWidth: CGFloat = 60
    /// A 首頁配置's round photo in 首頁配置's list, as Rex's 管理配置 draws it.
    static let homeConfigurationRowPhotoSize: CGFloat = 44
    /// The same photo atop the page that changes it.
    static let homeConfigurationFormPhotoSize: CGFloat = 96
    /// A layout's preview in 呈現方式 (decision 34): the layout at its real size, as a template
    /// gallery shows it; a layout read downwards shows this many rows.
    static let homeLayoutPreviewRows = 2
    /// 精選's cover (decision 37), beside its text on the cover's colour: the largest on the
    /// home, one book to a page.
    static let homeFeaturedCoverWidth: CGFloat = 132
    /// 精簡閱讀卡片 (5d-3c), measured off Apple Books' Continue card on a 440pt phone: a 278×80
    /// card, its 40×60 cover inset 10 on every side and 10 from the text. Scaled with Dynamic Type.
    static let homeCompactReadingCardCoverWidth: CGFloat = 40
    static let homeContinueCardWidth: CGFloat = 278
    static let homeContinueCardInset: CGFloat = 10
    /// Its kind line's colour: the cover's hue at most this saturated, at this brightness.
    static let homeContinueTintSaturation: CGFloat = 0.55
    static let homeContinueTintBrightness: CGFloat = 0.78
    /// …and at least this light (WCAG luminance), so a ground exists under it at 7:1.
    static let homeContinueTintMinimumLuminance = 0.4
    /// 訂閱的最新文章's card (5g) in the sideways layouts: wider than a cover, since an article's
    /// picture is landscape. Scaled with Dynamic Type.
    static let homeArticleCardWidth: CGFloat = 240
    /// The widest an article card grows at accessibility text sizes, so one still fits a phone.
    static let homeArticleCardMaxWidth: CGFloat = 340
    /// An article card's picture, 16:9, as feeds' lead images mostly are.
    static let homeArticleImageAspectRatio: CGFloat = 16.0 / 9.0
    /// The dot an unread article carries, as the RSS tab's rows mark one.
    static let homeArticleUnreadDot: CGFloat = 8
    /// The layouts after Apple Books' store and home (maintainer, 2026-10-25;
    /// `Technotes/AppleBooksHomeLayouts-2026-10-25.md`), all 2:3.
    /// 色帶書架's covers in 編輯首頁, alone on the band: about two and a half to a 402pt phone. Not scaled:
    /// no text goes with them.
    static let homeBandCoverWidth: CGFloat = 150
    /// 大型封面書架's covers, with their titles under them: two to a 402pt phone, the third
    /// peeking past the edge. Scaled with Dynamic Type, at most `homeCardCoverMaxWidth`.
    static let homeLargeCoverWidth: CGFloat = 170
    /// 色帶 (maintainer, 2026-10-27, as Apple Books' Audiobooks We Love): this many covers in a
    /// stack, the first this share of the band's width inside its margins, each next one this
    /// much smaller and this share of a cover further along; this share of their height shows
    /// above the band's foot.
    static let homeFanCount = 4
    static let homeFanCoverShare: CGFloat = 0.42
    static let homeFanScale: CGFloat = 0.94
    static let homeFanStep: CGFloat = 0.38
    static let homeFanVisibleShare: CGFloat = 0.6
    /// 排行榜's covers, as Apple Books' Top Charts draws them beside each place (52pt on a 440pt
    /// phone). Scaled with Dynamic Type.
    static let homeChartCoverWidth: CGFloat = 52
    /// A layout a card or a group to a page (一大四小, 大圖卡片): the next one shows this much
    /// past it, as Apple Books' Customer Favorites and More to Explore have it.
    static let homePagePeek: CGFloat = 16
    /// 類型清單's rows, as the 類型 at the foot of Apple Books' store (maintainer, 2026-11-14,
    /// measured from a recording on a 440pt phone): a row this tall at the least, its symbol in a
    /// column this wide, scaled with Dynamic Type, so the names line up.
    static let homeGenreRowHeight: CGFloat = 48
    static let homeGenreSymbolWidth: CGFloat = 28
    /// 分組書架's covers, as Apple Books' Recent Bestsellers by Genre draws them (82pt on a 440pt
    /// phone, four and a part to a screen), every gap `DSSpacing.lg`. Not scaled: covers alone.
    static let homeGroupedCoverWidth: CGFloat = 82
    /// A volume's cover on the series page (`WorkDetailSeriesPage`), as Apple Books draws a
    /// book in a series' list (47pt on a 402pt phone).
    static let seriesVolumeCoverWidth: CGFloat = 48
    /// The series page's own cover, smaller than a book's page draws it so the fan stands clear
    /// on both sides (Apple Books: 136×204pt on a 402pt phone).
    static let seriesHeroCoverHeight: CGFloat = 204
    /// The series named over a book's title on 作品詳情: its letters set apart, as the store's.
    static let bookDetailSeriesLinkTracking: CGFloat = 1
    /// The other form's artwork on 作品詳情's 檢視有聲書 card (Apple Books: 36pt square).
    static let bookDetailOtherFormCoverHeight: CGFloat = 44
    /// The series page's fan, upright: each volume's centre from the cover's, in cover widths,
    /// and how far its foot stands above the cover's, in cover heights (Apple Books: 0.32 and
    /// 0.59 widths out, 20 and 43 px up on a 468 px cover).
    static let seriesPageFanOffsets: [CGFloat] = [0.32, 0.59]
    static let seriesPageFanLifts: [CGFloat] = [0.043, 0.092]
    /// 主打卡片's card, as the carousel at the head of Apple Books' store (376×256pt on a 440pt
    /// phone), and how much of its height the cover standing in it takes (204pt of 256).
    static let homeHeroCardAspect: CGFloat = 376.0 / 256.0
    static let homeHeroCoverShare: CGFloat = 0.8
    /// 一大四小 (maintainer, 2026-10-27: 1:1 with Apple Books' Customer Favorites): the large cover
    /// this many times as wide as a small one (180pt and 82pt on a 440pt phone), every gap
    /// `DSSpacing.lg`. Not scaled.
    static let homeHeroLargeToSmall: CGFloat = 180.0 / 82.0
    /// 分類卡片: a card's height at the default text size (it grows with its name), and its
    /// covers fanned at the trailing edge: each this wide, this far past the one before,
    /// turned this much, and run off the card's bottom by this share of a cover's height.
    static let homeCategoryCardHeight: CGFloat = 104
    static let homeCategoryCoverWidth: CGFloat = 64
    static let homeCategoryCoverStep: CGFloat = 34
    static let homeCategoryCoverRotation: Double = 6
    static let homeCategoryCoverOverhang: CGFloat = 0.22
    /// 拼貼卡片 (maintainer, 2026-10-27: 1:1 with Apple Books' Top Picks, measured on a 440pt
    /// phone): a card this wide (scaled with Dynamic Type up to the most that fits a phone) and
    /// at least this wide for its height; its large cover this share of the card's width, its
    /// small ones this share of the large one's, in two rows beside it, the second column cut by
    /// the card's edge.
    static let homeCollageCardWidth: CGFloat = 278
    static let homeCollageCardMaxWidth: CGFloat = 340
    static let homeCollageCardAspect: CGFloat = 0.75
    static let homeCollageLargeShare: CGFloat = 146.0 / 278.0
    static let homeCollageSmallToLarge: CGFloat = 67.0 / 146.0
    /// 大圖卡片, a 分類卡 (maintainer, 2026-10-27), as Apple Books' More to Explore: a card a page
    /// (1126 × 618 there); its designed face's drawing this share of the card's height tall,
    /// centred here and turned this much, where Romance's heart is.
    static let homeBannerAspect: CGFloat = 1126.0 / 618.0
    static let homeCategoryArtGlyphShare: CGFloat = 0.62
    static let homeCategoryArtCenter = UnitPoint(x: 0.71, y: 0.48)
    static let homeCategoryArtRotation: Double = -10
    /// A section's form outlines the card it edits this thick (`HomeSelectionOutline`).
    static let homeSelectionOutlineWidth: CGFloat = 2
    /// 編輯首頁's header (maintainer, 2026-10-27, after an Emby client's editor): the 首頁配置's
    /// round photo, with its camera badge this big at its bottom trailing edge.
    static let homeEditorPhotoSize: CGFloat = 72
    static let homeEditorPhotoBadgeSize: CGFloat = 26
    /// Site icon in a bookmark or history row.
    static let browserRowIconSide: CGFloat = 28
    /// A site on the browser's start page — Safari's Favorites: the icon, and the
    /// narrowest a tile gets before the grid drops a column (four on a phone).
    static let browserStartTileIconSide: CGFloat = 64
    static let browserStartTileMinWidth: CGFloat = 80
    /// The soft shadow under the start page's site icons, its 編輯 button and the
    /// address field, lifting them off the page as Safari does.
    static let browserLiftShadowRadius: CGFloat = 4
    static let browserLiftShadowY: CGFloat = 1
    /// Narrowest a chip may get in 發現頁設定's grid: four to a row on an iPhone, fewer as
    /// the text grows (scaled with Dynamic Type).
    static let discoverChipMinWidth: CGFloat = 72
    /// A chip, filter or quick action drawn as a capsule (`DSCapsuleLabel`).
    static let capsuleControlHeight: CGFloat = 36
    /// The narrowest a chip in a filter bar gets — 書架's groups, 探索's categories: the
    /// HIG's 44pt minimum control width, so a one-character name is still a capsule wider
    /// than it is tall.
    static let capsuleControlMinWidth: CGFloat = 44
    /// A tab root's title starts to fade once its page has scrolled this far, and is gone
    /// this much further on (書架, as Apple Music's and Books' home titles go).
    static let rootTabTitleFadeStart: CGFloat = 10
    static let rootTabTitleFadeDistance: CGFloat = 30
    /// The square on a 資源庫 card, and its symbol or glyph, at the default text size. They
    /// follow Dynamic Type.
    static let exploreCardArtworkSide: CGFloat = 36
    static let exploreCardArtworkSize: CGFloat = 18
    /// A module's `icon` beside its name in a section header (format 3.0.2).
    static let moduleHeaderIconSide: CGFloat = 20
    /// A module's `icon` leading a list row, in the 28pt slot a row's symbol has.
    static let moduleRowIconSide: CGFloat = 24
    /// The soft shadow lifting a 資源庫 card off the page.
    static let exploreCardShadowRadius: CGFloat = 8
    static let exploreCardShadowY: CGFloat = 2
    /// Side of the square artwork at the top of an audiobook detail page — Podcasts'
    /// show artwork, a little narrower than a book jacket is tall.
    static let bookDetailSquareArtworkSide: CGFloat = 168
    /// How far a detail page's cover wash runs above the hero, under the status and
    /// navigation bars — taller than both together at the largest text size, so even a
    /// pull-down overscroll does not uncover the page background behind the bars.
    /// Public-library card carousel (Apple Books store card). How far the card
    /// scrolls before its header pins; the tint over the header's glass; secondary
    /// text on the card's coloured top; the dim over the store, measured off Apple
    /// Books (white #FFFFFF under it reads #434343); and how far a resting card has
    /// to be pulled down, or how fast, to close when let go.
    static let cardHeaderPinDistance: CGFloat = 20
    /// Card geometry measured off Apple Books (414pt-wide phone, 2x): the resting
    /// card's top below the status bar; the cover's top below the card's top (under
    /// the 16pt + 44pt header), its height, and the gap to the title under it; and
    /// the coloured top's run below the actions.
    static let cardCarouselTopGap: CGFloat = 13
    static let cardCarouselCoverTop: CGFloat = 83
    static let cardCarouselCoverHeight: CGFloat = 314
    static let cardCarouselCoverTitleSpacing: CGFloat = 34
    static let cardCarouselTopBottomPadding: CGFloat = 44
    static let cardHeaderGlassTintOpacity: Double = 0.35
    static let cardSecondaryTextOpacity: Double = 0.72
    static let cardCarouselDimOpacity: Double = 0.74
    static let cardCarouselDismissPull: CGFloat = 80
    static let cardCarouselDismissVelocity: CGFloat = 600
    /// A card's actions, measured off Apple Books' 試讀 / 取得 (45.5pt tall).
    static let cardActionHeight: CGFloat = 46
    static let cardActionPressedOpacity: Double = 0.7
    static let cardSecondaryActionFillOpacity: Double = 0.14
    static let bookDetailBackdropTopExtension: CGFloat = 320
    /// Blur radius of the cover repeated behind the hero as a colour wash.
    static let bookCoverHeroBackdropBlur: CGFloat = 44
    /// Opacity of the blurred hero backdrop over the page background.
    static let bookCoverHeroBackdropOpacity: Double = 0.55
    /// Saturation lift that keeps the blurred backdrop from going muddy grey.
    static let bookCoverHeroBackdropSaturation: Double = 1.5
    /// Drop-shadow radius under the hero cover.
    static let bookCoverHeroShadowRadius: CGFloat = 18
    /// Drop-shadow vertical offset under the hero cover.
    static let bookCoverHeroShadowOffsetY: CGFloat = 10
    /// A detail page's hero (maintainer, 2026-11-12, after Apple Books' store page): a large
    /// jacket on a block of its own colour, half a phone wide; 2:3 like the shelf grid.
    static let bookDetailCoverWidth: CGFloat = 196
    static let bookDetailCoverHeight: CGFloat = 294
    /// The hero's panel that names the source and holds the two actions: a dark veil over the
    /// block, so the light text on it reads better than on the block itself.
    static let bookDetailSourcePanelOpacity: Double = 0.18
    static let bookDetailSourcePanelRadius: CGFloat = 20
    /// A reader's review in 作品詳情's row: no wider than this on a wide screen, the next card
    /// showing at the edge on a narrow one, and this many lines of its text.
    static let reviewCardMaxWidth: CGFloat = 420
    static let reviewCardPeek: CGFloat = 28
    static let reviewCardPreviewLines = 4
    /// How many reviews 作品詳情's row shows before 查看全部.
    static let reviewPreviewCount = 8
    /// A comment writer's picture, beside their name (起點's comment list draws it at 32pt).
    static let commentAvatarSize: CGFloat = 32
    /// How many of a comment's replies its card shows; the rest are a list of their own.
    static let commentInlineReplies = 3
    /// How many lines each of those replies shows.
    static let commentInlineReplyLines = 3
    /// A comment's picture, as a square thumbnail in its card.
    static let commentImageSize: CGFloat = 72
    /// How many of a comment's pictures its card shows; the last says how many more.
    static let commentImagesShown = 3
    /// The bar beside the book's words a comment quotes.
    static let commentQuoteBarWidth: CGFloat = 3
    /// How many lines of the quoted words a card shows.
    static let commentQuoteLines = 3
    /// 讀者評論's rating bars: the stars beside each, and the bar's own width at most.
    static let ratingBarMaxWidth: CGFloat = 260
    /// 目錄's ground behind the chapter being read: the text's colour, faint.
    static let tocCurrentRowOpacity: Double = 0.07
    /// How far the panel stands in from the hero's own margins: 32pt from the screen's edges
    /// in all, as Apple Books' store sets its panel.
    static let bookDetailSourcePanelInset: CGFloat = 16
    /// The second action (the shelf's) on the panel, darker than it.
    static let bookDetailSecondaryActionOpacity: Double = 0.28
    /// The white action with nothing to open: a page with no readable source.
    static let bookDetailUnavailableActionOpacity: Double = 0.45
    /// Genres on the hero's one line; the rest are in its 「+N」 menu.
    static let bookDetailGenreLimit = 3
    static let bookDetailCoverShadowRadius: CGFloat = 12
    static let bookDetailCoverShadowOffsetY: CGFloat = 6
    /// A series page's fan (Apple Books' series header): the volumes behind the hero's cover, by
    /// how far back they stand, each smaller (a fraction of the cover); two a side. Where each
    /// stands: `seriesPageFanOffsets`, `seriesPageFanLifts`.
    static let bookDetailSeriesFanScales: [CGFloat] = [0.84, 0.7]
    /// Gap between a shelf-grid cover and the title under it.
    static let bookshelfGridCoverTitleSpacing: CGFloat = 6
    /// A cover in 繼續閱讀 atop the shelf (feedback #190), 2:3: about four and a half to a 402pt
    /// phone, so the row reads as one to swipe and stays shorter than a shelf row's worth of
    /// covers. Scaled with Dynamic Type, up to the max width.
    static let bookshelfContinueCoverWidth: CGFloat = 76
    static let bookshelfContinueCoverMaxWidth: CGFloat = 132
    /// A group's folder on the shelf, as shares of its width: the margin around its four
    /// covers, and the gap between them. Shares, so the list's thumbnail and a grid cell's
    /// folder keep one look at their different sizes.
    static let bookshelfFolderInsetRatio: CGFloat = 0.08
    static let bookshelfFolderSpacingRatio: CGFloat = 0.05
    /// A cover inside a folder rounds its corners by this share of the shelf's cover radius.
    static let bookshelfFolderCoverRadiusRatio: CGFloat = 0.5
    /// A shelf cover the selection leaves out while 選取 is on, dimmed as Apple Books'
    /// library dims one: measured off its screenshots at 60% over the page.
    static let bookshelfUnselectedCoverOpacity: Double = 0.6
    /// A button floating over the page while the page scrolls under it (the webtoon
    /// reader's auto-scroll button), dimmed as Aidoku dims its own.
    static let readerFloatingControlScrollingOpacity: Double = 0.5
    /// The most a selected shelf cover grows: Apple Books' own lift, about 11%.
    static let bookshelfSelectedCoverMaximumScale: CGFloat = 1.11
    /// Height a selected grid cover may gain. `BookshelfGridSelectionStyle.liftAnchor`
    /// splits it 8pt up, into the row gap or the grid's top inset, and 4pt down, short of
    /// the title `bookshelfGridCoverTitleSpacing` below.
    static let bookshelfSelectedCoverHeightGrowth: CGFloat = 12
    /// Diameter of the selection mark in a grid cover's corner.
    static let bookshelfSelectionMarkSize: CGFloat = 20
    /// Width of the mark's white ring.
    static let bookshelfSelectionMarkLineWidth: CGFloat = 1.5
    /// Point size of the check inside a selected cover's mark.
    static let bookshelfSelectionCheckmarkSize: CGFloat = 9
    /// Blur of the halo behind the mark (`DSColor.coverSelectionMarkShadow`).
    static let bookshelfSelectionMarkShadowRadius: CGFloat = 1.5
    /// Width of 加入分組's icon and title in the shelf's 選取 bottom bar
    /// (`ToolbarTitleAndIconLabel`): 「加入分組」 fits, a longer title ends in "…".
    static let bookshelfAddToGroupLabelWidth: CGFloat = 104
    /// Width of 繼續問 AI's icon and title in AI 查詞's bottom bar
    /// (`ToolbarTitleAndIconLabel`): the Chinese, Korean and English titles fit, the
    /// longer Japanese one ends in "…". 132 still cut "Ask AI More" on iOS 27.
    static let aiWordLookupAskLabelWidth: CGFloat = 140
    /// Narrow modal content such as confirmations or small pickers.
    static let readableNarrowWidth: CGFloat = 480
    /// Compact sheets with short forms or account actions.
    static let readableCompactWidth: CGFloat = 640
    /// iPad form width optimized for grouped settings readability.
    static let readableFormWidth: CGFloat = 700
    /// Standard sheet/list width for settings, reader panels, and focused lists.
    static let readableListWidth: CGFloat = 760
    /// Wider inspector or preview panels.
    static let readablePanelWidth: CGFloat = 820
    /// Search and source-management layouts that need more horizontal room.
    static let readableExpandedWidth: CGFloat = 900
    /// Bookshelf content width with multiple columns.
    static let readableShelfWidth: CGFloat = 920
    /// Reader overlays that should not span the entire iPad display.
    static let readableOverlayWidth: CGFloat = 960
    /// Standard control height in the compact reader quick-settings panel.
    static let readerQuickPanelControlHeight: CGFloat = 54
    /// Compact control height for the quick panel's top toolbar buttons.
    static let readerQuickPanelTopControlHeight: CGFloat = 46
    /// Width reserved for the two icon menus in reader quick settings.
    static let readerQuickPanelMenuWidth: CGFloat = 132
    /// Compact width reserved for the two icon menus in reader quick settings.
    static let readerQuickPanelTopMenuWidth: CGFloat = 120
    /// Height of a landscape reading-background preview button.
    static let readerQuickPanelReadingBackgroundTileHeight: CGFloat = 82
    /// Width of one background tile in the quick panel's scrolling row. Sized so a
    /// compact phone shows four and a half of them — enough that the fifth is
    /// visibly cut off, which is what tells the reader the row scrolls.
    static let readerQuickPanelBackgroundTileWidth: CGFloat = 74
    /// Starting detent for the reader quick settings sheet, replaced by the
    /// measured content height on the first layout pass.
    static let readerQuickPanelSheetHeight: CGFloat = 420
    /// Starting detent for the 語音朗讀 sheet, replaced by the measured content height
    /// on the first layout pass.
    static let ttsPanelSheetHeight: CGFloat = 560
    /// The cover beside the chapter 語音朗讀 is reading, at the 3:4 the generated
    /// covers are drawn to.
    static let ttsPanelCoverWidth: CGFloat = 42
    static let ttsPanelCoverHeight: CGFloat = 56
    /// 語音朗讀's play / pause: the one large target in its transport row.
    static let ttsPanelPlayButtonSize: CGFloat = 64
    /// The paywall's picture of a pillar (`PaywallShowcase`).
    static let paywallShowcaseHeight: CGFloat = 150
    /// One reading page in the showcase's fan of themes.
    static let paywallShowcasePageWidth: CGFloat = 96
    /// The tap-zone grid in the showcase.
    static let paywallShowcaseGridWidth: CGFloat = 136
    /// How far the outer pages of the fan lean.
    static let paywallShowcaseTiltDegrees: Double = 6
    /// Symbol column of a paywall benefit row, so the titles line up.
    static let paywallBenefitIconWidth: CGFloat = 24
    /// The app icon heading the Pro member page; the unlock celebration's rings start
    /// from its outline.
    static let paywallAppIconSize: CGFloat = 96
    /// An icon leading a settings row, as `IconConsistentLabelStyle` sizes its symbols.
    static let settingsRowIconSize: CGFloat = 28
    /// Corner radius over side length of the home-screen icon mask; with `.continuous`
    /// corners a rounded rectangle matches the icon's own shape.
    static let appIconCornerRatio: CGFloat = 0.2237
    /// Lift under an app icon shown in the app, as on the About page.
    static let appIconShadowRadius: CGFloat = 10
    static let appIconShadowY: CGFloat = 4
    /// How many pieces one unlock celebration throws.
    static let celebrationConfettiCount = 72
    /// Lower bound on the book-title capsule at the top of the reader, so a short title
    /// (or none while the book loads) still reads as a control rather than a pill-shaped
    /// dot, and the source line under it has room.
    static let readerModernTitleMinWidth: CGFloat = 160
    /// Diameter of 現代's cover button in the reader toolbar. The cover fills it
    /// as a circle, so this is the control size, not an inset thumbnail size.
    static let readerModernCoverButtonSize: CGFloat = 34
    /// Widest 現代's book-card popover grows: on an iPad it would otherwise become a band
    /// across the screen. Below this the card takes whatever width the popover is given.
    ///
    /// It asks for exactly this much and lets UIKit cut it down, rather than computing the
    /// room from the reader's width. A popover hanging off the trailing cover centres on it
    /// until it meets a screen margin, so a card narrower than the room slid against the
    /// right margin (10pt there, 22pt on the left — feedback #43); and the margin is not one
    /// number to subtract — 10pt on iOS 26 and later, 19.5pt on iOS 17 — so a card sized
    /// from 10pt was wider than the iOS 17 popover and lost 9.5pt of padding off each side.
    static let readerModernBookCardMaxWidth: CGFloat = readableNarrowWidth
    /// The cover inside that card, at the 3:4 the generated covers are drawn to.
    static let readerModernBookCardCoverWidth: CGFloat = 72
    static let readerModernBookCardCoverHeight: CGFloat = 96
    /// One action cell in that card. Past the 44pt minimum because the cell carries a
    /// symbol and a label that may wrap to two lines.
    static let readerModernBookCardActionHeight: CGFloat = 66
    /// The symbol inside one of those cells.
    static let readerModernBookCardActionGlyphSize: CGFloat = 26
    /// The symbol slot at the front of the card's 格式 and 進度 capsules, at the default text
    /// size. One width for both, so their labels start at the same x: `doc` and `chart.bar`
    /// differ in width, and sized to their own symbol the two labels sat a few points apart
    /// (feedback #316).
    static let readerModernBookCardChipIconWidth: CGFloat = 14
    /// The glyph slot above each label in 現代's tool capsule. Fixed so a symbol and the
    /// 主題 "Aa" text sit on one line and the labels under them line up.
    static let readerModernToolGlyphHeight: CGFloat = 24
    /// The height both of 現代's bottom capsules share — the scrubber and the tool row —
    /// at the default text size. Fits the 44pt arrows plus the caption under the slider.
    static let readerModernBarRowHeight: CGFloat = 60
    /// Action cells per row before the card's grid wraps to a second row.
    static let readerModernBookCardActionColumns = 4
    /// Width of the quote bar beside the annotated excerpt in the note editor.
    static let readerNoteQuoteBarWidth: CGFloat = 3
    /// Minimum height of the paragraph-comment SVG editor.
    static let readerSVGEditorHeight: CGFloat = 160
    /// Compact fixed width for a paragraph-comment bubble preview tile.
    static let readerBubblePreviewTileWidth: CGFloat = 64
    /// Minimum height of a paragraph-comment bubble preview tile.
    static let readerBubblePreviewHeight: CGFloat = 64
    /// Width a 本章說 / 作者說 / 神評論 template preview is drawn at in 氣泡設定: a phone
    /// reading column, so its text keeps the proportion it has in the book.
    static let readerCommentCardPreviewWidth: CGFloat = 340
    /// Width of a battery SVG preview in the template-management list.
    static let readerBatterySVGPreviewWidth: CGFloat = 72
    /// Height of a battery SVG preview in the template-management list.
    static let readerBatterySVGPreviewHeight: CGFloat = 32
    /// Minimum editor hit target for a freely positioned reader overlay component.
    static let readerOverlayEditorMinimumHitSize: CGFloat = 44
    /// Selection outline width for the reader overlay editor.
    static let readerOverlaySelectionLineWidth: CGFloat = 2
    /// Minimum width of a total-progress overlay component.
    static let readerOverlayProgressMinimumWidth: CGFloat = 72
    /// Maximum width of a total-progress overlay component on compact reader canvases.
    static let readerOverlayProgressMaximumWidth: CGFloat = 240
    /// Progress width relative to the component font line height.
    static let readerOverlayProgressWidthScale: CGFloat = 5
    /// System and imported battery width relative to the component font line height.
    static let readerOverlayBatteryAspectRatio: CGFloat = 2.25
    /// Width of the anchored edit/delete menu beside a selected reader overlay component.
    static let readerOverlayActionMenuWidth: CGFloat = 156
    /// Height of anchored editor menus and compact floating controls.
    static let readerOverlayActionMenuHeight: CGFloat = 48
    /// Gap between a selected component and its anchored action menu.
    static let readerOverlayActionMenuGap: CGFloat = 8
    /// Maximum width of the bottom add-component action.
    static let readerOverlayEditorBottomActionMaxWidth: CGFloat = 320
    /// Width of the centered reader-overlay editor control stack.
    static let readerOverlayEditorControlStackWidth: CGFloat = 240
    /// Width reserved for leading/trailing actions in the editor toolbar.
    static let readerOverlayEditorToolbarActionWidth: CGFloat = 72
    /// Alignment guide stroke width.
    static let readerOverlayGuideLineWidth: CGFloat = 1
    /// Alignment guide dash length.
    static let readerOverlayGuideDashLength: CGFloat = 5
    /// Precise distance at which a dragged overlay component acquires an alignment guide.
    static let readerOverlaySnapAcquireDistance: CGFloat = 3
    /// Distance at which a dragged overlay component releases its current guide.
    static let readerOverlaySnapReleaseDistance: CGFloat = 6
    /// Wide management surfaces such as book-source lists.
    static let readableWideWidth: CGFloat = 980
    /// Extra horizontal inset applied to regular-width reader pages.
    static let readerRegularExtraHorizontalInset: CGFloat = 28
    /// Gutter between two pages in iPad landscape spread mode.
    static let readerSpreadGutter: CGFloat = 28
    /// Width of the centered source card when no live bookshelf cover frame is available.
    static let readerCardFallbackWidth: CGFloat = 96
    /// Physical book-cover height/width ratio used by the transition fallback.
    static let readerCardFallbackAspectRatio: CGFloat = 1.45
    /// Outer glow radius of a floating surface at 光暈強度 100%.
    static let interfaceGlowOuterRadius: CGFloat = 32
    /// Inner (tighter, denser) glow radius at 光暈強度 100%.
    static let interfaceGlowInnerRadius: CGFloat = 12
    /// Outer glow opacity at 光暈強度 100%.
    static let interfaceGlowOuterOpacity: Double = 0.5
    /// Inner glow opacity at 光暈強度 100%.
    static let interfaceGlowInnerOpacity: Double = 0.3
    /// How far a list row's glass overhangs the row top and bottom, so the glass rim
    /// lands in the overhang the row background clips off rather than between rows
    /// (FB-205).
    /// Comfortably wider than the rim and its edge refraction.
    static let interfaceSectionGlassBleed: CGFloat = 40
    /// Height of the 界面效果 live preview card.
    static let interfaceEffectPreviewHeight: CGFloat = 220
    /// The app icon on 新手導覽's welcome page.
    static let onboardingAppIconSize: CGFloat = 96
    /// How far each piece of the welcome page rises as it comes in.
    static let onboardingEntranceOffset: CGFloat = 8
    /// A cover in 新手導覽's shelf of books on 探索.
    static let onboardingCoverWidth: CGFloat = 64
    static let onboardingCoverHeight: CGFloat = 96
    /// How much smaller each cover is per step away from the shelf's middle one.
    static let onboardingCoverDepthScale: CGFloat = 0.08
    /// The work in front of its versions on 新手導覽's 一部作品，一個頁面.
    static let onboardingWorkCoverWidth: CGFloat = 80
    static let onboardingWorkCoverHeight: CGFloat = 120
    /// How far each version behind it sits up and to the side.
    static let onboardingWorkVersionStep: CGFloat = 10
    /// A page in 新手導覽's sketch of horizontal and vertical text.
    static let onboardingSketchPageWidth: CGFloat = 84
    static let onboardingSketchPageHeight: CGFloat = 112
    /// The longest line across, and the longest column down, inside a sketched page.
    static let onboardingSketchTextExtent: CGFloat = 60
    static let onboardingSketchColumnExtent: CGFloat = 84
    /// A sketched line's thickness, and the gap between two of them.
    static let onboardingSketchLineThickness: CGFloat = 3
    static let onboardingSketchLineGap: CGFloat = 7
    /// Sketched text is paler than the page's text color, so it reads as text at a glance.
    static let onboardingSketchLineOpacity: Double = 0.55
    static let onboardingSketchBorderWidth: CGFloat = 0.5
    /// One of 新手導覽's page dots.
    static let onboardingPageDotSize: CGFloat = 8

    /// The video player's previous / play-pause / next (plezy's centre controls).
    static let videoCenterControlSide: CGFloat = 64
    /// How far a finger travels before a swipe on the picture counts (up opens 選集).
    static let videoSwipeThreshold: CGFloat = 40
    /// The poster card on a video's detail page while it has no artwork to fill the width with.
    static let videoPosterWidth: CGFloat = 120
    /// The same card on a wide window (iPad, a phone on its side).
    static let videoPosterWideWidth: CGFloat = 180
    /// A video detail page's side margins on a phone, VidHub's: its title, buttons and intro.
    static let videoDetailMargin: CGFloat = 18
    /// The poster's box across a phone's width: 2:3, as the artwork itself, from the top edge
    /// of the screen.
    static let videoPosterAspectRatio: CGFloat = 2.0 / 3
    /// How much of the window's height the poster takes on a wide window, where a 2:3 box
    /// across the width would be taller than the window.
    static let videoHeroHeightFraction: CGFloat = 0.6
    /// Where, down the poster's box, it starts fading into the page and where it is gone: the
    /// title, facts and buttons sit on the faded part.
    static let videoHeroFadeStart: Double = 0.55
    static let videoHeroFadeEnd: Double = 1
    /// The same with Increase Contrast, Reduce Transparency or an accessibility text size:
    /// gone before the text begins, so the text is on the page alone.
    static let videoHeroStrongFadeStart: Double = 0
    static let videoHeroStrongFadeEnd: Double = 0.55
    /// The share of the poster, from its foot, whose average colour the whole page is drawn
    /// in: the part the poster fades into.
    static let videoPosterFootFraction: Double = 0.15
    /// From the facts line down to the buttons.
    static let videoHeroFactsActionsSpacing: CGFloat = 18
    /// From the buttons down to the intro.
    static let videoHeroIntroSpacing: CGFloat = 13
    /// The intro's line height under the buttons, VidHub's two tight lines of caption text.
    static let videoIntroLineHeight: CGFloat = 14
    /// The widest the play button gets beside the icon buttons.
    static let videoPlayButtonMaxWidth: CGFloat = 320
    /// The play button's height, VidHub's: a point under the other pages' action buttons.
    static let videoPlayButtonHeight: CGFloat = 45
    /// From the play button's icon to its two lines.
    static let videoPlayIconSpacing: CGFloat = 10
    /// One icon's share of the glass capsule beside the play button.
    static let videoActionSlotWidth: CGFloat = 50
    /// The most facts (episode count, genres) after the maker under a video's title.
    static let videoHeroFactLimit = 4
    /// An episode tile in a video detail page's 選集 row: a 16:9 frame, as the stills VidHub
    /// shows there, a little more than half a phone's width with the next one peeking in.
    static let videoEpisodeCardWidth: CGFloat = 224
    static let videoEpisodeCardHeight: CGFloat = 126
    /// The ring that marks the episode to resume, and how far outside the tile it is drawn.
    static let videoEpisodeResumeStroke: CGFloat = 1.5
    static let videoEpisodeResumeRingOutset: CGFloat = 2.5
    /// 選集's 「1 · 30」 capsules under the episode row, measured off VidHub's (34pt tall); the
    /// run the row is in brighter than the rest.
    static let videoEpisodeRangeHeight: CGFloat = 34
    static let videoEpisodeRangeFillOpacity: Double = 0.1
    static let videoEpisodeRangeSelectedFillOpacity: Double = 0.24
    /// Posters in a video detail page's wall of related works: three rows of three.
    static let videoPosterWallCount = 9
    /// The share of the picture's width, at each side, where an up-down drag sets the
    /// brightness (left) or the volume (right) — plezy's edge tracker.
    static let videoEdgeGestureFraction: CGFloat = 1.0 / 3
    /// Seconds a drag across the picture's whole width scrubs, for a video of up to 20 minutes;
    /// a shorter one spans its whole length instead.
    static let videoScrubSecondsPerWidth: Double = 120
    /// The share of a longer video a drag across the whole width scrubs (a 45-minute episode:
    /// 4½ minutes), so crossing a film is a few swipes, not dozens.
    static let videoScrubDurationShareOfWidth: Double = 0.1
    /// How far a pinch has to go before it fills the screen (out) or fits the picture (in).
    static let videoPinchThreshold: CGFloat = 0.15
    /// The brightness / volume level shown while an edge drag sets it.
    static let videoLevelIndicatorWidth: CGFloat = 160
}

// MARK: - Design System: Corner Radius Tokens

enum DSRadius {
    /// Small radius (labels, small buttons)
    static let sm: CGFloat = 6
    /// Medium radius (buttons, input fields)
    static let md: CGFloat = 8
    /// Large radius (cards, dialogs)
    static let lg: CGFloat = 12
    /// Extra-large radius (image containers)
    static let xl: CGFloat = 16
    /// A public-library carousel card's top corners, fitted to Apple Books' store card.
    static let carouselCard: CGFloat = 35
    /// Extra-extra-large radius (large preview tiles, prominent panel buttons)
    static let xxl: CGFloat = 20
    /// A cover in the 搜索 page's lists: nearly square, as Apple Books' search draws them.
    static let searchListCover: CGFloat = 2
    /// The grey tag after a title (有聲書).
    static let titleTag: CGFloat = 3
}

// MARK: - Design System: Animation Tokens

enum DSAnimation {
    /// A strong ease-out: most of the distance is covered at the start, so the
    /// response to a tap is visible at once, and the rest is a long settle. The
    /// built-in `.easeOut` starts at under half this speed and reads as slower at
    /// the same duration.
    private static func easeOut(duration: TimeInterval) -> Animation {
        .timingCurve(0.23, 1, 0.32, 1, duration: duration)
    }

    /// Fast interactive feedback
    static let fast = easeOut(duration: 0.15)
    /// Standard transition
    static let standard = easeOut(duration: 0.28)
    /// Public-library carousel, timed off Apple Books' store card at 240 fps: it
    /// opens out of the cover with a spring that peaks at 0.23 s and overshoots ~2%,
    /// drops back to the cover's height in 0.32 s, then shrinks into it and fades.
    static let cardCarouselOpen = Animation.spring(response: 0.3, dampingFraction: 0.78)
    static let cardCarouselFadeIn = easeOut(duration: 0.1)
    static let cardCarouselDrop = easeOut(duration: 0.32)
    static let cardCarouselCollapse = easeOut(duration: 0.3)
    /// A pulled-down card let go: straight back into its cover on a gesture spring,
    /// critically damped enough not to bounce off the shelf, then faded into it.
    static let cardCarouselReturn = Spring(response: 0.35, dampingRatio: 0.9)
    static let cardCarouselFadeOut = easeOut(duration: 0.15)
    /// Slow expansion
    static let slow = Animation.easeInOut(duration: 0.4)
    /// iOS 17's zoom out of a 拼貼卡片 (`ExploreZoomPushAnimator`), a critically damped spring
    /// near the length of UIKit's own push; with Reduce Motion, the page fades in this long.
    static let zoomPushDuration: TimeInterval = 0.45
    static let zoomFadeDuration: TimeInterval = 0.25
    /// 編輯首頁 coming and going: every section on screen morphing into its card and back. A
    /// strong ease-in-out, for things that move on screen rather than enter it; the built-in
    /// one is too weak to read as one deliberate move across the whole page.
    static let homeEditMorph = Animation.timingCurve(0.77, 0, 0.175, 1, duration: 0.4)
    /// The reading menu coming up or going away, and whatever moves with it. One
    /// timing for every way the menu is shown or hidden.
    static let readerChrome = easeOut(duration: 0.2)
    /// Press feedback for pill buttons: a quick spring with a slight overshoot.
    /// Callers must skip it under Reduce Motion.
    static let press = Animation.spring(response: 0.18, dampingFraction: 0.8)
    /// Something let go of mid-drag coming to rest inside its bounds. Callers must
    /// skip it under Reduce Motion.
    static let dragSettle = Animation.spring(response: 0.35, dampingFraction: 0.85)
    /// The launch image fading away once the app is ready behind it.
    static let splashFade = Animation.easeOut(duration: 0.45)
    /// Deliberate physical open/close duration for the reader book-card transition.
    static let readerBookTransitionDuration: TimeInterval = 0.62
    /// Minimum visible settle time when a short interactive close reverses.
    static let readerBookCancellationSettleDuration: TimeInterval = 0.20
    /// Reduced-motion reader transition duration (opacity only).
    static let readerBookReducedMotionDuration: TimeInterval = 0.18
    /// The app icon popping in when Pro unlocks: overshoots a little, then settles.
    /// Callers must skip it under Reduce Motion.
    static let celebrationPop = Animation.spring(response: 0.45, dampingFraction: 0.55)
    /// One ring spreading out from the icon and fading. Callers must skip it under
    /// Reduce Motion.
    static let celebrationRing = Animation.easeOut(duration: 1.1)
    /// Delay before the second ring, so the two read as a pulse rather than one ring.
    static let celebrationRingStagger: TimeInterval = 0.25
    /// Frame spacing of the confetti's own timeline, which stops with the last piece.
    static let celebrationFrameInterval: TimeInterval = 1.0 / 60
    /// Delay between the pieces of 新手導覽's welcome page coming in, one after another.
    static let onboardingStagger: TimeInterval = 0.05
    /// The video player's controls get out of the picture's way this long after the last touch.
    static let videoControlsAutoHide: Duration = .seconds(4)
    /// How long a press on the picture lasts before it plays faster while held (legado-E).
    static let videoLongPressSeconds: Double = 0.5
    /// A swipe across the picture this quick jumps instead of scrubbing (Swiftfin).
    static let videoFlickSeconds: TimeInterval = 0.25
    /// The brightness / volume level stays this long after the drag or the button that set it.
    static let videoLevelIndicatorLinger: Duration = .seconds(1)
}

// MARK: - View Extensions

extension View {
    /// Standardized section footer styling per Apple HIG (13pt Footnote + secondary color).
    /// Used for all section-level explanatory texts to ensure proper typography,
    /// dynamic type scaling, and consistent appearance across all themes.
    func dsSectionFooter(color: Color = DSColor.textSecondary) -> some View {
        self
            .font(DSFont.footnote)
            .foregroundStyle(color)
    }
}
