# CoreText Reader Notes

> History. The app's own CoreText layout engine this folder describes was removed in step 5-6 of the legacy-engine retirement (2026-12-21, `docs/browser-layout/legacy-retirement/PLAN.md`). Every reflowable chapter is now laid out by the YueduCoreText package (`../YueduCoreText/docs/`); the app side is `Modules/Core/ReaderCore/BrowserLayout/` (`Technotes/Architecture.md`). Paths and types below are kept as they were.

This directory is the contributor entry point for the paged CoreText reader. It
documents the code paths that are easiest to break when changing EPUB/TXT layout,
vertical writing, links, selection, images, or annotation rendering.

## Main Code Map

| Area | Files |
| --- | --- |
| Pagination and page ranges | `Modules/Core/ReaderCore/CoreText/CoreTextPaginator.swift`, `PaginationManager.swift` |
| A chapter's typesetters (one, or windows for a very long chapter) | `Modules/Core/ReaderCore/CoreText/CoreTextChapterFramesetter.swift` |
| Page rendering and interaction | `CoreTextPageView.swift`, `InteractionOverlayView.swift` |
| EPUB HTML/CSS to attributed text | `HTMLAttributedStringBuilder.swift`, `HTMLBuilderPipelines.swift`, `EPUBAttributedStringBuilder.swift` |
| Renderable node pipeline | `HTMLStyledASTRenderableNodeConverter.swift`, `RenderableNode.swift`, `NodeAttributedStringRenderer.swift` |
| Images, inline annotation placeholders | `RunDelegateProvider.swift`, `CoreTextChunkAttachmentExtractor.swift` |
| Vertical writing helpers | `CoreTextCommon/String+VerticalNormalization.swift`, `CoreTextCommon/VerticalLayoutConfig.swift` |
| Engine and reader bridge | `CoreTextPageEngine.swift`, `PageRenderingProvider.swift`, `ReaderView.swift` |
| Text selection and underline bookmarks | `YueduCoreText.TextSelectionManager`, `CoreTextTextAnnotation.swift` |
| Content progress metrics and performance signposts | `YueduCoreText.ReaderContentUnitMap`, `YueduCoreText.ReaderPerfTrace` |

## Supporting Notes

- [rendering-pipeline.md](rendering-pipeline.md): how content moves from EPUB/TXT/HTML into pages.
- [vertical-writing.md](vertical-writing.md): vertical-rl coordinate rules, Latin centering, inline image and annotation behavior.
- [interaction.md](interaction.md): link hit-testing, selection rects, underline drawing, and reader navigation callbacks.
- [contributing.md](contributing.md): change checklist and focused test commands.
- [performance-benchmark.md](performance-benchmark.md): reader signpost contract, synthetic corpus, and baseline capture procedure.
- [`YueduCoreText`](https://github.com/CHANG-JUI-LIN/YueduCoreText): the
  standalone Swift package consumed by the app for reusable Core Text
  typography, selection state, content metrics, and performance tracing.

## Focused Tests

Run the vertical writing suite before changing vertical layout or interaction:

> Resolve the simulator instead of naming one: `-destination "$(bash scripts/sim.sh dest)"`.
> This machine's simulators are deleted and re-installed often, and name matching picks
> silently among duplicates. `bash scripts/sim.sh doctor` diagnoses a broken lineup.

```bash
xcodebuild test \
  -project Yuedu-Reader.xcodeproj \
  -scheme Yuedu-Reader \
  -destination "$(bash scripts/sim.sh dest)" \
  -only-testing:'yuedu appTests/CoreTextWritingModeTests' \
  -parallel-testing-enabled NO
```
