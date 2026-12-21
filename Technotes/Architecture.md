# Yuedu-reader Architecture

## Overview

Yuedu-reader is an iOS EPUB/TXT/web-novel reader built with SwiftUI and CoreText.  
The app supports paged and scroll reading, bookmark annotation, TTS, RSS subscriptions, and rule-engine-based web novel sources.

## Target Structure

| Target | Description |
|--------|-------------|
| `yuedu app` | Main iOS application |
| `yuedu app Widget` | Home screen widget |
| `yuedu app ShareExtension` | Share sheet extension |
| `yuedu appTests` | Unit and integration tests |
| `yuedu appUITests` | UI tests |

## Source Layout

```
Modules/
├── Core/                  # EPUB/TXT/MD parsers, CoreText engine, BookSource, RuleEngine, TTS, Comic, Replace
├── Features/              # SwiftUI screens: Bookshelf, Reader, RSS, BookSource, Settings, Search, WebBrowser...
├── Services/              # LibraryStore, Online, WebDAV, iCloud, OPDS, Network, Account, RSS, Migration...
└── SharedUI/              # DesignSystem (DSColor, DSFont, DSSpacing), Components, Extensions, Utilities, Adaptive layout
Resources/                 # Assets.xcassets, Assets/ (book source engine JS), {en,ja,ko,zh-Hans,zh-Hant}.lproj
Targets/Yuedu/             # SharedApp, iPhone/, iPad/ entry points
```

## Reader Pipeline

Every reflowable book (EPUB, TXT, Markdown, online) is laid out by the YueduCoreText engine and
drawn with CoreText. `EPUBPageRenderer` loads the book and picks the resource adapter that feeds
the engine its chapters: `EPUBBrowserLayoutResourceAdapter`, `TXTBrowserLayoutResourceAdapter`,
`MarkdownBrowserLayoutResourceAdapter` or `OnlineBrowserLayoutResourceAdapter`
(`Modules/Core/ReaderCore/BrowserLayout/`).

### Paged Mode
```
EPUBPageRenderer → BrowserLayoutPageEngine → CoreTextPageEngineView (UIPageViewController) → BrowserLayoutPageView
```
- `BrowserLayoutPageEngine` owns the chapters' layouts, page positions and whole-book progress
- `BrowserLayoutPageView` draws a page's display list and hosts selection, links, annotations and the TTS highlight

### Scroll Mode
```
EPUBPageRenderer → ReaderScrollEngine → ReaderScrollViewController (UICollectionView) → BrowserScrollTileCell
```
- Vertical continuous scroll; a chapter is laid out once and painted in tiles

### Fixed Layout
```
EPUBPageRenderer → FixedLayoutPageEngine → FixedLayoutPageViewController
```

## Online Reading Pipeline

```
BookSourceFetcher.searchBooks()
  → AnalyzeUrl (URL construction with template variables)
  → WebFetcher (HTTP request)
  → ModernRuleEngine (CSS/XPath/Regex/JSON extraction)
  → OnlineReadingPipeline (chapter fetch + content extraction)
  → OnlineBrowserLayoutResourceAdapter → BrowserLayoutPageEngine (YueduCoreText layout)
```

## RSS Pipeline

- **Standard RSS/Atom**: `RSSFetcher` → `RSSXMLParser` → `RSSStore`
- **Legado rule-based**: `RSSFetcher` → `LegadoRSSScraper` (HTML scraping via SwiftSoup + CSS rules) → `RSSStore`
- **Import/Export**: OPML 2.0 and Legado JSON formats

## Key Design Decisions

- **Reading position identity**: Use `(spineIndex, charOffset)` not `globalPage`. Pages shift when chapters load.
- **Margin flow**: `ReaderView.pageMarginH(for:)` and the vertical margins → `ReaderRenderSettings.contentInsets` (safe area included) → `BrowserLayoutPageEngine` → the engine's layout config
- **Dependency injection**: `AppDependencies` + `@Environment` for services; singletons for caches
- **Localization**: All UI strings via `localized()`; keys in every `.lproj` (zh-Hant, zh-Hans, en, ja, ko), `InfoPlist.strings` included; `scripts/check_localizations.rb` enforces this

## Dependencies

- **Readium** (BSD) — EPUB parsing via ReadiumShared, ReadiumStreamer, ReadiumZIPFoundation
- **SwiftSoup** (MIT) — HTML parsing for RSS and rule engine
- **GoogleSignIn** (Apache 2.0) — Optional Google account sign-in
- **Fuzi** — XPath XML querying (via ReadiumFuzi)
