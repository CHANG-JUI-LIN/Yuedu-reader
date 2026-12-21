# Yuedu Reader

Paths below are relative to the repository root. Read only the section relevant to the task.

Pages are laid out by the YueduCoreText package (sibling checkout `../YueduCoreText`; app side `Modules/Core/ReaderCore/BrowserLayout/`). Layout, CSS and vertical-writing rules live in its `AGENTS.md` and `docs/`; this file covers the app around it.

## Reader Pitfalls

### EPUB TOC Panel

- The reader TOC panel (`ReaderMenuView`) should prioritize `session.tocEntries` (from `toc.ncx` / `nav.xhtml`) over `session.chapters` (spine). See `ReaderView.applyPublicationSession`.
- `tocEntries` come from `PublicationSession.flattenTableOfContents(publication.manifest.tableOfContents)`. Each `EPUBTocEntry` has `href`, `title`, `level`.
- Map tocEntry href to spine index via `session.chapters` href matching. Strip `#fragment` from tocEntry hrefs before matching.
- Only fall back to spine chapter list when `tocEntries` is empty.
- Deduplicate consecutive identically-titled entries in the fallback path (e.g. multiple "Contents" pages from spine-only items not in toc.ncx).

### Stable Reading Position

- Do not treat `globalPage` as stable content identity. Unloaded chapters may be estimated as one page while offsets rebuild, so `globalPage` can shift.
- Use `(spineIndex, charOffset)` as the durable position identity. This matches `EPUBPageRenderer` progress persistence and avoids wrong previous-page behavior near chapter boundaries.
- Keep `globalPage` as derived display/navigation state, not the source of truth for content identity.

### Reader Fonts

- User-imported reader fonts live behind `UserFontStorageManager`, `GlobalSettings.userFonts`, and `GlobalSettings.selectedReaderFontPostScript`.
- Gate the font picker with `ReadingBook.allowsUserSelectedReaderFont`, not only `BookPipelineKind`, because online books resolve to `.html` but should still expose user fonts.
- A selected reader font reaches the layout engine through `UserReaderFontResolver` and `ReaderRenderSettings.fontPostScriptName`: it is the default font, and an online chapter's CSS `font-family` can still override it.
- Reflowable EPUB exposes the existing reader font picker. An explicitly selected font overrides authored families through the EPUB font resolvers before measurement, preserving size/bold/italic; nil restores publication fonts. Fixed-page/image content remains non-reflowable. Use the immutable ReaderRenderSettings.fontPostScriptName snapshot, not mutable globals during chapter builds.

### Reader Settings UI

- Reader UI development should use native SwiftUI/UIKit presentation by default for navigation bars, toolbar items, dismiss/close buttons, sheets, menus, pickers, and standard controls. Do not hand-roll custom circular header buttons, fake navigation bars, or bespoke chrome unless the user explicitly asks for a custom visual treatment.
- Reader settings should remain a SwiftUI/system-control surface. Prefer system `Picker`, `Menu`, `Stepper`, `Slider`, `Toggle`, `Button`, and SF Symbols; customize with tint, spacing, and grouping before creating custom controls.
- Keep `ReaderSettingsView` navigation actions system-native by default. Do not replace the standard inline title and `完成` toolbar button with custom circular header buttons unless the user explicitly requests that specific custom header.
- Keep high-frequency settings visible and low-frequency settings compact: reading mode can stay segmented, while multi-option page-turn animation is better as a `Menu` or another compact system selection.
- Do not expose vertical page margin controls in reader settings unless the product explicitly reopens that setting. The visible page margin setting is horizontal only.
- Keep line height, letter spacing, paragraph spacing, horizontal page margin, and explicit footer spacing controls together in one layout/accessibility section. If the UI exposes a `自訂` toggle for that section, disabling it should hide the advanced sliders and restore the default values.
- Footer spacing controls should be literal and inspectable: "bottom footer distance" maps to the footer view's bottom padding, while "text to footer" maps to the reader content bottom inset. Do not combine the bottom footer slider with safe-area compensation unless the UI label says so.
- Reader settings preview cards must keep stable dimensions. Let font size, line spacing, and theme update inside a fixed preview frame, but do not bind preview card height or padding to live reader margins; otherwise changing text settings makes the whole settings sheet jump.
- Theme changes in paged mode must refresh the visible page immediately. If the current page index does not change, call the engine theme update path and replace the current page view controller; otherwise the reader may only show the new colors after exiting and re-entering.

