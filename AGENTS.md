# AGENTS.md

Project rules for every coding agent working in this repository (Claude Code reads this file through `CLAUDE.md`).
This file holds rules only; the evidence and history behind them live in `Technotes/`.

## Project

Yuedu Reader — native iOS EPUB/TXT/RSS/web-novel reader. SwiftUI + CoreText (pages are drawn with CoreText, never a WebView), iOS 17.0+, Swift 6.0 language mode with strict concurrency `complete`, Xcode 16+.

- Swift sources live in `Modules/` and `Targets/` (file-system-synchronized groups: a file dropped into a folder joins the target, no `.pbxproj` edit). Everything compiles into the `yuedu app` target. The native macOS target `Yuedu Mac` (app shell in `Targets/YueduMac/`) compiles the same `Modules/` and `Targets/Yuedu/`, less the UIKit-only files `xcconfig/YueduMac.xcconfig` lists; what shared code needs from one of those has a stand-in of the same name in `Targets/YueduMac/Counterparts/`. Resources (`*.lproj`, assets, entitlements) live in `Resources/`.
- Targets: `yuedu app`, `yuedu appTests`, `yuedu appUITests`, `Yuedu-Reader Widget`, `yuedu app ShareExtension`, `Yuedu Mac`. The iOS scheme is `Yuedu-Reader` (not `yuedu app`); the macOS scheme is `Yuedu Mac`. Mac plan and progress: `Technotes/MacAppPlan-2026-12-14.md`.
- One engine lays out reflowable pages: the HTML/CSS engine of the YueduCoreText package (our public package, sibling checkout `../YueduCoreText`, with its own `AGENTS.md`). The app side is `Modules/Core/ReaderCore/BrowserLayout/`, where each format reaches the engine through its resource adapter (`EPUBBrowserLayoutResourceAdapter`, `OnlineBrowserLayoutResourceAdapter`, `TXTBrowserLayoutResourceAdapter`, `MarkdownBrowserLayoutResourceAdapter`). It lays out every chapter, 整章翻譯 included, one it cannot fully style degraded. Fixed-layout EPUB pages go through `FixedLayoutPageEngine`.
- The website is a separate repository, sibling checkout `../Yuedu-website`. Its claims about the app are recorded in its `docs/content-claims.md`: a change that removes or renames a user-visible feature is checked there.

| Folder | Contents |
|--------|----------|
| `Modules/Core/` | Domain logic: `ReaderCore` (the app side of page layout: `BrowserLayout`, `Scroll`, `Page`, `Annotations`, `Decorations`, `Fonts`, `FixedLayout`), `EPUB`/`TXT`/`Markdown`/`Comic` parsing, `BookSource`, `RuleEngine`, `Replace`, `TTS`, `Config` (`AppConfig` constants) |
| `Modules/Services/` | `Network`, `RSS`, `OPDS`, `Online`, `LibraryStore`, `iCloud`/`WebDAV`/`Account`, `LanServer`, `Stats`, `Migration` |
| `Modules/Features/` | SwiftUI screens: `Bookshelf`, `Library`, `Explore`, `Search`, `Settings`, `Reader` (+`iPad`/`Manga`/`TTS`), `FixedPageReader`, `BookDetail`, `BookSource`, `ChangeSource`, `RSS`, `WebBrowser`, `AI`, `Stats`, `Feedback`, `Onboarding`, `Subscription` |
| `Modules/SharedUI/` | `DesignSystem` (`DesignTokens.swift`), `Adaptive`, `Components`, `Extensions` |
| `Targets/Yuedu/SharedApp/` | App entry (`yuedu_appApp.swift`, `ContentView.swift`), app delegate, DI, `GlobalSettings` |
| `Targets/Yuedu/iPad/` | iPad-specific shell (e.g. `IPadAdaptiveRootTabStyle.swift`) |

Reader, online-reading and RSS pipelines: `Technotes/Architecture.md`. Unsure which module owns a flow: `.agents/skills/yuedu-tour/SKILL.md`.

## Build and test

Resolve the toolchain and the simulator at call time; nothing in the repo names a device, an OS version or an Xcode path.

```bash
export DEVELOPER_DIR="$(bash scripts/sim.sh xcode)"
xcodebuild -project Yuedu-Reader.xcodeproj -scheme Yuedu-Reader -destination "$(bash scripts/sim.sh dest)" build
scripts/xctest.sh -- -only-testing:'yuedu appTests/CoreTextWritingModeTests'
scripts/xctest.sh -- -only-testing:'yuedu appTests/CoreTextWritingModeTests/verticalPaginationStoresWritingModeAndVerticalGlyphAttribute()'
xcodebuild -project Yuedu-Reader.xcodeproj -scheme 'Yuedu Mac' -destination 'platform=macOS' build
```

