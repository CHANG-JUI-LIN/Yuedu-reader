import SwiftUI
#if canImport(UIKit)
import UIKit
#elseif canImport(AppKit)
import AppKit
#endif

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
    static let feedbackNeedsInfo = Color(platformColor: .systemTeal)
    /// A swipe action's fill, for an action that is not destructive and has no colour of its
    /// own: the system blue, whatever the theme. The system draws a swipe action's symbol and
    /// title white and gives no way to change them — `.tint` is its only documented lever — so
    /// the fill cannot follow the accent: an imported pack's near-white accent put white on
    /// F5F5F5 at 1.09 (feedback #77; maintainer's call, 2026-10-26).
    static let swipeAction = Color(platformColor: .systemBlue)

    // ── Custom explore layouts ──
    /// Each layout's hue on its tile in 新增元件, one per layout.
    static let layoutFeaturedCards = Color(platformColor: .systemBlue)
    static let layoutRanking = Color(platformColor: .systemTeal)
    static let layoutGrid = Color(platformColor: .systemGreen)
    static let layoutCarousel = Color(platformColor: .systemCyan)
    static let layoutPagedRanking = Color(platformColor: .systemIndigo)
    static let layoutMultiCategoryRanking = Color(platformColor: .systemOrange)
    static let layoutWaterfall = Color(platformColor: .systemPink)

    // ── Text ──
    // Themed the same way the surfaces below are: an appearance theme (or an
    // imported appearance pack) may author all three levels, and anything that
    // does not resolves to the exact system label colors it used before —
    // `Color.primary` is `.label` and `Color.secondary` is `.secondaryLabel`, so
    // a theme without text colors paints identically to the old constants.
    // Each is made once, like the `DSUIColor` it wraps (see there).
    /// Primary text (auto-adapts to light/dark mode)
    static let textPrimary = Color(platformColor: DSUIColor.textPrimary)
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
    static var nowPlayingPillFill: Color { Color(platformColor: .label) }
    static var nowPlayingPillText: Color { Color(platformColor: .systemBackground) }
    /// `DSUIColor.nowPlayingBarControl`.
    static var nowPlayingBarControl: Color { Color(platformColor: DSUIColor.nowPlayingBarControl) }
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
    static let textSecondary = Color(platformColor: DSUIColor.textSecondary)
    /// Third-level text (footnotes, metadata) — the level iOS calls `tertiaryLabel`.
    static let textTertiary = Color(platformColor: DSUIColor.textTertiary)
    /// Disabled text — 弱文字, the level iOS gives tertiary content. This was
    /// `Color.secondary` at half opacity: the same 30% of the label colour that
    /// `tertiaryLabel` is, so a theme without text colours draws exactly what it did.
    static let textDisabled = textTertiary

    // ── Background ──
    // When an app appearance theme is active these retint the whole app; with
    // no theme (classic) they resolve to the exact system colors as before.
    /// Page background
    static let background = Color(platformColor: DSUIColor.background)
    /// Group / card background
    static let surface = Color(platformColor: DSUIColor.surface)
    /// Tertiary background (nested groups)
    static let surfaceTertiary = Color(platformColor: DSUIColor.surfaceTertiary)
    /// Grouped content background
    static let groupedBackground = Color(platformColor: DSUIColor.groupedBackground)
    /// The dim over the store behind the public-library card carousel.
    static let cardCarouselDim = Color.black
    /// A carousel card's primary action, white with black text in every card colour
    /// and appearance, as Apple Books' 取得.
    static let cardPrimaryActionFill = Color.white
    static let cardPrimaryActionLabel = Color.black
    /// A card that sits quietly on the page, as Apple Books' store draws a reader's review: a
    /// translucent system fill, so it differs from whatever page background a theme paints.
    static let quietCardFill = Color(platformColor: .tertiarySystemFill)
    /// Neutral gray fill for controls that must not inherit an appearance-theme tint.
    static let neutralControlFill = Color(platformColor: DSUIColor.neutralControlFill)
    /// Pressed-state fill layered inside `neutralControlFill` controls (pre-iOS 26 fallback).
    static let neutralControlPressedFill = Color(platformColor: .systemGray3)

    // ── Borders & Separators ──
    /// Thin separator
    static let separator = Color(platformColor: DSUIColor.separator)
    /// Light border
    static let border = Color(platformColor: DSUIColor.border)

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
    static let readerSearchHit = Color(platformColor: DSUIColor.readerSearchHit)

    /// Shadow under an app icon shown in the app.
    static let appIconShadow = Color.black.opacity(0.12)

    /// A site with no icon on the browser's start page: its first letter, white on grey,
    /// as Safari draws one. The tile is decorative — the site's name sits under it.
    static let browserMonogramFill = Color(platformColor: .systemGray2)
    static let browserMonogramForeground = Color.white
    /// A 首頁配置 without a photo: the first letter of its name, white on grey, the same tile.
    static let homeConfigurationMonogramFill = Color(platformColor: .systemGray2)
    static let homeConfigurationMonogramForeground = Color.white
    /// 編輯首頁's frame round a section, the section drawn on it as on the home: a grey a step
    /// darker than the page, as the maintainer's reference (2026-10-27), so a white card in the
    /// section stands apart from it. A system fill, so a theme's page background shows through;
    /// a darker one in dark mode, where the lighter one is a card's own #1C1C1E.
    static let homeEditorFrame = Color(platformColor: PlatformColor { traits in
        traits.userInterfaceStyle == .dark ? .systemFill : .tertiarySystemFill
    })
    /// What a section of 探索's home deepens to at its foot, from nothing at its head, so each
    /// section stands apart from the next (maintainer, 2026-11-14, after Apple Books' store: its
    /// sections run #FEFEFE to #EEEEEE, measured from a recording). Laid over the page, so a
    /// theme's page colour or picture shows through. Dark has no reference: a lightening of the
    /// same perceived step (L* about 6).
    static let homeSectionShade = Color(platformColor: PlatformColor { traits in
        traits.userInterfaceStyle == .dark ? PlatformColor(white: 1, alpha: 0.07) : PlatformColor(white: 0, alpha: 0.065)
    })

    /// Ring and check of the selection mark on a shelf cover — white, as Apple Books
    /// draws it, whatever the cover and appearance.
    static let coverSelectionMarkForeground = Color.white
    /// Disc inside a selected cover's mark, behind the white check.
    static let coverSelectionMarkFill = Color.black
    /// Soft halo behind the mark, so the white ring still reads on a white cover.
    static let coverSelectionMarkShadow = Color.black.opacity(0.35)

    /// Lettering on a book's spine on the shelf: light on a deep cover colour, dark on a pale
    /// one, whatever the appearance (`BookSpineGround`).
    static let spineInkLight = Color.white
    static let spineInkDark = Color.black.opacity(0.86)
    /// A spine's outline, so a pale book reads on a pale page and a black one on a dark page.
    static let spineRim = Color(platformColor: PlatformColor { traits in
        traits.userInterfaceStyle == .dark ? PlatformColor(white: 1, alpha: 0.26) : PlatformColor(white: 0, alpha: 0.22)
    })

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
    static let neutralControlFill = PlatformColor.systemGray5

    /// `DSColor.separator`.
    static let separator = themed(\.appSeparator, fallback: .separator)
    /// `DSColor.border`.
    static let border = themed(\.appBorder, fallback: .systemGray4)

    /// `DSColor.readerSearchHit`.
    static let readerSearchHit = ReaderMarkColor.searchHit

    /// A 段評 bubble the site marks hot: the app's own bubbles, and a style's empty emphasis
    /// slot. One fixed colour, as it is baked into the bubble's picture on a day or a night page.
    static let commentBubbleHot = PlatformColor(red: 0xF0 / 255.0, green: 0x60 / 255.0, blue: 0x60 / 255.0, alpha: 1)

    /// The now-playing bar's ⏸ and ⏭: ink like its title, as Apple Books and Apple Music draw
    /// them, never the accent the bar would otherwise take from the window.
    static let nowPlayingBarControl = PlatformColor.label

    /// Resolves one authored text level as a **dynamic** color, falling back to the
    /// system label for any appearance whose theme did not author the trio. Kept
    /// separate from `themed(_:fallback:)` because text colors are optional on the
    /// preset: a theme opts in, where every theme always has surface colors.
    private static func themedText(
        _ keyPath: KeyPath<AppearanceThemeTextColors, PlatformColor> & Sendable,
        fallback: PlatformColor
    ) -> PlatformColor {
        PlatformColor { traits in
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
        _ keyPath: KeyPath<AppearanceThemePreset, PlatformColor> & Sendable,
        fallback: PlatformColor
    ) -> PlatformColor {
        PlatformColor { traits in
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
        if #available(iOS 27, macOS 27, *) {
            return GlobalAppTypography.font(.title3, weight: .bold)
        }
        return GlobalAppTypography.font(.title2, weight: .bold)
    }
    /// A `ContentUnavailableView` description, in the style the view gives it: Subheadline
    /// through iOS 26, Title 3 on iOS 27 (measured as above).
    static var unavailableDescription: Font {
        if #available(iOS 27, macOS 27, *) {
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

// MARK: - Design System: Animation Tokens

enum DSAnimation {
    /// How long a passing message stays over a Mac window: as long as iOS shows one.
    static let macToastDuration: Duration = .seconds(2)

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
    /// 書脊 layout: the book pulled out of the shelf and turned to face the reader before
    /// `readerBookTransitionDuration` plays, which starts this much before the turn ends; and
    /// the way back in on a close.
    static let readerSpineLeadDuration: TimeInterval = 0.36
    static let readerSpineLeadOverlap: TimeInterval = 0.05
    static let readerSpineReturnDuration: TimeInterval = 0.34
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
    /// The video player's controls get out of the picture's way this long after the last touch, or
    /// after the video starts playing.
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