### Reader Overlay Controls

- Keep the bottom reader menu in `ReaderBottomControlBar` as a presentational SwiftUI component. `ReaderView` should own reader navigation, chapter state, download/source/TTS sheets, and persistence; pass only bindings, display strings, derived booleans, and callbacks into the bar.
- Local bottom-bar UI state such as brightness expansion and slider draft progress can live inside `ReaderBottomControlBar`; actions that mutate reading position, source state, brightness synchronization, or sheets should call back into `ReaderView`.

### TTS Media Controls

- For reader TTS system media controls, keep `AVAudioSession`, `MPNowPlayingInfoCenter`, and `MPRemoteCommandCenter` ownership centralized in `TTSCoordinator`; lower-level engines such as `TTSManager` and `HTTPTTSEngine` should only play, pause, resume, and stop their audio source.
- The main app `Info.plist` must include `UIBackgroundModes` with `audio`; verify the built `.app/Info.plist`, not only project build settings, because array-valued Info.plist keys may not be generated correctly from scalar `INFOPLIST_KEY_*` settings.
- Activate the audio session only when TTS playback starts. Use `.playback` with `.spokenAudio`; avoid `.duckOthers` or `.mixWithOthers` when TTS should appear as the active Control Center media source.
- Remote command handlers should dispatch back to the main queue before touching `AVSpeechSynthesizer`, `AVPlayer`, published state, or reader callbacks. Pause should keep the audio session and Now Playing card alive with playback rate `0`; stop should clear Now Playing and deactivate the session.
- `MPRemoteCommandCenter` and `MPNowPlayingInfoCenter` are global system surfaces, not per-view objects. If settings test playback and reader chapter playback each create a `TTSCoordinator`, the active playback coordinator must explicitly claim ownership and re-register remote commands on every start/resume. Only the active owner should write Now Playing, disable commands, clear Now Playing, or deactivate the audio session; otherwise a settings-test coordinator can leave the chapter player visible on Dynamic Island but unable to pause from system controls.
- Prefer HTTP TTS audio playback over `AVSpeechSynthesizer` for Control Center, lock screen, Dynamic Island, and reliable pause/resume. `CustomHTTPProvider` reads `GlobalSettings.httpTtsUrlTemplate`; templates support `{{text}}`, `{{title}}`, and `{{speakSpeed}}`.
- For local backend testing from a real iPhone, do not use `localhost`; use the Mac's LAN IP, for example `http://<mac-lan-ip>:5001/tts?text={{text}}`. The app `Info.plist` already allows arbitrary loads and local networking.
- Treat TTS previous/next controls as segment controls inside `HTTPTTSEngine`, not reader page controls. The engine should publish current segment index/total/text through `TTSCoordinator`, and `ReaderView` uses the current segment text to drive the playback highlight.
- The playback highlight finds the current segment's text in the page's source range and draws it in the style 朗讀高亮 sets (`ReaderPlaybackHighlightStyle`, `ReaderPlaybackWashView` on `BrowserLayoutPageView` and `BrowserScrollTileCell`). This is whole-segment highlighting; word-level karaoke needs provider timestamps or a separate time-to-index estimator.
- `CustomHTTPProvider` resolves `{{speakSpeed}}` as an Edge TTS style percentage string such as `+0%`, `+30%`, or `-20%`, not the earlier `0.50` float. Keep HTTP backend templates and settings copy aligned with that format.
- `HTTPTTSEngine` should merge punctuation-only chunks into the previous speakable chunk; `containsSpeakableContent` uses letters and digits as the speakable-content test.
- Segment skip actions should publish the new segment index before starting playback and a background task, otherwise the panel or system media surfaces can briefly show the old segment.