- Run tests with `scripts/xctest.sh`, never bare `xcodebuild test`: xcodebuild idles for minutes after printing its verdict, and the script stops at the verdict. Only xcodebuild's own verdict (`** TEST SUCCEEDED **`, `** TEST FAILED **`, `** BUILD FAILED **`) means a run is done; `Test Suite 'All tests' passed` prints while Swift Testing is still running. Grep a log for the verdict before calling a run hung.
- Every `xcodebuild test` passes `-parallel-testing-enabled NO` (`xctest.sh` does): the tests share state.
- One test run per simulator: `xctest.sh` erases the simulator it tested on when the run ends, so anything a manual check needs inside the app (a theme pack, Pro) is set up again afterwards. When the default simulator is busy (another `xcodebuild` names it as its destination), create your own with `xcrun simctl create` on the same runtime under a different name, run with `YUEDU_DEST=id=<UDID> scripts/xctest.sh`, and delete it afterwards; never skip the verification instead. Runs in the same checkout still share one build database: start yours once the other run is past its build phase (its log shows `Test Suite … started`), or the build stops with `database is locked`.
- Address simulators by UDID (`sim.sh dest`), never by name. Do not pass `-derivedDataPath`. `bash scripts/sim.sh doctor` diagnoses a failed resolution.
- Unit tests live in `Tests/iOS/yuedu appTests/`, UI tests in `Tests/iOS-UI/`. Swift Testing methods are addressed by function name with `()` and no `test` prefix.
- Finish the related edits, then run the smallest directly relevant test class or method yourself; the evidence must cover the last related edit. A test run that builds the changed target is the compile evidence: no separate build or `clean` unless a specific target or configuration needs one. Full suite only when asked or when the affected scope requires it.
- A change to a file the `Yuedu Mac` target compiles (all of `Modules/` and `Targets/Yuedu/` but the files `xcconfig/YueduMac.xcconfig` lists) also passes the `Yuedu Mac` build.
- Symptoms, evidence and fixes (hangs, clones, stale test modules, toolchain drift, `RequestDenied`): `Technotes/XcodeTestRuns.md`.

## Conventions

- Reading position is `(spineIndex, charOffset)`, never a global page index: pages shift when chapters load.
- Every user-facing string goes through `localized("Key")`, and every key exists in all five `.lproj` (`zh-Hant`, `zh-Hans`, `en`, `ja`, `ko`), including `InfoPlist.strings` and `ShareExtension/*.lproj`. Checked by `ruby scripts/check_localizations.rb` (CI runs it on pull requests that change `.strings`).
- UI follows `docs/design.md` (HIG-native, not web UI); load the `yuedu-ios-design` skill when touching UI.
- Styling uses `DSColor` / `DSFont` / `DSSpacing`; never hardcode colors or fonts. `scripts/check_conventions.py` [hardcoded-style] catches RGB colors and system fonts in `Modules/Features/` and `Modules/SharedUI/`; everything else is on review.
- Only the five tab roots get a large title, and only via `rootTabTitle(_:onScroll:)`: `HomeView`, `ExploreHome`, `LibraryTabRoot`, `SettingsView` and the 搜索 tab's `SearchView(isTabRoot: true)`; 探索, 資源庫, 設定 and 搜索 pass `.minimizesBar`. Every pushed page and modal sheet uses `.inline`. `check_conventions.py` [tab-root-title] limits `rootTabTitle(` to those five files, and [title-display-mode] rejects an explicit `.large` / `.automatic` / `.inlineLarge`; a missing `.inline` is on review.
- Section-level notes, hints and limits use `Section { … } footer: { Text(…) }` with `.dsSectionFooter()`, never rows inside the section.
- A view is not done until VoiceOver reads it correctly: `docs/design.md` §7 is the checklist and §7.1 lists the traps that have shipped. Label each `Button`, never the enclosing container; decorative `Image(systemName:)` gets `.accessibilityHidden(true)`; a `Slider` gets `.accessibilityLabel` and an `.accessibilityValue` that shares the on-screen value's computed property.
- Code in a folder the Mac target compiles spells UIKit/AppKit value types through the `Platform*` aliases (`Modules/Core/Platform/PlatformTypes.swift`) and puts only genuinely iOS-only behaviour behind `#if os(iOS)`, never a second code path for the same concern.
- Services come from `AppDependencies` + `@Environment`; singletons only for caches and shared managers.
- Run `CoreTextWritingModeTests` before touching vertical (CJK) layout; vertical writing flows right to left.
- Add `#Preview` when creating or changing view code.

## Engineering rules for this codebase

- An empty or failed result is a diagnostic signal: tell "legitimately empty" from "parse or request failed" and fix the primary path. A fallback is only for genuinely external failures (site outage, anti-bot wall); it needs a precise trigger, a comment saying what real case it guards and when it can be deleted, and a mention in your summary.
- No `Task.sleep` / `asyncAfter` to let state settle; await the real signal. `check_conventions.py` [timing-wait] flags them in `Modules/` and `Targets/`.
- No `try?` that discards an error in parsing or network pipelines unless an empty result is truly equivalent; log through `AppLogger`, never wrapped in `#if DEBUG`. `check_conventions.py` [silent-try] flags `try?` in the online-source and network folders (`Core/BookSource`, `Core/RuleEngine`, `Services/Network`, `Online`, `RSS`, `OPDS`); local-format parsers and the logging rule are on review.
- A read that fails is not an empty store: only a missing file or value is empty; any other read or decode error is caught and logged through `AppLogger`, and the store does not write over what it could not read. `check_conventions.py` [silent-read] flags `try?` on a read or decode in `Modules/` and `Targets/`.
- One path per concern: all online parsing goes through `BookSourceSession.session(for:)` (one reused JS bridge per source). When fixing a data-flow bug, cover every route the flow takes (cache hit, network, fallback, pagination) or say why not.
- Views call one service-level use case; the service owns caching, concurrency, dedup and degradation. No fetch→parse→cache→store chains in SwiftUI code.
- Performance claims need numbers: `SourcePerfTrace` spans (add one if the stage is not covered), before/after milliseconds. For a vague "optimize X" request, first state the measurable goal, the constraints (no source-compat behavior change, no new cache layer, no wider WebView use) and the acceptance evidence.
- On iOS 17, a modal launched from a SwiftUI `Menu` goes through `DismissalSequencedActionChooser` and starts from its real `onDismiss`; keep the native `Menu` on iOS 18+. Read `Technotes/iOS17MenuModalPresentation.md` before changing import actions inside a menu.
- Book-source management (`BookSourceListView`) is always pushed, never presented as a sheet.
- A search result route carries the selected `SearchBook` snapshot; the destination never re-reads live `SearchAggregator.results`. Keep source-controlled detail text bounded and sanitized before layout. Read `Technotes/iOS17SearchWatchdogPostmortem.md` before changing search result rendering, routing or online detail intro presentation.

## Commits

- Before committing Swift changes, `python3 scripts/check_conventions.py` passes (it scans `Modules/` and `Targets/`, not `Tests/`). Debt only goes down: never raise the baseline; after fixing debt, lock it in with `--update-baseline`.
- A fix for a triage item (Firestore `triage/{docId}`) ends its message with a `Triage: <docId>` trailer per item, in the same last paragraph as `Co-Authored-By`; a 回饋中心 fix also ends its subject with `(FB-N)`, never `(#N)`. Then set the item `fixed` with the hash in `fixCommits`. Lifecycle and Firestore calls: `.claude/skills/triage/SKILL.md`.
- For coordinated Reader/YueduCoreText changes, "commit" includes publishing the package (its `AGENTS.md`, Releases: the `CHANGELOG.md` entry and a bare semver tag pushed), raising the app's requirement in `Yuedu-Reader.xcodeproj` and the pin in its `Package.resolved`, and testing the app against the published version before committing and pushing the app side. Until the package is published, `YUEDU_WORKSPACE=<workspace that overrides the package with the local checkout> scripts/xctest.sh` tests against the local checkout. Follow a narrower instruction (for example, no publishing) when one is given.

## Where to look

- `Technotes/Architecture.md` — architecture and pipelines; `../YueduCoreText/docs/` — the layout engine's integration and vertical-rl rules.
- `.agents/skills/legado-compat/SKILL.md` — Legado source-pack compatibility (書源適配); its scripts make the decisions.
- `Technotes/MacRelease.md` — packing, signing and publishing the Mac app's DMG (`scripts/mac_dmg.sh`, workflow `Mac DMG`).
- `Technotes/Dependencies.md` — package versions: YueduCoreText (layout engine), Readium (EPUB), SwiftSoup (HTML), vendored LNPopupUI (now-playing bar), optional GoogleSignIn, CryptoSwift, Zip.
- `CONTRIBUTING.md` — contribution process and licensing.
