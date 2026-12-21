# Tests removed or ported while the legacy engine was deleted (5-3, 5-6)

Each line names a test that exercised the legacy layout engine, what it checked, and what checks that behaviour now on the browser engine. `NOT COVERED` marks live behaviour that lost its only test; those are the candidates for new browser-engine tests.

## 5-3

Deleted in 5-3a (ported helper made them meaningless):
- CoreTextScrollTests.horizontalRTLRestoresTheColumnNotTheChunk → BrowserVerticalReaderRouteTests.scrollReopensOnTheColumnHoldingThePosition(shortColumn:) (same two cases, browser engine).

Deleted in 5-3b (they drove the scroll engine's legacy branch, which is gone):
- CoreTextScrollTests
  - verticalRTLScrollCoverFitsViewportWidthInsteadOfTextExtent — legacy image-only chunk sized to the viewport. Every EPUB chapter has been the browser engine's in scroll since 0.47, which lays an <img> out by the book's CSS (render the source faithfully); no viewport cap exists to test. Vertical tiles are one screen wide (controller `currentTileExtent`).
  - scrollEngineWarmsNearbyChunks — warmChunks / frame warmer leave the engine.
  - scrollEngineCarriesChapterBackdropIntoSlicedChunks, scrollEngineAppliesViewportExtentToBackdropChapter — legacy backdrop carried in chunks. Browser scroll backdrop: BrowserScrollPageBackgroundTests (host shows it, sized to one screen, fixed stays, scrolling repeats one page per screen). Short-chapter padding to one viewport was a legacy-only notion; browser chapters have had their natural height in scroll since 0.47 (no change in 5-3b).
- ReaderWidthFollowsWindowTests.scrollImagePageIsCappedByTheViewportNotTheScreen — the legacy image-page cap (viewport − 80). Same reason as the cover test.
- ChapterDocumentStoreTests.readerEnginesShareTheInjectedStore, scrollChapterRefreshRebuildsDocument — the document store leaves the scroll engine. Browser re-layout of a changed chapter: invalidateChapterDocument(at:) → pages.discardScrollChapter(at:) (CoreTextScrollOnlineCacheTests).
- CoreTextChunkFramesetterOwnershipTests.engineWarmNeverSharesTheChaptersFramesetter — the engine's chunk warm goes.
- ReaderArchitectureBenchmarkTests scroll part — legacy slicing benchmark.
- ReaderScrollPresentationTests legacy route argument (browserRoute: false) — one route left.
- EPUBEngineLoadingBenchmarkTests "legacy-scroll" route — one route left.
- RenderFidelityOracleTests legacy capture branch and its helpers (legacyContent, legacyNotes, LegacyNote, LegacyText, noteContent, inkExtent, appendRuns, appendVerticalRuns) — approved; a chapter without a browser layout now throws.
- PlaceholderSnapshotProbeTests (scratch) — removed from W.

## 5-6

- `HTMLCJKSeparatorPreservationTests` — deleted whole file: kept whitespace between two Han characters in the legacy builder's output. Covered now by: YueduCoreText keeps the separators (the package's text tests); NOT COVERED in the app.
- `MockAttributedStringBuilder` (in `BrowserLayoutPageEngineTests`) and its `buildCounts.isEmpty` checks in eight browser suites — removed: no engine builds through a legacy builder any more, so the checks proved nothing.
- `MemoryFootprint` — moved from the app into the test target (only tests read it).

Cross-file check: every non-private declaration in the 43 files was grepped across the test folder; the only hits outside
the files themselves are comments (`CoreTextScrollTests.swift:1067` names `ScrollChunkSeamSpacingTests`,
`CoreTextRubyRedrawTests.swift:158` and `ReaderPageTurnSmoothnessTests.swift:74` name `CoreTextSharedLayoutConcurrencyTests`).
No other test file uses a type or helper declared in these files.

### BottomJustifyPaginationTests.swift — deleted whole file
All nine tests call `CoreTextPaginator.paginate/paginateFirstPage` and read `PageLayoutArtifact.lineOrigins`.
(App test `BrowserBottomJustifyEngineTests` holds one test; the rest of the coverage is in the package suite
`YueduCoreText/Tests/YueduCoreTextTests/Engine/BrowserBottomJustifyTests.swift`.)
- filledPagesReachTheBottom — deleted: legacy paginator spreads leftover space evenly over line gaps. Covered now by: YueduCoreText BrowserBottomJustifyTests.fullPagesEndOnTheContentBottomWithEvenGaps (first baseline fixed, each gap grows by the same step); BrowserBottomJustifyEngineTests.fullEPUBPagesEndOnTheContentBottom (through the app engine)
- lastLineReachesTheFooterBand — deleted: legacy CTFrame path keeps the bottom inset instead of rounding the column to the line grid. Covered now by: BrowserBottomJustifyEngineTests.fullEPUBPagesEndOnTheContentBottom (ink bottom == renderSize.height − insets.bottom, with 12 pt insets — not with the reader's real footer-band geometry)
- chapterEndIsNotStretched — deleted: legacy last page keeps natural origins. Covered now by: YueduCoreText BrowserBottomJustifyTests.theLastPageKeepsItsLines
- forcedBreakPageIsNotStretched — deleted: legacy `HTMLAttributedStringBuilder.pageBreakAttribute` page. Covered now by: NOT COVERED: no browser test checks that a page cut short by a forced `break-before/after: page` keeps its natural lines (the package only justifies on line overflow, `PageFragmentation.swift` ~1621, so it holds by construction, but nothing asserts it)
- pageBeforeBlockImageIsNotStretched — deleted: legacy RunDelegate image placeholder page. Covered now by: YueduCoreText BrowserBottomJustifyTests.aPageLeftForABlockImageKeepsItsLines
- backgroundBoxesFollowJustifiedLines — deleted: legacy blockRenderables vs justified origins. Covered now by: YueduCoreText BrowserBottomJustifyTests.aBackgroundBoxStillHoldsItsLines
- firstPageLayoutMatchesFullLayout — deleted: legacy `paginateFirstPage` vs `paginate`. Covered now by: YueduCoreText BrowserBottomJustifyTests.sessionAndBatchJustifyTheSamePages (incremental session pages == batch pages)
- offKeepsNaturalOrigins — deleted: legacy off-setting origins + separate cache entry. Covered now by: BrowserBottomJustifyEngineTests.fullEPUBPagesEndOnTheContentBottom (asserts the `bottomJustify = false` pages stop short of the content bottom); the cache-entry half is legacy-only
- appearanceUpdateKeepsJustifiedOrigins — deleted: legacy `ChapterLayout.withUpdatedColors`. Covered now by: legacy-only, nothing to cover
- helpers renderSize/chapter/lastLineBottom/frameOrigins — removed with the file (private)

### BrowserLayoutPageDiffDiagnosticsTests.swift — deleted whole file
- diagnoseQuanzhiPageCountDiff — deleted: disabled debug dump comparing browser vs `EPUBAttributedStringBuilder`+`CoreTextPaginator` page text; asserts nothing. Covered now by: legacy-only, nothing to cover
- helper `Array[safe:]` — removed (private extension, only this test used it)

### BrowserLayoutParityDebugTests.swift — deleted whole file
- debugRemainingParityFailures — deleted: disabled debug dump of browser vs `EPUBAttributedStringBuilder` text diffs; asserts nothing. Covered now by: legacy-only, nothing to cover

### ChapterDocumentStoreTests.swift — deleted whole file
`ChapterDocumentStore`, `ChapterDocumentRequest`, `AttributedStringBuilding`, `CoreTextPageEngine` are all gone; the store was the legacy engine's shared attributed-document cache.
- concurrentConsumersShareOneBuild — deleted: legacy page+scroll share one attributed build. Covered now by: legacy-only, nothing to cover (the browser engine has no shared attributed document)
- pagedChapterDataChangeRebuildsDocument — deleted: `CoreTextPageEngine.notifyChapterDataChanged` rebuild. Covered now by: BrowserChapterReplacementTests.replacedMidLayout (new chapter text after `notifyChapterDataChanged`, page draws it)
- layoutSettingsInvalidateIdentity — deleted: legacy store revision keyed by settings. Covered now by: legacy-only, nothing to cover
- boundedCacheUsesLRUEviction — deleted: legacy store LRU. Covered now by: legacy-only, nothing to cover
- invalidationRebuildsDocument — deleted: legacy store invalidateAll. Covered now by: legacy-only, nothing to cover
- chapterInvalidationIsTargeted — deleted: legacy store invalidate(spineIndex:). Covered now by: legacy-only, nothing to cover
- helpers makeRequest, ChapterDocumentBuildProbe, ChapterDocumentTestBuilder, MutableChapterDocumentTestBuilder — removed (private, file only)

### ChapterTitleAttributedBuilderTests.swift — deleted whole file
- advancedCSSBottomSpacingUsesLastVisibleParagraph — deleted: `ChapterTitleAttributedBuilder.applyBottomSpacing` on attributed paragraph styles (type gone). Covered now by: OnlineChapterHTMLTests.titleTemplateSpacing (進階樣式 template: 下距 under the template's last line, 段距 neither inside nor under it)

### ChapterTitleTopSpacingTests.swift — deleted whole file
Every route measured the title line via `CoreTextPaginator.paginate` + `layout.framesetter` CTFrame origins, on strings from `TXTLazyAttributedStringBuilder`, `OnlineProviderAttributedStringBuilder`, `NodeAttributedStringRenderer` (all gone). A port would be a new browser-engine test per route, not a small change.
- txt — deleted: TXT legacy builder title moves with 上距. Covered now by: NOT COVERED on the TXT route: no test lays out a TXT chapter through `TXTBrowserLayoutResourceAdapter` and checks that 上距 moves the title. (The TXT title is `OnlineChapterHTML.titleHTML` under the same reader title sheet as an online chapter, which OnlineChapterHTMLTests.titleFollowsTheReader checks on the online route; the locked LegacyTXTTextTests has a `.top0` variant but only rebuilds the legacy string.)
- onlinePlain — deleted: online plain-text legacy builder title moves with 上距. Covered now by: OnlineChapterHTMLTests.titleFollowsTheReader (title documentRect.minY == 上距 30; HTML body, not a plain-text body)
- onlineHTML — deleted: online HTML legacy builder title moves with 上距. Covered now by: OnlineChapterHTMLTests.titleFollowsTheReader
- onlineReplaceRulesSkipTitleBlock — deleted: legacy online builder ran rules over the body only. Covered now by: OnlineChapterHTMLTests.rules ("The title is never a rule's" case)
- epubHeading — deleted: `NodeAttributedStringRenderer` h1 moves with 上距. Covered now by: ReaderChapterTitleEngineTests.offPutsTheReadersSizeAndSpacingOverTheBooks (上距 moves the EPUB title by 30)
- helpers title/renderSize/insets/style/settings/titleTop/assertMoves, `TopSpacingStubProvider` — removed (private, file only)

### ContentRevisionPaginationTests.swift — deleted whole file
All seven tests exercise `ContentRevision` / `AttributedChapterBuildResult.revision` and `CoreTextPaginator`'s layout cache and fingerprinting (all gone).
- buildResultRevisionIdentity — deleted: `AttributedChapterBuildResult` revision identity. Covered now by: legacy-only, nothing to cover
- explicitRevisionSkipsFingerprinting — deleted: paginator fingerprint provider. Covered now by: legacy-only, nothing to cover
- legacyPaginationStillFingerprintsContent — deleted: paginator fingerprint provider. Covered now by: legacy-only, nothing to cover
- differentExplicitRevisionsUseDifferentLayouts — deleted: paginator cache key. Covered now by: legacy-only, nothing to cover
- differentLegacyFingerprintsUseDifferentLayouts — deleted: paginator cache key. Covered now by: legacy-only, nothing to cover
- sameRevisionWarmRequestHitsCache — deleted: paginator warm cache. Covered now by: legacy-only, nothing to cover
- swappedSideMarginsMissCache — deleted: paginator cache key includes left/right insets. Covered now by: NOT COVERED: no browser-engine test checks that a settings change that only swaps the left and right insets (same width) lays the chapter out again (ReaderRenderRefreshTests.renderSettingsClassifyRefreshIntent only checks a font-size change is `.layout`)
- helpers makeBuildResult/makeAttributedString — removed (private)

### CoreTextChapterFramesetterTests.swift — deleted whole file
All tests exercise `CoreTextChapterFramesetter` windowed typesetters against `CoreTextPaginator.computeLayout` / `CoreTextChunkSlicer.slice`.
- windowedPagesMatch — deleted: windowed vs single typesetter pages. Covered now by: legacy-only, nothing to cover (the browser engine has no framesetter windows)
- windowedChunksMatch — deleted: windowed vs single typesetter scroll chunks. Covered now by: legacy-only, nothing to cover
- firstPageBuildsOneWindow — deleted: `paginateFirstPage` builds one window. Covered now by: legacy-only, nothing to cover
- sharesCoverTheChapter — deleted: `CoreTextChapterFramesetter.shares`. Covered now by: legacy-only, nothing to cover
- helpers lines/layout/chapter/dialogue — removed (private)

### CoreTextChunkFramesetterOwnershipTests.swift — deleted whole file
- measureFramesetterOwnershipOptions — deleted: benchmark of sharing the slicer's framesetter vs `CoreTextChapterFramesetter`. Covered now by: legacy-only, nothing to cover
- warmedAndMaterializedFramesMatchTheSlicersLinesAndPixels — deleted: `CoreTextFrameWarmer`/`CoreTextChunkDrawView` frames vs slicer lines. Covered now by: legacy-only, nothing to cover
- helpers lineGeometry/render/txtChapter/styledChapter — removed (no other file uses them)

### CoreTextChunkSlicerCorpusSweepTests.swift — deleted whole file
- sweepCorpus — deleted: temporary diagnostic sweep slicing every corpus EPUB with `EPUBAttributedStringBuilder` + `CoreTextChunkSlicer`, reporting empty chunks. Covered now by: legacy-only, nothing to cover
- Note: it read `CoreTextChunkSlicerImageLineTests.directory/fidelity/appDefaults/screen/diagnose` from `CoreTextChunkSlicerImageLineTests.swift` (not in my list); nothing in that file depends on this one.

### CoreTextPagedScrollAppearanceTests.swift — deleted whole file
- authoredCompositionMatchesScroll — deleted: legacy `CoreTextPageView.renderPage` vs `CoreTextChunkSlicer.extractBlockRenderables` paint parity on one frame. Covered now by: BrowserScrollDocumentTests.scrollFlowCarriesTheSameTextAsPagedLayout (text only) and BrowserExternalEmbedTests.scrollDrawsTheSamePictureAsPages (pictures); NOT COVERED: paged-vs-scroll parity of authored fixed-height fills / nested backdrops on the browser engine

### CoreTextPaginatorRetentionTests.swift — deleted whole file
- retentionIsBoundedWhileReading — deleted: `CoreTextPaginator` layout retention across `CoreTextPageEngine` chapter reads. Covered now by: BrowserChapterRetentionTests ("reading on lets go of chapters more than two away, and a chapter shown again is laid out again")
- memoryWarningDropsPaginatorLayouts — deleted: memory warning purges paginator + `LayoutCache`. Covered now by: legacy-only, nothing to cover (no paginator cache on the browser engine)
- storedDocumentStillHitsTheCache — deleted: paginator cache hit via `ChapterDocumentStore`. Covered now by: legacy-only, nothing to cover
- Note: used `MockAttributedStringBuilder`, which is no longer declared anywhere in the test folder (also used by CurlRepaginationNeighbourTests, mine, and BrowserVerticalReaderRouteTests, not mine)

### CoreTextSharedLayoutConcurrencyTests.swift — deleted whole file
- ownFramesetterReproducesTheLayoutsPages — deleted: `CoreTextPageView.makePageFrame` with an own `CoreTextChapterFramesetter` vs `CoreTextPaginator` layout. Covered now by: legacy-only, nothing to cover
- backgroundRendersRacingMainThreadMatchSerialDraw — deleted: `CoreTextPagePrerenderer` / `CoreTextPageEngine.renderImage` racing main-thread draws of one shared layout. Covered now by: legacy-only, nothing to cover (display lists are immutable; no shared CTFramesetter)
- helpers LayoutBox/race/paginate/render/bytes/sameLine(s)/describeDifference/queryLines/chapterText — removed (private)
- Note: comments in `CoreTextRubyRedrawTests.swift:158` and `ReaderPageTurnSmoothnessTests.swift:74` (not mine) still name this suite.

### CoreTextSliceMetricsTests.swift — deleted whole file
- horizontalSlicingAttributesCost — deleted: `CoreTextChunkSlicer` / `CoreTextSliceMetrics` cost attribution. Covered now by: legacy-only, nothing to cover
- verticalSlicingReportsProbeFrames — deleted: slicer probe-frame metrics. Covered now by: legacy-only, nothing to cover
- emptyChapterReportsNoLayoutWork — deleted: slicer metrics on an empty chapter. Covered now by: legacy-only, nothing to cover
- logDetailKeepsDeterministicSchema — deleted: `CoreTextSliceMetrics` log schema. Covered now by: legacy-only, nothing to cover

### CurlBoundaryBreadcrumbTests.swift — ported
- curlNilNeighbourIsRecorded — ported: the subject is the live curl data source in `CoreTextPageEngineView.Coordinator` (`curl no page` breadcrumb, `CoreTextPagedView.swift` ~2413); only the harness engine changed. `CoreTextPageEngine(attributedBuilder: MockAttributedStringBuilder(...), offsetStore:)` → `BrowserLayoutPageEngine(resource: MockBrowserLayoutResource(chapters: [one chapter of 80 `<p>Reading page.</p>`]), settings: EPUBTestFixtures.renderSettings(), mode: .browserAuto)` (construction copied from ReaderPlaceholderNeighboursTests); the temp `CharOffsetStore` directory is gone. Assertions unchanged.

### CurlRepaginationNeighbourTests.swift — ported
- curlNeighboursFollowReadingPosition — ported: the subject is the live curl data source stepping by reading position after an earlier chapter repaginates. Engine swapped as above, three chapters as `<p>` paragraphs (20 × "Opening page.", 600 × "一", 120 × "Reading page."). The shift still happens: the browser engine counts a chapter not laid out as 1 page (`BrowserLayoutPageEngine.rebuildOffsets`) and `start` lays out only chapter 0; the test's own `try #require(visiblePage != …globalPageIndex)` guards it. Assertions unchanged.

### RetiredCurlPageViewControllerTests.swift — ported
- dismantleDisablesBuiltInCurlGestures — ported: the subject is the live `CoreTextPageEngineView.dismantleUIViewController`; engine swapped as above, assertions unchanged.

### ReaderOpeningTargetReplayTests.swift — ported
- chapterLandingAfterTurnKeepsTurnedPage — ported: the subject is the live paged host / navigator (external target placed once, feedback #112). Engine swapped to `BrowserLayoutPageEngine` over a `MockBrowserLayoutResource` of 4 chapters × 120 paragraphs (same text as before). The opening/turned positions were read from `engine.layouts[2].pageRanges` (legacy `ChapterLayout`); now `engine.readingPosition(forPage: chapterStart + 1/+2)` with `chapterStart = engine.pageIndex(for: .chapterStart(2))` and `engine.lastPageIndex(ofChapter: 2)` for the ≥4-page precondition. The page VC's `coreTextReadingPosition` is built from the same offsets, so the equality checks still hold.
- helper OpeningTargetBuilder (legacy `AttributedStringBuilding` actor) — removed, replaced by `openingTargetResource(chapterCount:)`

### EPUBAnchorOffsetTests.swift — ported
- blockAndInlineAnchors — ported: anchors on `<h3 id>`, `<div id>` and inline `<span id>` resolving to distinct increasing offsets is live (TOC fragments). `HTMLAttributedStringBuilder().build(...).anchorOffsets` → `BrowserLayoutPageEngine` over a one-chapter `MockBrowserLayoutResource` + `engine.charOffset(forSpine: 0, fragment:)` (construction copied from BrowserLayoutPageEngineTests.anchorNavigation / ReaderPlaceholderNeighboursTests). Assertions unchanged.
- helper config() (`HTMLAttributedStringBuilder.Config`) — removed

### EPUBStyledCoverTests.swift — deleted whole file
- detectsStyledSVGImageCoverPage — deleted: `HTMLAttributedStringBuilder` `imagePage` cover detection (no `imagePage` concept left in `Modules`). Covered now by: BrowserLayoutImageTests.svgWrappedCoverRendersAsImageAndScannerAcceptsIt (SVG-wrapped `<image>` cover drawn as a picture on the browser engine)

### EPUBInteractivePlaceholderTests.swift — deleted whole file
- quizBindingsRenderInteractivePlaceholderAndFallbackText — deleted: `EPUBAttributedStringBuilder` marks `<object type=application/x-epub-quiz>` with `HTMLAttributedStringBuilder.unsupportedInteractiveAttribute` (legacy attribute) and keeps the fallback text. Covered now by: YueduCoreText EmbeddedContentTests.canvasObjectsAndEmbedsNeedNoHost ("an object that loads nothing shows its fallback"); and EPUBPipelineParityTests.unifiedIRPipelineRendersOfficialSampleFixtures (ported: the `quizBindings` fixture's fallback text "Gas Giants" through the app's EPUB adapter on the browser engine); the placeholder attribute is legacy-only.

### EPUBChapterFontSnapshotTests.swift — deleted whole file
All four drive `NodeAttributedStringRenderer` / `HTMLAttributedStringBuilder.buildStyledAST` / `HTMLStyledASTRenderableNodeConverter` / `EPUBAttributedStringBuilder` and read fonts out of the attributed string.
- rendererResolvesFontsOffTheMainThread — deleted: legacy renderer's `resolvedFont` hook runs off main. Covered now by: BrowserLayoutThreadSafetyTests.chapterFontResolverResolvesOffTheMainThreadLikeOnIt (the EPUB adapter's chapter font resolver gives the same fonts off main as on it, embedded face `YueduEmbedded-`)
- chapterRenderWhileOtherFacesRegisterOnMain — deleted: legacy render racing `EPUBStyleResolver.registerFontFaces` (TSan case). Covered now by: BrowserLayoutThreadSafetyTests.documentFontResolverResolvesEachTupleOnceAcrossThreads (resolver concurrency); NOT COVERED: a browser chapter laid out while other chapters register `@font-face` faces on the main actor keeps its embedded face
- chapterBuiltWhileOtherChaptersRegisterFontsKeepsItsEmbeddedFace — deleted: same race through `EPUBAttributedStringBuilder`. Covered now by: NOT COVERED (as above)
- benchmarkHeavyCSSChapterBuild — deleted: env-gated legacy build benchmark (`coreText.document.buildChapter` log line). Covered now by: legacy-only, nothing to cover
- helpers Probe, ms, median, entries, FontBytesProvider, isTheEmbeddedFace, postScriptNames — removed (no other file uses them)

### EPUBImageCacheTests.swift — deleted whole file
- repeatedImagesReadArchiveOncePerDistinctSource — deleted: `EPUBAttributedStringBuilder.loadImage` cache counted through `ReaderDocumentTrace.$renderLeaves` / `RenderLeafMetrics` (both gone). Covered now by: NOT COVERED: no test counts archive reads for repeated images on the browser route (`EPUBBrowserLayoutResourceAdapter.prefetchImages` collects sources into a `Set`, so one read per distinct source holds by construction, unasserted)
- secondBuildReusesCachedImages — deleted: legacy builder image cache reused across builds. Covered now by: NOT COVERED: cross-layout image reuse on the browser route
- helpers repeatedImageBody, onePixelPNG, makeFixture, imageCacheRenderSettings, makeImageCacheEPUBArchive — removed (private)

### EPUBImageLineHeightTests.swift — deleted whole file
- renderableNodeReservesImageHeight — deleted: `NodeAttributedStringRenderer` paragraph min/max line height vs `ImageRunInfo` for an RTL `<img>` line. Covered now by: BrowserLayoutImageTests.inlineTallImageExpandsLineBoxNotClamped and .inlineImageNeverPaintsAbovePrecedingContent; YueduCoreText BrowserDirectionTests ("a picture on a right-to-left line sits at the right")
- renderableNodeRelaxesWholeParagraphForTallInlineImage — deleted: legacy paragraph style relaxed for a tall inline image. Covered now by: BrowserLayoutImageTests.inlineTallImageExpandsLineBoxNotClamped
- helpers makeImage/config/imageLineMetrics — removed (private)

### EPUBPipelineParityTests.swift — trimmed (one test ported, one deleted)
- unifiedIRPipelineRendersOfficialSampleFixtures — ported: the five official sample fixtures still have to render their text. `EPUBAttributedStringBuilder.buildChapter(...).attributedString.string` → `BrowserLayoutPageEngine(resource: EPUBBrowserLayoutResourceAdapter(session:), settings: EPUBTestFixtures.renderSettings(), mode: .browserAuto)`, `start`, `preloadChapter(at:)`, `chapterText(forSpine:)` (construction as in BrowserViewportTextlessChapterTests). Probes unchanged. Note: the quiz probe "Gas Giants" is the `<object>` fallback, which the package shows for an object that loads nothing (YueduCoreText EmbeddedContentTests.canvasObjectsAndEmbedsNeedNoHost).
- unifiedIRPipelinePreservesSampleStructuralMarkers — deleted: legacy attributes `ipaPronunciationAttribute`, `ImageRunInfo` run delegates, `unsupportedInteractiveAttribute`, and `AttributedChapterBuildResult.anchorOffsets`. Covered now by: anchors — EPUBAnchorOffsetTests.blockAndInlineAnchors (ported) and BrowserLayoutPageEngineTests.anchorNavigation; IPA — BrowserMediaPronunciationParityTests.rubyAndIPAUseCollapsedChapterUTF16Ranges (`ssml:ph`); NOT COVERED: georgia's PLS-lexicon IPA hint and its `d10e85`/`d10e93` anchors through the EPUB adapter; image/interactive attributes are legacy-only
- helpers buildPrimaryChapter, `AttributedChapterBuildResult.firstAttribute/attribute(_:near:)` extension — removed (only the deleted test used them); `primaryRenderableChapterIndex` kept

### HTMLPresentationalHintProductionEPUBTests.swift — trimmed
- gm3WidthHintReachesTheProductionPipeline — ported: renamed from gm3WidthHintReachesBothProductionPipelines; removed the legacy half (`EPUBAttributedStringBuilder` + `EPUBTestFixtures.imageRunInfos`, 62.7 pt expectation) and its comment line; the browser half (15% width hint against the body content box) is unchanged. Still marker-gated on `/tmp/yuedu-run-phase4f0-production-epub`.

### HTMLStylesheetCacheTests.swift — deleted whole file
`HTMLStylesheetCache` is gone (legacy builder's parsed-stylesheet cache).
- sameKeyIsShared — deleted. Covered now by: legacy-only, nothing to cover
- orderOffsetSeparatesEntries — deleted. Covered now by: legacy-only, nothing to cover
- parsingProducesRules — deleted. Covered now by: legacy-only, nothing to cover
- concurrentSameKeyIsRaceFree — deleted. Covered now by: legacy-only, nothing to cover
- concurrentDistinctKeysAreRaceFree — deleted. Covered now by: legacy-only, nothing to cover

### LegacySelectionGeometryTests.swift — deleted whole file
- rectsFollowGlyphs — deleted: legacy `CoreTextAnnotationRenderer.rects` + `CoreTextHorizontalLineDrawer.PaintedLines` after a squeezed mark (both gone). Covered now by: YueduCoreText BrowserTextGeometryTests.rectsAfterSqueeze ("Rects follow the glyphs after a squeezed mark", same 國？」國國 string); PaintedLineGeometryTests ("each character's rect holds its glyph where it is drawn")

### LegacyTateChuYokoTests.swift — deleted whole file
- characters — deleted: legacy `HTMLAttributedStringBuilder.combinedUprightCellAttribute` / `CoreTextPaginator.CombinedUprightCell`. Covered now by: YueduCoreText TextCombineUprightTests.oneCell ("「12」 sits in one upright cell, centred on the column, its text kept")
- digits — deleted: legacy `digits 2` cells. Covered now by: YueduCoreText TextCombineUprightTests.parsing (`digits` → `.digits(2)`, segments of "第12回と2014年")
- scrollChunk — deleted: legacy `CoreTextChunkDrawView` draws the cell horizontally. Covered now by: YueduCoreText TextCombineUprightTests.cellColumnInTilesAndComparisons (a scroll tile holds the cell); BrowserTextInteractionTests.verticalPageBeginningWithCombinedUprightCellStaysVertical
- helpers prepared/redInk — removed (private)

### LiveCalibreIntegrationTests.swift — ported
- installedCalibreReadingLifecycle — ported (env-gated on `YUEDU_LIVE_CALIBRE_URL`): the subject is the Calibre browse/search/read/resume/shelf/offline lifecycle; the read step built chapter 0 with `EPUBAttributedStringBuilder` + `CoreTextPaginator`. Now `BrowserLayoutPageEngine(resource: EPUBBrowserLayoutResourceAdapter(session: publication), …)`, `start`, and `engine.testLayout(for: 0)?.pages.count > 0`; the summary print uses that count. Test label drops "CoreText".

### LiveCalibreProgressTests.swift — ported
- realReadingPositionRoundTrip — ported (env-gated): the subject is the Calibre DOM-CFI progress round trip. The offset of "Edition" was taken in the legacy builder's string; now in `engine.chapterText(forSpine: index)` of a `BrowserLayoutPageEngine` over `EPUBBrowserLayoutResourceAdapter`, which is the text production passes as `renderedText` (`ReaderView+Logic.swift` ~591). The expected CFI `epubcfi(/4/2/4/4/1:7)` is unchanged; I could not run it (needs the live server), so if the browser text differs from the legacy string around that heading the CFI assertion is where it would show.

### MarkdownReplaceRuleTests.swift — deleted whole file
All four test `MarkdownAttributedStringBuilder` (gone). The live Markdown route is `MarkdownChapterHTML` + `MarkdownBrowserLayoutResourceAdapter`, tested by the locked LegacyMarkdownTextTests.
- presetsKeepParagraphs — deleted: legacy builder's `unifiedChapters.paragraphs` under the preset rules. Covered now by: LegacyMarkdownTextTests.rebuildsTheLegacyString ("basic rules" golden: `ReplaceRuleStore.presetRules()` through the browser engine keeps every paragraph on its own line)
- presetsKeepBlocks — deleted: headings, quote, rule, list survive the presets. Covered now by: LegacyMarkdownTextTests.rebuildsTheLegacyString ("basic rules" golden has the h4, list items, quote and code block)
- rulesStillApply — deleted: rules rewrite drawn and plain text alike. Covered now by: LegacyMarkdownTextTests.sectionHTML ("the rule as written, then 繁簡") and .loadedOnTheBrowserEngine (`localChapterText(at:applyingReplaceRules: true)`)
- titlesAreNotRewritten — deleted. Covered now by: LegacyMarkdownTextTests.sectionHTML ("the title is no rule input")
- helpers rule/presets — removed (private)

### PlainTextParagraphFormattingTests.swift — deleted whole file
Both read `NSParagraphStyle` and CTFrame origins from `TXTLazyAttributedStringBuilder` / `OnlineProviderAttributedStringBuilder` strings (both gone).
- localTXTUsesParagraphStyleIndent — deleted: TXT legacy builder 2em geometric indent, 段距, justified. Covered now by: NOT COVERED on the TXT route: no test lays a TXT chapter out through `TXTBrowserLayoutResourceAdapter` and checks the 2em first-line indent and 段距 (TXT gets the same reader sheet as an online chapter, which OnlineChapterHTMLTests.paragraphs checks on the online route; LegacyTXTTextTests.chapterHTML only checks the HTML has a `<p>` per line)
- onlinePlainTextUsesParagraphStyleIndent — deleted: online legacy builder indent. Covered now by: OnlineChapterHTMLTests.paragraphs (2em indent at 17 pt, only 段距 between paragraphs; `<p>` body — a plain-text body becomes the same paragraphs, OnlineChapterHTMLTests.titleOnce)
- helpers PlainTextParagraphProvider, requireGeometricParagraphFormatting, contains, settings — removed (private)

### ModuleBubbleLineSpacingTests.swift — deleted whole file
- moduleBubbleMatchesSourceBubble — deleted: a module's 段評 bubble spliced into an `OnlineProviderAttributedStringBuilder` string (through `ChapterDocumentStore`) moves its line exactly as a source's own bubble, measured in CTLine origins; reaches `ReviewBubbleLineFit` (gone). Covered now by: BrowserChapterAdditionsTests (module comments written into the browser chapter as added pictures; `bubblePicture` checks the bubble picture leaves room under the bubble so it sits mid-line); NOT COVERED: on the browser engine, a module bubble taller than its line moves that line exactly as a source's own bubble on the same paragraph, across reader fonts / scales / line heights (feedback #249)
- helpers moduleDisplay/measure/lines/build, ModuleBubbleChapterProvider — removed (private)

### OnlineChapterTitleDeduplicatorTests.swift — deleted whole file
`OnlineChapterTitleDeduplicator` and `OnlineProviderAttributedStringBuilder.mergeTitleAccessories` are gone; the live path is `OnlineChapterHTML.prepared`.
- placesReviewAttachmentBeforeBottomSpacing — deleted: legacy title accessory merge. Covered now by: OnlineChapterHTMLTests.titleKeepsItsPictures (the source title's review link ends up inside the reader's `<h1 class="yd-chapter-title">`)
- removesTitleInsideAnchorTargetArticle — deleted. Covered now by: OnlineChapterHTMLTests.titleOnce and .titleKeepsItsPictures (their `cached` fixture puts the title in `<article id="reader-content">`)
- removesNestedTitleAndRetainsBadge — deleted. Covered now by: NOT COVERED: the source's title copy nested in `<section>`/`<div>` wrappers given way while its badge is kept, on the `OnlineChapterHTML` path
- retainsBadgeInsideInlineWrapper — deleted. Covered now by: NOT COVERED: title copy and badge inside one inline `<span>` on the `OnlineChapterHTML` path
- preservesDifferentHeading — deleted. Covered now by: NOT COVERED: a different leading heading (序言) is kept on the `OnlineChapterHTML` path

### PageLayoutArtifactTests.swift — deleted whole file
- paginationCreatesArtifactsForEveryPage — deleted: `CoreTextPaginator` `PageLayoutArtifact` per page. Covered now by: legacy-only, nothing to cover
- renderingReusesArtifactFrameIdentity — deleted: `CoreTextPageView.frameForRendering` reuses the artifact frame. Covered now by: legacy-only, nothing to cover

### Phase2BStaleLegacyReproTests.swift — deleted whole file
- longTableAlwaysOnePageOnThisBranch — deleted: `HTMLTableRasterizer` repro (legacy table rasterizer). Covered now by: legacy-only, nothing to cover
- chatBubbleSpacingAlways21 — deleted: `HTMLAttributedStringBuilder` chat-bubble spacing repro. Covered now by: legacy-only, nothing to cover
- helper testHTMLConfigForRepro — removed (private)

### ReaderDialogueBubbleRealChapterTests.swift — trimmed
All three ran `ReaderDialogueBubbleMarker.apply` (gone; only comments name it in `W/Modules`) over `Fixtures/txt-chapter-sample.txt`; the marker's plan lives on as `ReaderDialogueBubblePlanner`, which the browser engine's segmenter uses.
- survivesRealChapter — ported: the real fixture chapter now goes through `ReaderDialogueBubblePlanner.plan(paragraph:dialogueRanges:in:)` paragraph by paragraph (driven as ReaderDialogueBubbleMarkerTests' `plan` helper drives it, with `DialogueHighlighter.dialogueRanges`), same style (speaker names, sides follow speaker). Asserts every planned run stays inside its paragraph, in order, with only blank text between runs (the old "no character lost" check), and at least one bubble. Test label "marks" → "plans".
- paintsRealChapter — deleted: legacy `CoreTextHorizontalLineDrawer.drawLines` (gone) paints the marked string. Covered now by: ReaderDialogueBubbleEngineTests.theReadersDrawerPaintsTheBubble (synthetic); NOT COVERED: the browser engine painting bubbles over this real fixture chapter
- isIdempotentEnough — deleted: marking the attributed string twice is stable. Covered now by: legacy-only (the planner never edits the chapter's text)
- helper attributed — removed (private)

### ReaderInteractionCorpusTests.swift — trimmed (one test ported, one deleted)
- gameDesignerBackgroundChaptersKeepTheirOwnPosition — ported (corpus-gated on a local EPUB): `CoreTextPageEngine` + `EPUBAttributedStringBuilder` → `BrowserLayoutPageEngine(resource: EPUBBrowserLayoutResourceAdapter(session:), …)`. Kept: `preloadChapter` outcome is not `.contentUnavailable`, and the chapter-start page maps back to its own spine. Dropped the legacy-only checks `built.pageBackgroundImage != nil`, `layout.pageRanges.count == 1`, `layout.pageBackgroundImage != nil` (legacy `ChapterLayout`/`AttributedChapterBuildResult` fields). NOT COVERED now: that those two background-only chapters are one page each and keep their page background on the browser engine.
- hongwuTimelineFootnoteUsesItsEmbeddedHotspot — deleted: footnote hotspot kept by the legacy table rasterizer, tapped through `CoreTextPageView.debugHandleTap`. Covered now by: BrowserLayoutLinkInteractionTests.footnoteTapIsPresentedAtTheMarkerAndDoesNotNavigate (generic); NOT COVERED: the 洪武大帝 corpus case (a `#d2` footnote link inside a table) on the browser engine

### ReviewBubbleLineFitTimingTests.swift — deleted whole file
- lineBreakChapterIsNotFittedPerBubble — deleted: timing of `ReviewBubbleLineFit.fit` (gone) over a module chapter spliced by `ReaderTranslationLayout.splice` (gone), `<br>` lines vs `<p>` paragraphs (Crashlytics f67947f6). Covered now by: legacy-only, nothing to cover — on the browser engine a module's bubble is an added picture written into the chapter's HTML (BrowserChapterAdditionsTests) and no per-bubble line-fit pass exists in `W/Modules` (grep `LineFit` finds nothing)
- helpers lines/Route/unfittedModuleDisplay, chapter provider — removed (private)

### ReviewCardGlassReaderTests.swift — trimmed
- bakedGlassKeepsPageColour — ported: `CoreTextPaginator.RenderedAttachment(...).draw(glassCards: .baked)` → `card.drawGlassStandIn(in:)`, the live stand-in the browser drawer calls for `.baked` (`BrowserReaderAttributes.swift` ~94). Assertions unchanged (#69: lifted, never a white slab on 起点's paper). Suite doc comment rewritten.
- glassCardReachesPageAndChunk — deleted: an online chapter's glass card through `OnlineProviderAttributedStringBuilder` + `CoreTextPaginator` (`reviewCardGlassAttachments`), `CoreTextPageView`, `CoreTextChunkSlicer` + `CoreTextChunkCollectionCell`. Covered now by: BrowserReviewCardGlassTests.aPageShownWholeHostsOneGlassViewPerCard and .aScrollTileHostsItsCardsGlass (synthetic display list), ReviewCardTemplateTests.glassPanelsAreMeasured; NOT COVERED: end to end, a source's 起点 card arriving through `ChapterFetcher` becomes a display item with `reviewCardGlass` on the browser engine, and keeps it on a second build served from the rasterizer cache
- helpers GlassCardChapterProvider, sourceChapterCard, size/insets/settings, buildChapter, glassViews — removed (private, used only by the deleted test)

### ScrollChunkSeamSpacingTests.swift — deleted whole file
Both slice a chapter with `CoreTextChunkSlicer` into `CoreTextChunk`s (gone) and measure baselines across the seams; one source is `TXTLazyAttributedStringBuilder` (gone).
- seamKeepsParagraphSpacing — deleted. Covered now by: legacy-only — the browser engine lays a scroll chapter out as one document and its tiles are windows on it, so there is no seam where 段距 could be lost; BrowserViewportSessionTests.imagesBackgroundAndParagraphSeamsMatchAfterIncrementalMeasurement (package viewport session matches the eager layout across paragraph seams); BrowserScrollDocumentTests.scrollFlowCarriesTheSameTextAsPagedLayout
- verticalSeamKeepsColumnPitch — deleted. Covered now by: legacy-only (same reason; vertical scroll is one document too)
- helpers stackedBaselines/stackedColumns/Source/chapter — removed (private)

### VerticalRectDiagTests.swift — deleted whole file
- renderVerticalPageWithHighlight — deleted: disabled debug dump (asserts nothing) over `CoreTextPaginator` + `CoreTextAnnotationRenderer.rects`. Covered now by: legacy-only, nothing to cover


### AnchorCompensatorTests.swift — ported
- helper `outline(...)` — ported: `ChapterOutline(chapterIndex:fragments:cjkFraction:)` became `ChapterOutline(chapterIndex:fragments:)`, since `cjkFraction` no longer exists. All 10 tests kept and unchanged.

### AozoraEngineParityTests.swift — trimmed
- `expectPlannedText` (the BrowserAuto paged/scroll parity test) — ported: removed the legacy `EPUBAttributedStringBuilder` arm (legacy build, its FFFC count check, and its `firstDifference` record). The browser paged and scroll checks are unchanged. The doc comment and display name now describe the browser engine only. Signature unchanged, so the call from `AozoraCorpusTests` still works.
- helper `firstDifference(read:planned:legacy:)` — kept: `AozoraPageCentringTests.swift` still calls it with `legacy: true`.

### BrowserLayoutABHarnessTests.swift — deleted whole file
- `runCorpusAB` — deleted: an A/B harness comparing the legacy engine with the browser engine. Covered now by: legacy-only, nothing to cover. Still named in `docs/browser-layout/loading-benchmark-2026-09-30.md` and `docs/browser-layout/phase2a-report.md` (historical reports).

### BrowserLayoutEngineTests.swift — ported
- `buildsTreeWithInheritanceAndCascade` — ported: `ComputedStyleTreeTests.parseBody` now uses `try? SwiftSoup.parse(html).body()` in place of the deleted `HTMLBuilderDOMParser`. The file already imported SwiftSoup.

### BrowserLayoutMysteriesCorrectnessTests.swift — ported
- `productionRootCauseTrace` (opt-in) — ported: removed from `traceMissingGlyphs` the block that printed the legacy builder's fonts. It only printed and asserted nothing.

### BrowserLayoutPageEngineTests.swift — trimmed helper
- All 25 tests kept. The doc comment on `MockBrowserLayoutResource` now reads "Mock resource provider for engine tests."

### BrowserLayoutPerfTests.swift — trimmed
- `benchmarkVsLegacyTextPipeline` — deleted: a timing comparison between the legacy and browser pipelines. Covered now by: NOT COVERED: its absolute bound ("a 40-paragraph chapter lays out in < 1 s") is not asserted anywhere else. `stagesAreMeasuredAndMemoryReported` still measures the stages but sets no limit.
- helper `measureLegacy` — removed (only the deleted test used it).

### BrowserViewportTextlessChapterTests.swift — ported
- `mount` helper — ported: removed an unused `let builder = EPUBAttributedStringBuilder(...)`. Both tests kept.

### CoreTextLargeEPUBBenchmarkTests.swift — deleted whole file
- `benchmark160MiBBook`, `benchmark224MiBBook` — deleted: benchmarks of the legacy builder and paginator on large EPUBs. Covered now by: legacy-only, nothing to cover. `CoreTextLargeEPUBCorpus` lives in `CoreTextPerformanceFixtures.swift`, which is not in my list and was not touched. Still named in `docs/coretext/performance-benchmark.md` (lines 92 and 120).

### EPUBBookSpacingOverrideTests.swift — trimmed
- `bookSpacingOnKeepsTheStylesheetsLineHeightAndMargins` — deleted: rendered through the legacy builder. Covered now by: ReaderBookSpacingEngineTests.theReadersSheetIsOnlyThereWhenTheSwitchIsOff (browser engine). The exact 60 pt margin collapse with book spacing on is not asserted in the app; that is engine layout in the package.
- `bookSpacingOffUsesTheReadersSpacingEverywhere` — deleted: rendered through the legacy builder. Covered now by: ReaderBookSpacingEngineTests.offPutsTheReadersSpacingOverTheBooks (browser engine).
- helpers `styledHTML`, `plainHTML`, `render`, `Spacing`, `paragraphSpacings` — removed (only the deleted tests used them). Kept: `togglingBookSpacingRelaysOut`, `epubOffersTheSpacingSliders`, `settings()` and the statics.

### EPUBEngineLoadingBenchmarkTests.swift — deleted whole file
- `compareProductionLoadingRoutes` — deleted: an opt-in benchmark comparing the legacy route (`CoreTextPageEngine` with a timing `AttributedStringBuilding` wrapper) against the auto paged and scroll routes. Covered now by: NOT COVERED: the opt-in auto-paged and auto-scroll readiness timings (diagnostic only, no assertions on live behaviour).
- helpers `TimedBuilder` and `TimedResource` (private) — removed with the file.
- Still named in `docs/browser-layout/loading-benchmark-2026-09-30*.md/json` and `loading-benchmark-2026-10-06-shared-evaluation.md` (historical reports).

### EPUBTestFixtures.swift — trimmed helpers
- helper `htmlConfig(...)` — removed: it returns the deleted `HTMLAttributedStringBuilder.Config`.
- helper `renderIR(...)` — removed: it builds with the deleted `HTMLAttributedStringBuilder`.
- helper `imageRunInfos(in:)` — removed: it uses the deleted `ImageRunInfo`.
- helper `extension HTMLAttributedStringBuilder { IRShimBuildResult; build(html:config:) }` (the "IR build shim") — removed: it extends a deleted type.
- Kept: `makeArchive`, `xhtml`, `renderSettings`, `makeJPEG`, the samples, `baseEntries`, and every import.
- Callers at HEAD, and where each stands now in the worktree:
  - `htmlConfig`: CoreTextChapterFramesetterTests, CoreTextLongChapterPaginationTests, EPUBChapterFontSnapshotTests, HTMLPresentationalHintTests (mine; that use is gone), **HTMLCJKSeparatorPreservationTests (no group, still calls it)**.
  - `renderIR`: BottomJustifyPaginationTests, CoreTextChapterFramesetterTests (deleted), CoreTextLongChapterPaginationTests (deleted), CoreTextPagedScrollAppearanceTests, CoreTextScrollTests, EPUBRenderingTests, **HTMLCJKSeparatorPreservationTests (no group, still calls it)**.
  - `imageRunInfos`: EPUBImageLineHeightTests, EPUBPipelineParityTests, HTMLPresentationalHintProductionEPUBTests, HTMLPresentationalHintTests (mine, 0 left), MathMLBaselineTests, OnlineReaderPipelineUnificationTests.
  - `.build(html:config:)` shim: EPUBAnchorOffsetTests, EPUBRenderingTests, EPUBStyledCoverTests, LegacyTateChuYokoTests, ParagraphReviewMarkerTests, Phase2BStaleLegacyReproTests, yuedu_appTests.

### HTMLPresentationalHintTests.swift — trimmed
- `legacyReceivesHintAndAuthorCSSStillWins` — deleted: checked the legacy builder's image run. Covered now by: HTMLPresentationalHintTests.browserComputedStyleReceivesPercentageHint, browserAuthorCSSAndInlineStyleOverrideHintByNormalCascade and browserWidthHintPreservesIntrinsicRatioAtUsedValueTime (browser engine). A px/auto author override of the hint is not asserted separately.
- helper `legacyImageRun` — removed (only the deleted test used it).

### InlineAttachmentAlignmentTests.swift — deleted whole file
- `centeredTitleBubbleStaysBesideTheTitle`, `rightAlignedTitleBubbleStaysOnPage`, `leftAlignedTitleBubbleFollowsTheText` — deleted: they pinned a double-count bug in the legacy `CoreTextPaginator` + `RunDelegateProvider` flush. Covered now by: only part of it. HTMLPresentationalHintTests.centeredParentPlacesHintSizedImageWithoutImageSpecificAlignment covers a centred image, and the YueduCoreText package's InlineMarginTests cover inline boxes under text-align center/right. NOT COVERED: a comment bubble on the same line as a centred or right-aligned chapter title, laid out by the browser engine. I found no app test for it.

### LegacyLogicalPropertyTests.swift — deleted whole file
- `everyLogicalSideSetsWhatItsLegacyCounterpartSets`, `marginInlineStartIsTheHeadIndentInBothModes`, `theLaterOfALogicalAndAPhysicalDeclarationWins`, `maxInlineSizeWrapsAtTenCharactersInBothModes`, `minInlineSizeIsIgnored`, `textAlignEndAlignsToTheInlineEnd` — deleted: they tested the legacy builder's mapping of logical properties. Covered now by: YueduCoreText package tests, `Tests/YueduCoreTextTests/Engine/LogicalPropertyTests.swift` (everyLogicalSideMapsToItsPhysicalSide, theLaterOfALogicalAndAPhysicalDeclarationWins, marginInlineStartIndentsFromTheInlineStart, maxInlineSizeWrapsAtTenCharactersInBothModes, minInlineSizeWinsOverMaxInlineSize, textAlignEndAlignsToTheInlineEnd). Named in `docs/superpowers/plans/2026-10-07-aozora-complete-support.md`.

### NodeRendererBlockScalingTests.swift — deleted whole file
- `manyParagraphsInOneBlockScaleLinearly`, `blockChildAfterInlineContentGetsBreak` — deleted: they exercised `NodeAttributedStringRenderer`, which was deleted. Covered now by: legacy-only. NOT COVERED: whether the browser engine scales linearly on one huge `div` of paragraphs. I found no such test in the app or the package.

### OnlineChapterNestingDepthTests.swift — ported
- `deepDivChain`, `unclosedFontPerParagraph` — ported: `renderThroughReader` now builds `OnlineBrowserLayoutResourceAdapter(provider:rules:)`, then `BrowserLayoutPageEngine(..., mode: .browserAuto)`, sets `adapter.settings = { [weak engine] in engine?.renderSettings }`, starts the engine and reads `engine.chapterText(forSpine: 0)`. **This is the port most likely to need a compile fix** (adapter init labels, and the stub provider's conformance).

### OnlinePortraitPictureFitsPageTests.swift — deleted whole file
- `portraitPictureIsDrawnOnOnePage`, `squarePictureFillsTheColumn`, `portraitPictureIsDrawnAtEveryReadingSize` — deleted: they ran the legacy online builder and paginator. Covered now by: only generically, in the YueduCoreText package's BrowserLayoutInlineImageFitTests (an oversized image scales to its fragment) and ImagePagePaginationTests (a gallery of page-tall pictures takes a page each). NOT COVERED: the app-side matrix of online markups × Duo insets × reading sizes on the online (`OnlineBrowserLayoutResourceAdapter`) path.

### ReaderChapterSupplyTests.swift — ported (rewritten from `git show HEAD:`)
At first I deleted it, then restored it from HEAD and ported it, because its contract names are all live in `BrowserLayoutPageEngine`. The engine is now `BrowserLayoutPageEngine` over `MockBrowserLayoutResource`. A new private `ChapterReadGate` (one-shot per chapter, fed through `holdChapterHTMLRead`) replaces the build gate of the old `ControllableChapterBuilder`. Build counts became `chapterHTMLReads` and `testSessionEnsureTotals` deltas. `layouts[n]` became `testLayout(for:)`, and `attributedString` became `chapterText(forSpine:)`.
- `completedPaginationAnnouncesChapter` — ported.
- `joiningAbandonedPaginationRetries` — ported and renamed `joiningAbandonedLayoutIsNamedSuperseded`. The browser engine does not retry an abandoned join. Owner and joiner now both get `.supersededByGeneration`, never success, and a fresh ask returns `.laidOut`. That is what the engine itself does about rule 2. I have **not** found a caller that asks again after `.supersededByGeneration`: nothing in `Modules/` or `Targets/` matches on it. The vertical-scroll preparation turns it into `CancellationError`, and the paged placeholder path reports it through `onChapterLayoutUnresolved`. See decision 3.
- `laidOutChapterReportsLaidOut` — ported: `.laidOut`, then `.alreadyLaidOut` with no new reads or sessions.
- `supersededChapterReportsSuperseded` — ported: a pending chapter whose read is held, then cancelled with `.refreshTransaction`.
- `teardownStopsSupersededRetry` — ported: a held read, then cancelled with `.readerTeardown`. Expects one read and no layout.
- `unresolvedChapterNotifiesTheView` — ported: `pendingChapterHTML`, then `onChapterLayoutUnresolved` with `.contentUnavailable`.
- `reverseJumpKeepsLatestDestination` — ported: chapter 12's read is held. The replaced text is checked through `chapterText`, and the rebuild through `testSessionEnsureTotals + 1`. The replacement keeps the original body after a new prefix, so offset 80 stays on the same page.
- `availabilityPreservesInstalledDocument` — ported: identity is now "no new read, no new session, same chapterText, no announcement".
- `availabilityJoinsExistingDocumentBuild` — ported: expects one session. The old `cancelledBuilds` check has no equivalent and is dropped.
- `replacementStillInvalidatesOldDocument` — ported: a new session, and the new text replaces the old.
- `unavailableChapterDoesNotLoop` — deleted. Covered now by: BrowserChapterContentPendingTests.pagedChapterWaitsForItsContent (browser engine): `.contentUnavailable` three times and no session.
- `missingContentReportsContentUnavailable` — deleted. Covered now by: BrowserChapterContentPendingTests.pagedChapterWaitsForItsContent (browser engine).
- `distantDestinationSurvivesFullLayoutCache` — deleted: it was tied to the legacy five-chapter `LayoutCache`. Covered now by: BrowserChapterRetentionTests.jumpKeepsItsTarget (browser engine). In the browser engine, `currentPage` is not re-anchored when distant chapters are let go; the reader finds its page again on `onChapterReady`. So the old `engine.currentPage == pageIndex(for: target)` check does not carry over.
- `Technotes/ReaderChapterSupply.md:84` still names this file. Its wording ("接手被作廢的排版必須重…", a join of abandoned work must retry) no longer matches what the engine does (decision 3).

### ReaderPageSnapshotPerformanceTests.swift — deleted whole file
- `pairedMiddlePageRequests`, `appearanceInvalidatesAllPageKinds`, `contentReplacementInvalidatesSnapshots`, `resizedLayoutInvalidatesSnapshots` — deleted: they tested the legacy engine's snapshot cache (`snapshotKey` / `storeSnapshotIfCurrent`), which the browser engine does not have. Covered now by: legacy-only. Theme changes on browser pages are covered by BrowserLayoutPageEngineTests.themeChangeKeepsBrowserPages.

### ReaderPageTurnSmoothnessTests.swift — trimmed
- `prefetchedPageIsShownWithoutDrawing`, `prefetchUsesThePrerenderersOwnFramesetter`, `pageBuiltBeforeItsPrefetchShowsIt`, `pageKeepsItsOwnLayoutAcrossAppearanceChange`, `bookmarkedSnapshotIsNotTheLivePage`, `stalePrefetchIsNotShown` — deleted: they tested the legacy page prerenderer. The browser engine's `prefetchPageImages` does nothing. Covered now by: legacy-only, nothing to cover.
- helpers `makeLaidOutEngine`, `displayedContents`, `pixels`, `size`, `settings`, `TurnSmoothnessFixtureBuilder` — removed (only the deleted tests used them). Kept: `curlTapRecognizerIsDisabled` and `frameRateRequestIsHeldUntilTheLastTurnEnds`.

### ReaderPlaceholderNeighboursTests.swift — ported
- `ReaderPlaceholderNeighbourTurnTests.turningBackOffAPlaceholderReplacesTheStackWhenItsChapterLands` and `turningOffARealPageLeavesTheStackAlone` — ported: `Harness.engine` is now a `BrowserLayoutPageEngine` over a two-chapter `MockBrowserLayoutResource`, and the temporary directory is gone. The harness still waits for the whole-book `onChapterReady(nil)`, which the browser engine fires from `BookReadingProgress.onSizesRead`. **Needs a run:** if that announcement never fires, the test hangs. The first suite's 5 tests are unchanged.

### ReaderTapTurnStepTests.swift — ported
The paged host (`CoreTextPageEngineView` + `ReaderSessionCoordinator`) is unchanged. Only the engine factory changed. `TapTurnBuilder` (an `AttributedStringBuilding` actor) became `TapTurnBook`, which builds a `MockBrowserLayoutResource`. Its chapters are `<p>` paragraphs, each chapter longer than the one before (240 + 40×index paragraphs). Loading chapters wait on the existing `ChapterLoadGate` through `holdChapterHTMLRead`; the gate stays open once opened, so it lets through both reads a layout makes. The `unsized` setting is gone, because the browser engine estimates every chapter it has not laid out at one page. The temporary `directory` is gone too.
- `staleBindingStillCurlsToTheNeighbour`, `tapsDuringCurlAccumulate`, `tapsIntoLoadingChapterCurl`, `tapsBackIntoLoadingChapterCurl`, `tapsPastChapterEndStopOnTheNextChapter`, `tapFromFailedChapterStepsOverIt` — ported (factory only).
- `distantChapterLandingKeepsThePosition` — ported: the chapter lengths now differ. When chapter 1 lands, the engine may let chapter 0 go; with equal lengths the net shift would be 0 and `#require(pageAfter != pageBefore)` would fail.
- `txtTapCrossesChapterByPosition` — ported: `TXTPageEngine` became `BrowserLayoutPageEngine` over `TXTBrowserLayoutResourceAdapter(chapters: TXTBookChapters(mappedTextFile:chapterIndexes: parseMappedChapterIndexes(...)))`, with `adapter.settings` wired as in ContinuousScrollRestoreTests.

### RegexHighlightImageOrientationTests.swift — ported
- `drawsBackgroundUpright` — ported: `render` now walks the CTFrame's lines itself and calls the live `RegexHighlightDecorationRenderer.horizontalFragments` + `paint(fragments:writingMode:context:)`. Those are the calls the deleted `CoreTextHorizontalLineDrawer` made (through `drawHorizontal`) and the calls `BrowserReaderAttributes` makes today. The context flip is unchanged.

### RenderFidelityOracleTests.swift — unchanged

### SpreadRestoreStabilityTests.swift — ported
- `reopenKeepsTheSpread`, `unlaidTargetKeepsItsPosition` — ported: the engine is now a `BrowserLayoutPageEngine` over a `MockBrowserLayoutResource` built by a new `resource(lines:)` (one `<p>` per line). Other changes: `layouts[n]` became `testLayout(for:)`, `pageRanges.count` became `pages.count`, and `pageRanges[1].location` became `pageSourceRanges[1].location` (what `charOffset(forPage:)` returns). `RestoreBuilder` was removed.

### TXTChapterRuleTests.swift — ported
- `positionAndBookmarksLandOnTheSameTextAfterAReSplit` — ported: the private `render` helper now returns `LegacyTXTText.unsizedString(index, of: TXTBookChapters(mappedTextFile:chapterIndexes:), parsesAozoraMarkup: true, settings:, rules: ReplaceRuleStore.rules(for: ""))` in place of the deleted `TXTLazyAttributedStringBuilder`. That is the same text `TXTReaderIndexMigrationService.complete` maps legacy places by (its `legacyString`), with the same rules and Aozora flag. `indexesFromTheHardCodedPatternsRepublishWhenNothingMoves` never used it.

### VerticalTypographyAcceptanceTests.swift — ported
- `positions`, `positionsInAForeignFont`, `adjacentPunctuation`, `orientationAndFonts`, `quotesFollowTheirText`, `rotatedRunsSitOnTheColumn`, `authoredTateChuYoko` — ported: removed the `.legacy` case from `Engine`, so each test now runs for `.browser` only. Removed the `.legacy` drawing branch (legacy builder, `CoreTextPaginator`, `CoreTextPageView.renderPage`). Removed the fallback to the legacy engine when there is no browser layout; that case is now a `#require` failure that names the route. In `authoredTateChuYoko`, the route check (`drawn.route == "browser"`) is now unconditional. Doc comments no longer say "both engines".

### iPadReaderAdaptationTests.swift — ported
- `doubleColumnCurl`, `midSpineOddEnd`, `midSpineChapterEndsOnBlank` — ported: `spreadEngine` and `chapterBoundaryEngine` now return a `BrowserLayoutPageEngine` over `MockBrowserLayoutResource`, built by a new `spreadChapter` helper with one `<p>` per line. `layouts[0]?.pageRanges.count` became `testLayout(for: 0)?.pages.count`, and `layouts[1] == nil` became `testLayout(for: 1) == nil`. The `directory` parameter and the temporary-directory lines are gone. The other 3 tests (`readableMargins`, `mobileLoginViewport`, `fixedPageNativeToolbar`) are unchanged.

### yuedu_appTests.swift — trimmed (75 → 20 tests: 55 deleted, 1 ported, 19 unchanged)

- coreTextReadingPositionMapsToCurrentOffsets — deleted: `CoreTextReadingPositionMapper` mapping (spine, charOffset) to a global page over legacy `ChapterLayout`s. Covered now by: APP BrowserLayoutPageEngineTests.browserChapterPagesAndOffsetMapping and APP BrowserLayoutPageEngineTests.everyPageStartRoundTripsAndTapWalkerAdvances (browser engine `pageIndex(forSpine:charOffset:)`).
- coreTextReadingPositionChapterEndResolvesToLastPage — deleted: the mapper resolving `charOffset: .max` to the chapter's last page.
  - Partly covered by: APP BrowserLayoutPageEngineTests.readingPositionRoundTrip (the last page's position maps back to the last page); PKG AddedContentTests.trailingCardsOnTheirOwnPages (offset == source length gives the last page).
  - NOT COVERED: `charOffset: Int.max` (the chapter-end value) on BrowserLayoutPageEngine. No test pins the clamp in `BrowserPageGeometry.pageIndex`.
- htmlBuilderConvertsBasicParagraph — deleted: `HTMLAttributedStringBuilder` string output. Legacy-only, nothing to cover. Browser-engine text output is checked by APP BrowserLayoutSourceMappingTests.sourceRangesReassembleVisibleTextAcrossPages.
- htmlBuilderInsertsPlaceholderForImg — deleted: the builder emits U+FFFC plus a CTRunDelegate for `<img>`, an attributed-string detail. Legacy-only. Image layout on the browser engine is in APP BrowserLayoutImageTests.blockImageBecomesOwnBlock.
- coreTextPaginatorPreservesImageHitTargetMetadata — deleted: a paginated image attachment keeps sourceHref, alt, linkHref and originalSize.
  - Partly covered by: APP BrowserLayoutLinkInteractionTests.inlineImageInsideAnchorIsTappable (link href); APP BrowserLayoutImageTests.cssBackgroundIsPaintedButNeverHitTested (`imageTarget(at:)` returns the source); APP BrowserLayoutInlineFormattingContextParityTests.inlineImageGeometryFingerprintIsStable (alt, but only inside a digest).
  - NOT COVERED: the image's original size passed to the preview. `BrowserLayoutPageView.presentImagePreview` builds `RenderedAttachment(originalSize:)`, and no test reaches it.
- coreTextRenderPageCompositesTransparentImagesOverReaderBackground — deleted: a pixel check of `CoreTextPageView.renderPage`. NOT COVERED: on a browser-engine page, the reader background shows through a transparent picture. The nearest test, APP ImagePreviewPlateTests.transparentPictureIsDrawnOnThePage, covers the full-screen preview only.
- coreTextPaginatorMakesBlockRenderableImagesTappable — deleted: a block image inside a styled div keeps its link, alt and source. Partly covered by: APP BrowserLayoutLinkInteractionTests.blockLevelImageInsideAnchorIsTappable and APP BrowserLayoutLinkInteractionTests.imageLinkHitRectEqualsTheImageFragmentRect (href and rect). NOT COVERED: alt and source of a linked block image inside a styled, non-anchor container.
- coreTextThemeUpdateRecolorsImageBlockBackgroundMatchingReaderBackground — deleted: `ChapterLayout.withUpdatedColors` recoloured a block fill that matched the old reader background. NOT COVERED: no browser-engine test checks fills behind images after a theme change. APP BrowserLayoutPageEngineTests.themeChangeKeepsBrowserPages checks text colour only. It may be that the browser engine is meant to keep authored fills, which would make this rule legacy-only; I could not confirm that.
- epubBlockBoxReservesPaddingAndMarginsInReflowLayout — deleted: legacy block renderable border, padding, margin and line placement. Partly covered by: APP BrowserLayoutFixtureTests.nestedContainingBlockDerivation, APP BrowserLayoutEngineTests.paddingAndBorderConsumeWidth, APP BrowserLayoutSnapshotTests.nestedBoxesGoldenSnapshot (one-line boxes only). NOT COVERED: a bordered, padded box with a background holding several wrapped lines, with the text kept inside it.
- epubCalloutBlockHeightIncludesWrappedLines — deleted: a callout's background box grows to cover all its wrapped lines (legacy paginator). NOT COVERED: on the browser engine, a block's background/border box covering several wrapped lines. The nearest test, APP BrowserLayoutFragmentedDecorationTests.threePageBorderedBlockUsesSliceGeometry, uses hand-built boxes.
- renderableNodeCalloutBlockHeightIncludesWrappedLines — deleted: the same check through `NodeAttributedStringRenderer`. Same NOT COVERED as above.
- coreTextPaginatorCacheHandlesConcurrentPreloadRequests — deleted: the `CoreTextPaginator` cache under 20 concurrent paginations.
  - Partly covered by: APP BrowserLayoutThreadSafetyTests.documentFontResolverResolvesEachTupleOnceAcrossThreads; PKG BrowserPageLayoutOwnerTests.stepsNeverRunOnTheMainThread.
  - NOT COVERED: many browser chapter layouts or preloads running at once.
- htmlBuilderMapsFontFamilyAlias — deleted: the builder's `resolvedFontFamily` alias hook.
  - Partly covered by: APP BrowserFontDemandTests.ingestionDefersFontsAndDemandPreservesEagerLayoutGeometry (an `@font-face` family resolves to the registered face).
  - NOT COVERED: an end-to-end CSS alias resolving to an embedded font on the browser engine.
- htmlBuilderPreservesPostScriptFontNameWhenWeightApplied — deleted. Covered now by: APP BrowserLayoutPageEngineTests.selectedEPUBFontOverridesAuthorFamilyAndResets (bold runs keep the chosen family).
- htmlBuilderPreservesNestedBoldInsideBlock — deleted. Covered now by: APP BrowserLayoutPageEngineTests.selectedEPUBFontOverridesAuthorFamilyAndResets (the `<b>` run is bold); APP BrowserLayoutEngineTests.buildsTreeWithInheritanceAndCascade (computed weight 700).
- htmlBuilderAppliesCSSColor — deleted. Covered now by: APP BrowserLayoutInlineDecorationTests.galleryTitlePaintsPurpleBehindWhiteGlyphs (checked in pixels); PKG UnknownElementDisplayTests.blocksInsideAnInlineElementKeepTheirLinesAndMargins.
- htmlBuilderStylesInternalLinks — deleted: the internal-link attribute, the default link tint and no underline. Partly covered by: APP BrowserLayoutLinkInteractionTests.sameSpineTextAnchorProducesRegionAndTarget (the tap region carries the href). NOT COVERED: the default link tint and "no forced underline" on the browser engine.
- renderableNodeRendererStylesInternalLinks — deleted: the same check through `NodeAttributedStringRenderer`. Same coverage, same NOT COVERED.
- htmlBuilderDelegatesFontSelectionWithWeightAndItalic — deleted: the builder's `resolvedFont` hook receives the families, 700, italic and the size. Covered now by: PKG BrowserFontDemandAPITests.demandUsesMatchedStylesAndEffectiveReaderBold; APP BrowserLayoutFontFallbackTests.boldAndItalicRetainCoverage.
- htmlBuilderKeepsInlineSpeakerAndDialogueInSameParagraph — deleted. Partly covered by: APP BrowserLayoutInlineDecorationTests.nestedDecorationRetainsSourceAndPadding (inline tags do not break the paragraph). NOT COVERED: the `<b>` speaker + dialogue fixture.
- htmlBuilderUsesLineSeparatorForBrWithoutCreatingParagraphBreak — deleted. Covered now by: APP BrowserLayoutWhiteSpaceTests.brForcesLineBreakInNormalMode.
- htmlBuilderSkipsWhitespaceOnlyTextNodesBetweenParagraphs — deleted. Covered now by: PKG UnknownElementDisplayTests.whiteSpaceBetweenAnInlineElementAndABlockMakesNoLine; PKG BrowserAnonymousBlockTests.brBetweenBlocksInFloatKeepsSingleLineGap.
- htmlBuilderPreservesDecorativeBlockWithWhitespaceContent — deleted. NOT COVERED: an empty div with only `border-top: double 3px` still draws on the browser engine.
- htmlBuilderTreatsBlockBrAsParagraphBreak — deleted. NOT COVERED: a `<br>` with `display:block` acting as a paragraph break.
- htmlBuilderDoesNotTreatInlineBlockImageAsParagraphBoundary — deleted. NOT COVERED: an inline-block image at the start of a heading neither merges the heading with the next paragraph nor splits it.
- htmlBuilderLoadsPageBackgroundAndCentersFixedWidthTitleBlock — deleted. Covered now by: APP BrowserLayoutImageTests.bodyBackgroundImageSourcePreservesCase (the body background image reaches the page); APP BrowserLayoutEngineTests.autoMarginsCenterFixedWidth; APP BrowserLayoutImageTests.chapterTitleCentersWithinFixedWidthBox.
- htmlBuilderEmitsGenericBlockRenderStyleForBackgroundAndBorders — deleted. Partly covered by: APP BrowserLayoutRedChamberRegressionTests.syntheticFixtureGeometry (a fixed-width, centred, rgba-filled title box); APP BrowserLayoutProductionCorrectnessTests.roundedDottedCardPaintsAllFourEdges. NOT COVERED: a `double` border-top.
- htmlBuilderAppliesInlineImageCssGeometry — deleted. NOT COVERED: an inline-block image with `height:14px; padding:0 5px`. The nearest is APP BrowserLayoutImageTests.widthAndHeightOverrideWithAspect.
- htmlBuilderUsesCssWidthForBlockDecorativeImageWhenHeightIsAuto — deleted. Covered now by: APP BrowserLayoutImageTests.widthAndHeightOverrideWithAspect (set the width and the height follows the aspect ratio).
- epubNodeRendererReservesHeightForFourthWingChapterLogo — deleted. Covered now by: APP BrowserLayoutUsedValueResolutionTests.inlinePercentageImageUsesFinalBlockContentWidth (percentage width); APP BrowserLayoutImageTests.blockImageBecomesOwnBlock and APP BrowserLayoutImageTests.galleryImageDoesNotPaintOverPreviousCaption (the image does not overlap the text).
- htmlBuilderDetectsSingleImagePage — deleted: legacy `imagePage` detection for a lone `<svg><image>` chapter. NOT COVERED: the browser engine has no single-image or cover-page mode. APP BrowserLayoutImageTests.svgWrappedCoverRendersAsImageAndScannerAcceptsIt shows the same input laid out as one ordinary image inside the margins.
- paginatorPageRangesTotalLengthEqualsAttrStrLength — deleted.
  - Partly covered by: APP BrowserLayoutSourceMappingTests.sourceRangesReassembleVisibleTextAcrossPages; PKG VerticalLayoutTests.sharedRubyStylesRangesAndReflow (page ranges run back to back from 0 to the source length).
  - NOT COVERED: the app's `BrowserChapterLayout.pageSourceRanges` summing to the text length. The engine test only checks their count.
- paginatorBinarySearchFindsCorrectPage — deleted. Covered now by: APP BrowserLayoutPageEngineTests.everyPageStartRoundTripsAndTapWalkerAdvances (every page start maps back to its page); PKG BrowserTableRowSpanTests.rowsTiedByASpanMoveTogether (`expectEachPageStartFindsItsPage`).
- charOffsetStoreProgressMigrationApproximatesPosition — deleted: an offset of progress × length found a valid legacy page. Covered now by: APP BookReadingProgressTests.onlineByChapter (progress ↔ place); APP BrowserLayoutSessionTests.layoutUntilSourceOffsetStopsAtTargetPage.
- charOffsetSurvivesFontSizeChange — deleted. Covered now by: APP BrowserLayoutPageEngineTests.fontChangeRestoresByOffsetNotPageNumber.
- coreTextEngineDoesNotRestoreFromLegacyCharOffsetStore — deleted. Legacy-only, nothing to cover: `BrowserLayoutPageEngine` never references `CharOffsetStore`, and its init takes no store.
- coreTextProgressFallsBackToChapterRatioBeforeByteScan — deleted: `CoreTextPageEngine.totalProgress` with no sizes read. Covered now by: APP BookReadingProgressTests.byChapterUntilTheSizesAreRead. `BookReadingProgress` is what `BrowserLayoutPageEngine.totalProgress` reads.
- coreTextProgressFallbackClampsOutOfRangeSpine — ported, as new test `readingProgressClampsOutOfRangeSpine`. It now runs against `BookReadingProgress`, through an `OnlineBrowserLayoutResourceAdapter` over a new private 100-chapter stub `HundredChapters`. The expectation is unchanged: spine 999 → 0.99. No other test checked the clamp.
- 16 tests that need the machine-local 被讨厌的勇气 EPUB, through `CoreTextPageEngine`/`CoreTextPageView`, all deleted: coreTextEngineLoadsActualPartPageBackgroundImage, coreTextEngineRendersActualPart0010BodyText, coreTextEngineRendersActualPart0009TitleCardAboveLowerHalf, coreTextEngineRendersActualPart0009VisibleTitleTextInsideCard, coreTextEnginePromotesActualPart0009TitleCardTextIntoBlockRenderable, coreTextEngineNormalizesActualPart0009BlockTextParagraphGeometry, debugActualPart0009BlockTextMetrics (a debug probe), coreTextEnginePlacesActualPart0009TitleLinesInsideTitleCard, coreTextEngineSnapshotViewControllerRendersActualPart0009Background, coreTextEngineSnapshotViewControllerRendersActualPart0009VisibleTitleTextInsideCard, coreTextPageViewLiveRenderShowsActualPart0009TitleGlyphsInsideCard, coreTextPageViewLiveRenderShowsActualPart0009BlueBackgroundNearTop, coreTextEnginePlacesActualPart0010BottomDecorationBelowBodyText, coreTextPageViewRenderPageKeepsPart0009TitleVisibleWhenBoundsDifferFromLayoutSize, coreTextEngineRendersActualPart0010BottomDecoration, coreTextEngineDoesNotDuplicateActualPart0010BottomDecoration.
  - Similar cases (not this book): APP BrowserLayoutRedChamberRegressionTests.syntheticFixtureGeometry (a translucent title card, fixed width, centred, pushed down, with text inside); APP BrowserLayoutImageTests.chapterTitleCentersWithinFixedWidthBox; APP BrowserLayoutImageTests.blockImageBecomesOwnBlock.
  - NOT COVERED: this book's part0009/part0010 pages on the browser engine (a 280px white-text title card over the part background, and a bottom decoration below the text drawn once). The deleted tests only ran on a machine that had the file.
- coreTextPageViewDrawBlockRenderableTextDrawsVisibleGlyphs — deleted: `CoreTextPageView.drawBlockRenderableText`. Legacy-only, nothing to cover.
- coreTextPageViewRendersBackgroundImagePixels — deleted: `CoreTextPageView` drawing an authored body background image. Covered now by: PKG BackgroundImageGeometryTests.pagedLayoutPaintsTheTilingOnEveryPage (a pixel check that the body background is drawn); APP BrowserLayoutImageTests.rootBackgroundPaintsOnlyOnTheCanvas; APP BrowserReaderParityTests.snapshotUsesReaderArtworkOverAuthoredBackground.
- helper colorsApproximatelyEqual — removed (only deleted tests used it)
- helper imageAttachments — removed (only deleted tests used it)
- helper makeChapterLayout — removed (only deleted tests used it)
- helper struct ProgressFallbackBuilder (`AttributedStringBuilding`) — removed (only deleted tests used it)
- helper firstLineRect (both overloads) — removed (only deleted tests used it)
- helper hasBackgroundColorInCSSBlockRanges — removed (only deleted tests used it)
- helper epubFixturePath, epubFixtureExists, testEPUBPath, testEPUBURL — removed (only the deleted part0009/0010 tests used them). The book-source fixture members stay.
- helper HundredChapters — added (private stub for the ported test)

### EPUBRenderingTests.swift — trimmed (60 → 21 tests: 39 deleted, 3 ported, 18 unchanged)

The scan counted 62 because it treats `testHTMLConfig` and `testRenderSettings` as tests. The real figures are 34 flagged by the scan, plus 8 found by reading, so 42 tests touched deleted code.

- cjkPrimaryFontIsPreservedForArabicDigitsAndLatinText — deleted: `NodeAttributedStringRenderer` kept a CJK primary font for digits and Latin text. NOT COVERED on the browser engine. The nearest is APP BrowserLayoutFontFallbackTests.latinOnlyKeepsPrimaryFace, which goes through a direct resolver and has no CJK-plus-digit case.
- hrDividerCarriesAttribute — deleted: a compile-time check of `HRDividerStyle`. Legacy-only. A dotted `<hr>` edge is in PKG BorderHintTests.horizontalRuleAttributes; a dashed one is not covered.
- bodyBackgroundTakesPriorityOverSingleImagePage — deleted. NOT COVERED: the browser engine has no single-image page, so there is no priority to test. The body background image itself is in APP BrowserLayoutImageTests.bodyBackgroundImageSourcePreservesCase.
- pageBackgroundImageUsesCoverSizing — ported: `CoreTextPageView.backgroundImageRect` → `ReaderPageBackground.imageRect(for:in:)`, same figures. No other test covers `ReaderPageBackground`.
- importantBodyBackgroundColorIsAvailableToThePageRenderer — deleted: `builder.pageBackgroundColor(from:)` with an inline `!important`.
  - Partly covered by: PKG VerticalBoxTests.theRootElementsBackgroundIsThePages (the body colour becomes the page's); APP BrowserScrollPageBackgroundTests.theChapterLeavesItsPageBackgroundToTheHost.
  - NOT COVERED: `!important` on the body's background-color.
- importantStylesheetBackgroundBeatsNormalInlineBackground — deleted. NOT COVERED: a stylesheet `!important` background-color beating an inline one. `!important` is only tested for writing-mode (PKG PrincipalWritingModeTests.importantBeatsSpecificityAndInlineStyle).
- authoredNegativeTopMarginSurvivesIntoCoreTextParagraphStyle (found by reading; `renderIR` + `testHTMLConfig`) — deleted. Covered now by: APP BrowserLayoutFixtureTests.positiveNegativeSiblingMarginCollapse (px values, not em).
- backgroundOnlyChapterStillOwnsOnePage — deleted: the legacy paginator gave an empty chapter with a background image one page.
  - Partly covered by: APP BrowserLayoutImageTests.nbspOnlyBackgroundPageStillProducesAPage (at least one page); APP BrowserLayoutPageEngineTests.aChapterWithNothingToDrawIsOneBlankBrowserPage.
  - NOT COVERED: exactly one page, with the background kept, for a background-only chapter through the engine.
- tableFootnotePopoverAnchorsToMarkerNotWholeTable — deleted: legacy table raster plus `CoreTextPageView` footnote tap. NOT COVERED: a footnote marker inside a table cell, with the popover anchored at the marker. Plain links inside cells are in PKG BrowserTableLayoutTests.linksInsideCellsStayTappable.
- authoredBodyBackgroundColorSurvivesReaderThemeUpdates — deleted. NOT COVERED: the authored body background colour surviving a reader theme change on the browser engine.
- tableModelPreservesCellLineBreakAndPerSideBorderColor — deleted (`HTMLTableModel`). Covered now by: PKG BrowserTableLayoutTests.cellVerticalAlignmentWithinRow (`<br>` in a cell, vertical-align); PKG BrowserTableCollapseTests.rowAndTableBordersReachTheEdgesTheyTouch and PKG BrowserTableCollapseTests.theWiderBorderWinsAndItsColourWithIt (per-side borders and colours); PKG BrowserTableRowSpanTests.aBorderBoxCellHeightIncludesItsPadding.
- borderlessTableRasterStaysFullyTransparent — deleted: `HTMLTableRasterizer`. Legacy-only: the browser engine lays tables out natively and does not rasterize them.
- tableRasterDrawsAuthoredCellImages — deleted. NOT COVERED: an image in a table cell in horizontal text. PKG VerticalTableTests.pictureInACell covers vertical text only.
- longTableRasterPagesKeepEveryAuthoredRow — deleted. Partly covered by: PKG BrowserTableLayoutTests.paginationSplitsBetweenRows (4 pages, last row on the last page). NOT COVERED: every row of a long table kept across the page split.
- tableRasterPreservesChapterAndFootnoteLinkRegions — deleted. Partly covered by: PKG BrowserTableLayoutTests.linksInsideCellsStayTappable (chapter link). NOT COVERED: a footnote link inside a cell.
- actualHongwuEPUBKeepsBackdropLongTOCLinksAndTableFootnotes — deleted: needs the machine-local 洪武大帝 EPUB, through `EPUBAttributedStringBuilder`.
  - Partly covered by: the ported obfuscatedFilenameTOCLinksResolveToSpineChapters (TOC href resolution); PKG BrowserTableLayoutTests.linksInsideCellsStayTappable.
  - NOT COVERED: that book's frontispiece backdrop and table footnotes on the browser engine.
- obfuscatedFilenameTOCTableLinksResolveAndCarryTapTargets — ported, renamed `obfuscatedFilenameTOCLinksResolveToSpineChapters`.
  - Kept: the `EPUBStyleResolver.resolveImageHref` + `session.chapterIndex` half, which is live.
  - Dropped: the builder/paginator/`CoreTextPageView` tap half. Link taps on the browser engine are in APP BrowserLayoutLinkInteractionTests.crossSpineHrefResolvesToTargetSpineAndFragment and PKG BrowserTableLayoutTests.linksInsideCellsStayTappable.
  - NOT COVERED: tapping a table-cell link whose href is an obfuscated filename such as `_**::ch:one*::.html`.
- hongwuProfileTableUsesActualPageHeightBeforeSplitting — deleted. Partly covered by: PKG BrowserTableLayoutTests.paginationSplitsBetweenRows. NOT COVERED: a 15-row table that fits on one page staying unsplit.
- borderBottomOnlySpanRendersAsDashedUnderlineNotABox — deleted. NOT COVERED: a `border-bottom: dashed` span drawn as an underline rather than a box.
- fullBorderSpanKeepsClosedChipBox — deleted. NOT COVERED: an inline span with a full border and radius drawn as a closed box.
- backgroundOnlySpanGetsAFilledChip — deleted. Covered now by: APP BrowserLayoutInlineDecorationTests.galleryTitlePaintsPurpleBehindWhiteGlyphs; PKG InlineMarginTests.backgroundLeavesTheMarginBare.
- ideographicSpaceAfterInlineChipIsContentNotFormatting (found by reading) — deleted. NOT COVERED for EPUB: a U+3000 after an inline chip is kept. APP OnlineChapterHTMLTests.leadingWhitespace covers U+3000 inside a line for online chapters only.
- inlineFlowSpacesAroundInlineTagsSurvive (found by reading) — deleted. Covered now by: APP BrowserLayoutInlineDecorationTests.authoredGalleryTitleRetainsSixSeparateBadges; APP BrowserLayoutFixtureTests.inlineAndBlockImagesGeometry.
- sourceIndentAfterLineBreakDoesNotLeakALeadingSpace (found by reading) — deleted. Covered now by: PKG FallbackLineBoxTests.lineStartAndDoubledSpacesTakeNoRoom; PKG InlineMarginTests.spacesAfterABoxOpeningALineAreRemoved.
- interBlockIndentationStaysDropped (found by reading) — deleted. Covered now by: PKG UnknownElementDisplayTests.whiteSpaceBetweenAnInlineElementAndABlockMakesNoLine; PKG BrowserAnonymousBlockTests.anonymousTextBlockInFloatStaysInFlow.
- narrowDisplayBlockSpanBecomesVerticalSeal — deleted. NOT COVERED: a narrow `display:block` span (`width:1em`, rounded border) becoming a one-character-per-line seal.
- imageOnlyPageUsesFullRenderBounds — deleted: the legacy `imagePage` drew full-bleed over the page. NOT COVERED: the browser engine has no full-bleed image-only page; it lays the image out inside the margins.
- decoratedContainerKeepsOuterFrameWhenChildHasBlockDecoration — deleted.
  - Partly covered by: APP BrowserLayoutRedChamberRegressionTests.syntheticFixtureGeometry (nested decorated boxes keep their margin, width and centring).
  - NOT COVERED: a dashed `<hr>` inside a framed container, and `margin: 2em 10%`.
- chatBubbleWrapperKeepsAuthoredMarginsWithoutBlankParagraphs — deleted.
  - Partly covered by: PKG BrowserBlockInInlineTests.inlineBlockHoldingABlockDrawsNoEmptyPieces (the bubble draws one fill and no empty pieces).
  - NOT COVERED: the wrapper's authored margins and the spacing between name and bubble.
- headingBackgroundFrameImageFollowsFlowPosition — deleted. Partly covered by: PKG BoxBackgroundTests.blockImageIsPlacedInThePaddingBoxAndClippedToTheBorderBox and PKG BoxBackgroundTests.percentagesAndRepeatsFollowTheBox (an element's background image sits in its own box). NOT COVERED: a heading's background frame (`background-size: 3em 3em`) drawn at the heading's flow position.
- htmlBuilderRasterizesTablesAndPreservesSemanticTag — deleted: the table raster and the semantic-tag attribute. Legacy-only; tables on the browser engine are in PKG BrowserTableLayoutTests.
- htmlBuilderRendersMathMLAsCoreTextAttachment — deleted. Covered now by: APP BrowserExternalEmbedTests.mathMarkupBecomesLatex and APP BrowserExternalEmbedTests.eachKeyIsDrawnOnceAndCarriesItsAlternative; PKG ExternalEmbedTests.eachDrawnElementHoldsOnePictureCharacter.
- decoratedPhoneContainersFollowFlowPositions — deleted.
  - Partly covered by: APP BrowserLayoutFixtureTests.nestedContainingBlockDerivation (% width resolves against the container); APP BrowserLayoutImageTests.galleryImageDoesNotPaintOverPreviousCaption (a 90% image in a 90% div, no overlap with text).
  - NOT COVERED: two bordered containers following flow order and not pinned to the page top.
- pageBreakInsideAvoidKeepsPhoneContainerTogether — deleted. NOT COVERED: `page-break-inside: avoid`. The nearest is PKG BrowserInlineBlockTests.pageEndMovesTheWholeBox, which is about inline-blocks.
- htmlBuilderRendersAlignStarMathMLTableAsAttachment (found by reading) — deleted. Partly covered by: APP BrowserExternalEmbedTests.mathMarkupBecomesLatex (a two-column `<mtable>` becomes `aligned`). NOT COVERED: the `align-star` `<mtable>` input (label columns, `<mspace>`).
- renderableNodeRendererRendersMathMLAsCoreTextAttachment — deleted. Partly covered by: the same MathML tests as htmlBuilderRendersMathMLAsCoreTextAttachment. NOT COVERED: an `<mfrac>` input.
- rubyParagraphReservesAnnotationLineHeight (found by reading) — deleted. Covered now by: APP BrowserLayoutRubyLayoutTests.annotationIncreasesAscentAndStaysAboveBase (the same test also exists in PKG).
- htmlBuilderEmitsEPUBMediaAttachmentForAudioVideo — deleted. Covered now by: APP BrowserMediaPronunciationParityTests.videoSourceChildProducesReplacedFragmentAndMediaIdentity and APP BrowserMediaPronunciationParityTests.publicationMediaURLUsesChapterRelativeResourceIdentity; PKG EmbeddedContentTests.anAudioWithControlsIsABarTheHostPlays.
- htmlBuilderHonorsDirAttributeAndCSSDirection (found by reading) — deleted. Partly covered by: PKG BrowserDirectionTests.cssDirectionAndLtrInside and PKG BrowserDirectionTests.drawnPiecesKeepBaseDirection. NOT COVERED: `dir="rtl"` on `<body>` (only div/p are tested).
- hebrewLanguageMetadataDefaultsReflowableTextToRTL — ported, renamed `hebrewRTLPageProgressionDoesNotDefaultToVerticalWriting`.
  - Kept: the `PublicationSession` checks (progression rtl, not vertical-rl).
  - Dropped: the `EPUBAttributedStringBuilder` half, which checked that a paragraph of a book whose `dc:language` is `he` gets RTL base direction.
  - NOT COVERED: a Hebrew `dc:language` making reflowable text RTL by default. In the live app, `HTMLWritingDirectionResolver.defaultDirection(forLanguage:)` is only called from `PublicationSession` for the vertical check, so the browser engine may not apply this default at all (see the decisions below).
- tocLabelAndDescRenderOnSeparateLines — deleted. NOT COVERED: nav TOC label and description on separate lines, with the description indented. Parsing of the selector is still covered by the kept childCombinatorSelectorIsParsedNotDropped and by PKG ExtractionPrimitiveTests.parserRetainsCascadeAndNamespaceSelectors.
- hebrewRTLParagraphsStayFlushRight — deleted. Covered now by: PKG BrowserDirectionTests.trailingSpaceKeepsRightEdge and PKG BrowserDirectionTests.shortLineStartsAtRight.
- helpers tableImageRunInfos, firstMathImageRunInfo, firstLineRect (both overloads), avoidPageBreakInsideRanges, testHTMLConfig — removed (they use deleted types, and only deleted tests used them)
- helpers colorMatches, imageContainsVisiblePixel, shapedFontName, testRenderSettings, static hongwuPath — removed (no remaining use after the deletions)
- 4 orphaned `// MARK:` lines whose tests were all deleted — removed (HR divider, inline per-side borders, whitespace processing, vertical chapter seal)
- Kept: epubXHTML, makeEPUBArchive (used by the remaining PublicationSession tests). All imports kept.

### ReaderPositionWalkTests.swift — deleted whole file
Every test goes through the file's `layout` / `twoChapters` / `after` / `before` helpers, which build a `CoreTextPaginator.ChapterLayout` (with `CoreTextChapterFramesetter`) and step with `CoreTextReadingPositionMapper`. All three types are gone. The browser engine walks with the index-derived `PagePositionWalking` extension (`PageRenderingProvider.swift`). It has no partial layouts (`isPartial` is not in `Modules/Core/ReaderCore/BrowserLayout`).
- steppingForwardInsideAChapterLandsOnTheNextPageStart — deleted: the legacy mapper's within-chapter forward step. Covered now by: BrowserLayoutPageEngineTests.everyPageStartRoundTripsAndTapWalkerAdvances, BrowserChapterAdditionsTests.cardsOnlyPageIsAPosition (browser engine)
- steppingForwardFromMidPageStillLandsOnTheNextPageStart — deleted: forward step from a mid-page offset (legacy mapper). Covered now by: NOT COVERED: a browser-engine forward step from a position inside a page (not at its start) landing on the next page's start. Existing browser tests step only from page starts.
- steppingBackwardInsideAChapterLandsOnThePreviousPageStart — deleted: legacy mapper's backward step. Covered now by: BrowserLayoutPageEngineTests.everyPageStartRoundTripsAndTapWalkerAdvances (positionBefore(next) == position), BrowserChapterAdditionsTests.cardsOnlyPageIsAPosition
- lastPageOfAChapterStepsToTheNextChaptersFirstPage — deleted: the chapter-boundary forward step (legacy mapper). Covered now by: BrowserLayoutPageEngineTests.everyPageStartRoundTripsAndTapWalkerAdvances (walks every page across 3 chapters), BrowserChapterAdditionsTests.cardsOnlyPageIsAPosition ("Across the chapter's edge both ways")
- chapterEndSentinelStepsToTheNextChaptersFirstPage — deleted: `.chapterEnd(n)` → next chapter's start (legacy mapper). Covered now by: NOT COVERED: stepping forward from the `.chapterEnd` sentinel on the browser engine. ReaderTapTurnStepTests only checks that a loading chapter's last page is shown as `.chapterEnd`.
- firstPageOfAChapterStepsBackToThePreviousChaptersEnd — deleted: backward chapter-boundary step (legacy mapper). Covered now by: BrowserChapterAdditionsTests.cardsOnlyPageIsAPosition ("back from the next chapter lands on the cards")
- lastPageOfTheLastChapterHasNoNextPage — deleted: nil at the book's end (legacy mapper). Covered now by: NOT COVERED: `positionAfter` returning nil on the last page of the book (browser engine)
- firstPageOfTheBookHasNoPreviousPage — deleted: nil at the book's start (legacy mapper). Covered now by: NOT COVERED: `positionBefore` returning nil on the first page of the book (browser engine)
- aChapterWithNoLayoutCannotBeSteppedFrom — deleted: no step from a chapter with no layout (legacy mapper). Covered now by: NOT COVERED on the browser engine, where a chapter not laid out yet is a placeholder page in the index space. Its turns are covered by ReaderTapTurnStepTests.
- partialLayoutStepsToTheFirstUnmeasuredCharacterNotTheNextChapter — deleted: partial CoreText layout. Covered now by: legacy-only, nothing to cover (the browser engine has no partial layouts)
- partialLayoutCoveringEverythingStillCrossesTheBoundary — deleted: partial CoreText layout. Covered now by: legacy-only, nothing to cover
- standingOnTheFirstUnmeasuredCharacterIsNotItsOwnNextPage — deleted: partial CoreText layout. Covered now by: legacy-only, nothing to cover
- beyondTheMeasuredRangeHasNoNextPageYet — deleted: partial CoreText layout. Covered now by: legacy-only, nothing to cover
- partialLayoutStillStepsWhileInsideTheMeasuredRange — deleted: partial CoreText layout. Covered now by: legacy-only, nothing to cover
- repaginatingAnEarlierChapterDoesNotMoveAStepsDestination — deleted: legacy mapper across a re-paginated earlier chapter. Covered now by: NOT COVERED as a walker test on the browser engine. BrowserChapterAdditionsTests' "A page drawn once is cached by its chapter…" covers renumbering for the page cache only.
- helpers layout, twoChapters, after, before — removed with the file.
- Note: `Technotes/ReaderPagingContract.md:71` and `Technotes/ReaderTranslation.md:85` name this file. I did not edit them (outside my list).

### ReaderTranslationLayoutTests.swift — trimmed
`ReaderTranslationLayout` (the legacy splice) is gone. The browser engine does 整章翻譯 with `BrowserReaderTranslation` → `BrowserLayoutConfig.textSupplements`. The helper `splice` used the gone type, so every test but `paragraphKeys` died.
- bilingualSplice — deleted: legacy splice, 對照 mode. Covered now by: BrowserLayoutPageEngineTests.translationLaysOutOnTheBrowserEngine (browser engine). Also YueduCoreText package TextSupplementTests.addedTextFollowsItsUnit.
- translationOnlySplice — deleted: legacy splice, 只顯示譯文 mode. Covered now by: YueduCoreText package TextSupplementTests.replacedUnitIsNotDrawn ("text in place of a unit stands where the unit ends…")
- nothingToSplice — deleted: legacy splice returns nil with no translations / mode off. Covered now by: YueduCoreText package TextSupplementTests.noAdditionsNoChange. NOT COVERED: an app-side test that `BrowserReaderTranslation.supplements` returns nothing for mode `.off` / empty table.
- inlineBoxHeading — deleted: legacy attributes copied onto a translation (`HTMLAttributedStringBuilder.InlineBorderBoxStyle`). Covered now by: YueduCoreText package TextSupplementTests "text added after a unit in an inline box is in a box of its own"
- mainTextLook — deleted: the legacy splice picked the paragraph's dominant run attributes for the translation. Covered now by: NOT COVERED: the browser engine lays a supplement out in its block's style. No test checks that a bold lead-in or a hidden quote mark does not set the translation's look.
- designedTitle — deleted: legacy `ChapterTitleAttributedBuilder` design placeholder left untranslated. Covered now by: NOT COVERED: that a designed chapter title (ChapterTitleArt on the browser engine) takes no translation.
- blockBoxes — deleted: legacy block/container render attributes copied to the translation. Covered now by: YueduCoreText package TextSupplementTests.replacedAndAddedLinesInOneBox (each keeps its box's look)
- highlightedParagraph — deleted: legacy splice dropped the dialogue highlight colour from the translation. Covered now by: NOT COVERED: on the browser engine, a highlighted (DialogueHighlighter) paragraph's translation in the book's own colour.
- dialogueBubble — deleted: legacy `ReaderDialogueBubbleMarker` bubble cloned for the translation. Covered now by: YueduCoreText package TextSupplementTests.bubbleTakesItsOwnBubble ("a dialogue bubble's text is in a bubble of its own, as wide as its text")
- positionsRoundTrip, bookTextStaysInPlace, translationPositionWithoutTranslation — deleted: legacy display↔source offset mapping of the splice. Covered now by: legacy-only. The browser engine takes no source character for a translation (TextSupplementTests.addedTextFollowsItsUnit asserts the source text is unchanged). The "position inside a translation falls back to its book text" behaviour is covered by BrowserChapterAdditionsTests.cardsOnlyPageIsAPosition (translationOffset 99 → still found).
- annotationsAroundTranslations, selections — deleted: legacy display-range splitting for annotations and selections across a spliced translation. Covered now by: legacy-only (no splice on the browser engine)
- pageTurningThroughTranslations, paginatedChapter — deleted: `CoreTextReadingPositionMapper` turning through spliced pages. Covered now by: YueduCoreText package TextSupplementTests.pageOfAddedTextIsAPosition / sideBySideAddedPagesArePlaces. Browser turn-through is BrowserChapterAdditionsTests.cardsOnlyPageIsAPosition (same translationOffset positions).
- paragraphKeys — kept (`ReaderTranslationText` is live)
- helpers splice, source, translations, body, translationAttributes, chapterLayout, walk — removed (only deleted tests used them)
- Note: `Technotes/ReaderTranslation.md:83` lists the deleted tests. I did not edit it.

### ReaderSettledPositionTests.swift — ported
`ReaderSettledPosition.resolve` (live, used by `CoreTextPagedView`) reads a layout only through its `pageIndex` closure. The legacy paginator, `CoreTextReadingPositionMapper` and `ReaderTranslationLayout.Decorations` only made the two page tables (without and with the comments). I replaced them with a private `Pages` table of hand-written page starts: plain = 16 pages of 100 characters; decorated = 60 characters a page plus one page of cards only, at `(600, translationOffset: 0)`. Assertions are unchanged. What's lost: the end-to-end realism of laying out a real chapter with real 段評 cards. No Browser* test exercises `ReaderSettledPosition` (grep finds it only in this file and `CoreTextPagedView.swift`).
- reopenBeforeCommentsArrive — ported: the paginator layouts became the `plain`/`decorated` tables; the test is now sync.
- reopenOnPageOfCards — ported: same; the cards-only page is the table's `(600, translationOffset: 0)` start.
- pageStartWhenNotTheSamePlace — ported: it used `Self.layout` (paginator) for its page index; now `plain`.
- helpers chapter, layout, renderSize, attributes — removed; replaced by `Pages`, `plain`, `decorated`. `page(of:in:)` and `pageStart(_:in:)` kept, now over `Pages`.

### CoreTextWritingModeTests.swift — trimmed (name kept; 4 tests + the 3-test `CJKLineBreakPolicyTests` suite remain, 1 of them ported)
Finding: this file had **no browser-engine tests**. Every `vertical-rl` hit sat inside a legacy-builder/paginator test. What remains: `verticalChapterTitleCanvasStartsAtBlockStart`, `verticalRegexDecorationPaddingAxes` and `interactionOverlayDrawsVerticalUnderlineStrokes` (live types), the ported `verticalPaginationStoresWritingModeAndVerticalGlyphAttribute`, and the `CJKLineBreakPolicyTests` suite in the same file.
- verticalPaginationStoresWritingModeAndVerticalGlyphAttribute — ported: AGENTS.md names it in its example `-only-testing:` command, so it keeps its name. It now lays a `vertical-rl` chapter out with `BrowserLayoutDocument` (config `writingMode = .verticalRTL`). It asserts every text fragment's `writingMode == .verticalRTL` and that every fragment's `ctLine` has a run with `kCTVerticalFormsAttributeName` (the same check as the package's VerticalTableTests).
- zeroBottomReservationReachesContentEdge — deleted: legacy paginator bottom reservation and cache. Covered now by: legacy-only, nothing to cover
- coreTextPaginatorHandlesLongComplexUnicodeText — deleted: legacy paginator on long complex Unicode. Covered now by: NOT COVERED as such on the browser engine (no app test feeds a long mixed-script/emoji chapter through BrowserLayoutDocument and checks text coverage)
- epubCSSPageBreakStylesForceCoreTextPageBoundaries — deleted: legacy builder's `pageBreakAttribute` + paginator. Covered now by: NOT COVERED, and not implemented on the browser engine: `PageFragmentation.swift:549` in the package says the engine does not parse `break-before`/`break-after` (or `page-break-*`) yet. **Flag: CSS forced page breaks no longer have an engine that honours them.**
- cssBodyWritingModeInheritsIntoParagraphStyle — deleted: legacy builder's paragraph-style writing mode. Covered now by: YueduCoreText package PrincipalWritingModeTests (bodyInheritsHtml, classOnBody, …), ChapterWritingModeEngineTests.browserAuto (browser engine)
- verticalEPUBBodyTextAlignLeftStaysLeftAligned — deleted: legacy builder's vertical text-align. Covered now by: NOT COVERED: `text-align: left` in a vertical-rl block on the browser engine (BrowserDirectionTests covers RTL horizontal only)
- paginationCacheDifferentiatesParagraphStyleChanges — deleted: legacy pagination cache key. Covered now by: legacy-only, nothing to cover
- verticalEPUBParagraphKeepsLeadingIdeographicSpacesAfterPreviousBlock — deleted: legacy builder keeping leading U+3000 in vertical. Covered now by: NOT COVERED: leading ideographic spaces of a vertical paragraph on the browser engine
- verticalTitlePageMarginTopDoesNotForcePublisherOntoSecondPage — deleted: legacy vertical title-page margin. Covered now by: YueduCoreText package LeadingMarginPaginationTests "a vertical title lowered by more than a page starts the first page"
- paintedVerticalIndentMovesInkDownWithoutTurningTheGlyphs — deleted: CoreTextPageView painting of vertical indent. Covered now by: BrowserLayoutTextIndentTests.nonZeroIndentUsesTheVerticalInlineAxis (browser engine)
- verticalParagraphsIndentOnlyTheirFirstColumn — deleted: legacy paginator. Covered now by: BrowserLayoutTextIndentTests.nonZeroIndentUsesTheVerticalInlineAxis
- verticalLatinRangesLieOnTheirSideCentred — deleted: legacy paginator's sideways Latin. Covered now by: YueduCoreText package TextOrientationTests "`mixed` lays Latin letters on their side"; VerticalTypographyAcceptanceTests.rotatedRunsSitOnTheColumn (another group's file)
- verticalImagePlaceholdersUseVerticalRunDelegateMetrics, horizontalImagePlaceholdersKeepHorizontalRunDelegateMetrics — deleted: legacy `RunDelegateProvider` / `ImageRunInfo` metrics. Covered now by: YueduCoreText package VerticalImageReferenceTests.inlineImagesAreUprightAndCentredOnTheirColumn (vertical). Horizontal: legacy-only.
- verticalSmallSpansUseInlineAnnotationDelegate, verticalLongSmallSpansBecomeSplitInlineAnnotationDelegates, verticalInlineAnnotationStripsFlowMetricsBeforeManualDrawing, verticalPreparationReachesTextAfterSplitInlineNote, verticalScrollChunksDrawImagesNestedInsideInlineAnnotations — deleted: legacy inline-annotation (割注-style small span) delegates and the chunk slicer. Covered now by: legacy-only. The browser engine lays small spans out as CSS inline boxes; there is no annotation delegate.
- verticalEPUBRubyTagsBecomeCoreTextRubyAnnotations — deleted: legacy builder's CTRubyAnnotation. Covered now by: YueduCoreText package VerticalLayoutTests.pagedAndContinuousRuby; BrowserLayoutRubyLayoutTests (browser engine)
- verticalPageViewHitTestsSidewaysLatinLinkRuns — deleted: CoreTextPageView vertical link hit-test. Covered now by: NOT COVERED: tapping a sideways Latin link run on a vertical browser page (BrowserLayoutLinkInteractionTests has no vertical case)
- verticalLeadingIdeographicSpacesReserveFirstLineAdvance — deleted: legacy paginator. Covered now by: NOT COVERED (see the U+3000 item above)
- verticalInlineImagePaddingLeftDoesNotShiftColumnCenter, verticalInlineImageCentersOnTypographicCenter — deleted: both go through the legacy builder + paginator helpers. Covered now by: YueduCoreText package VerticalImageReferenceTests.inlineImagesAreUprightAndCentredOnTheirColumn
- verticalFrameAttributesRequestRightToLeftProgression — deleted: `CoreTextPaginator.frameAttributes`. Covered now by: legacy-only, nothing to cover
- helpers firstImageRunInfo, firstInlineAnnotationInfo, rubyAnnotation, rubyText, paragraphStyle, cgFloatValue, verticalLatinCenteringOffset, containsNonWhitePixel, containsMagentaPixel, renderPageImage, location, verticalInlineAttachmentMidX, verticalInlineAttachmentAlignment, and the file-level forcedPageBreakLocations and pageText — removed (only deleted tests used them). `containsYellowPixel` kept (the overlay test uses it).

### CoreTextScrollTests.swift — trimmed
These 14 are the tests the 5-3 notes planned for deletion in 5-6. The 19 tests left drive the scroll controller and engine on the browser engine. They depend on `ScrollTestSupport.swift` (`engines`, `chapter`, `EPUBPageRenderer.loadTXTBook`) and `MockBrowserLayoutResource` (declared in BrowserLayoutPageEngineTests.swift). Neither file is on my list, so if another group guts them these tests break.
- reusedChunkCellDiscardsPreviousRenderedContents — deleted: `CoreTextChunkCollectionCell` reuse. Covered now by: BrowserScrollTileCellTests.configuringAReusedTileKeepsSurfaceAndRefreshesSourceOwner, recyclingUnderReaderGesturesHasBoundedInteractionWork (browser engine)
- chunkSlicerStartsTrimmedChunksAtParagraphBoundaries — deleted: `CoreTextChunkSlicer`. Covered now by: BrowserScrollDocumentTests.longChapterIsOneContinuousFlow, adjacentTilesCoverTheDocumentWithoutLoss (no slicing on the browser path)
- scrollChunksRetainPublicationAuthoredPageBackdrop, scrollBackdropUsesViewportSizedTiles — deleted: legacy backdrop on chunks / `CoreTextChunkBackdropView`. Covered now by: BrowserScrollPageBackgroundTests (theChapterLeavesItsPageBackgroundToTheHost, thePageBackgroundImageIsSizedToOneScreen, aFixedPageBackgroundSpansTheScreenAndStaysWhileTheTextScrolls, aScrollingPageBackgroundRepeatsOnePagePerScreen)
- shortBackdropChapterFillsOneViewport, verticalShortBackdropChapterFillsOneViewport, shortChapterWithoutBackdropKeepsNaturalHeight, longBackdropChapterIsNotPadded — deleted: legacy short-chapter padding to one viewport. Covered now by: legacy-only. Per the 5-3 notes, browser chapters have had their natural height in scroll since 0.47; BrowserScrollDocumentTests.contentHeightIsTheWholeChapterNotAViewport.
- styledEPUBScrollChunksKeepBlockRenderables — deleted: legacy block renderables carried in chunks. Covered now by: BrowserScrollDocumentTests.scrollFlowCarriesTheSameTextAsPagedLayout (the scroll document is the paged layout's flow; block boxes are display-list fills)
- scrollChunksWrapTextAroundCSSFloatImages — deleted: legacy builder + slicer float wrap. Covered now by: BrowserLayoutFloatLayoutTests.leftFloatWithMultiLineText / rightFloatWithMultiLineText / textExceedingFloatBottomRestoresFullWidth (browser engine; scroll reuses the same layout)
- actualProjectHailMaryBuildsIRScrollChunks, actualHatedCourageKeepsTitleInVerticalIRScrollChunks — deleted: `EPUBAttributedStringBuilder` + slicer on local EPUB fixtures (skipped without the files). Covered now by: legacy-only, nothing to cover
- verticalScrollSlicingProducesHorizontalChunks, verticalRTLScrollTerminalChunkShrinksToUsedColumns — deleted: legacy vertical slicing. Covered now by: BrowserVerticalReaderRouteTests.pagedAndScrollUseBrowserWithRTLTiles (browser engine)
- helper expectContinuousChunks — removed (only deleted tests used it)
- helpers fixtureURL, projectHailMaryPath, hatedCouragePath, fixtureContentWidth, fixtureContentHeight — removed (only the deleted fixture tests used them)
- helper verticalChapterWithShortColumns — removed. It was already unused at HEAD; its only user, horizontalRTLRestoresTheColumnNotTheChunk, was deleted in 5-3a.

### CoreTextViewportPaintTests.swift — trimmed (2 tests remain: measurePaintBoundsOnIdenticalShapedLines, paintEnvelopeContainsShapedInkWithoutGlyphOutlineQueries; both use the package's live `TextLinePaintBounds`)
Every other test built `CoreTextChunk`s with the gone `CoreTextChunkSlicer` (private helper `chunks`). They fed them to `ReaderViewportFragmentHost.update(_:coreText:…)` (gone), `CoreTextChunkDrawView`, `CoreTextPaintFragment` or `CoreTextChunkCollectionCell`.
- measureLoadedChunkPaintPreparation — deleted: `CoreTextPaintFragment.make` timing. Covered now by: BrowserViewportHotPathTests.viewportSizedPaintBatchesPreservePixelsAndMeasureRasterCost (browser engine)
- fragmentsMatchOriginalPixelsAndNeverChangeLayout — deleted: legacy chunk fragment pixels. Covered now by: BrowserViewportFragmentTests.workerDrawsWithItsOwnTextLinesAndIdenticalPixels, actualLayerCompositionPreservesRichTextAndCSSPaint
- retainedLayersMatchWholeChunkAtFractionalScrollOffsets — deleted: host compositing of CoreText input. Covered now by: BrowserViewportHostTests.smallScrollUpdatesPreserveVisibleGlyphScreenPositions, BrowserViewportFragmentTests.actualLayerCompositionPreservesRichTextAndCSSPaint
- smallReversalsRetainPaintAcrossChunkAndChapterBoundaries — deleted: CoreText input reuse on reversal. Covered now by: BrowserViewportFragmentTests.moderateForwardAndReverseMotionReusesContentAcrossOldTileBoundary
- evictionAndNewLayoutOwnerCannotLeaveOldText — deleted: CoreText owner eviction. Covered now by: BrowserViewportFragmentTests.evictionReentryMemoryPressureAndReplacementKeepOnlyCurrentOwners
- rasterWorkerMatchesMainThreadPaintAndNeverRunsOnMain — deleted: CoreText raster worker. Covered now by: BrowserViewportFragmentTests.browserFragmentsArePaintedOffTheMainThread, workerDrawsWithItsOwnTextLinesAndIdenticalPixels
- visibleFragmentsStayBlankUntilTheirBitmapArrives — deleted: CoreText input path. Covered now by: BrowserViewportFragmentTests.browserFragmentsArePaintedOffTheMainThread (same assertions on browser fragments)
- fragmentsAheadInTheDirectionOfTravelArePaintedBeforeTheyEnter — deleted: CoreText input prefetch. Covered now by: BrowserViewportHostTests.prefetchedTileUsesCurrentSnapshotBeforeBecomingVisible (tile prefetch). NOT COVERED: the fragment host painting fragments ahead in the direction of travel (`lateFragmentCount == 0` after an approach) for browser fragments.
- underlineSettingChangeRepaintsWithTheNewDecoration — deleted: CoreText chunk repaint on the 劃線 setting. Covered now by: NOT COVERED: a change to `readerTextUnderlineDecorationEnabled` repainting already-rastered browser scroll fragments (BrowserViewportFragmentTests.positionOnlyMovesSurfaceButActualPaintAndScaleChangesRedraw covers paint changes in general)
- enteringSurfaceSubmitsOnlyItsLinesAndMeasuresBothPaths — deleted: `CoreTextChunkDrawView` line-subset timing. Covered now by: BrowserViewportFragmentTests.workerDrawsWithItsOwnTextLinesAndIdenticalPixels; BrowserViewportHotPathTests.viewportSizedPaintBatchesPreservePixelsAndMeasureRasterCost
- mountedBackingStoresStayPaintedDuringSmallGestures — deleted: CoreText backing-store reuse vs `CoreTextChunkDrawView`. Covered now by: BrowserViewportFragmentTests.moderateForwardAndReverseMotionReusesContentAcrossOldTileBoundary
- externalPaintKeepsSelectionAndVoiceOverInTheCell — deleted: `CoreTextChunkCollectionCell`. Covered now by: BrowserScrollTileCellTests.externalContentSurfaceRetainsSelectionLinksVoiceOverAndPlayback
- helpers chunks, rasterFormat, expectCompositedPixels — removed (only deleted tests used them)

### ChapterOutlineTests.swift — trimmed + ported
`ChapterOutline.make`, `EstimatedHeightModel`, `ChapterOutline.cjkFraction`, `CoreTextChunkSlicer` and `CoreTextChunk` are gone. `ChapterOutline(chapterIndex:fragments:)`, `measured`, `grouped`, `fragmentIndex(containing:)`, `recordActualHeight` and `FragmentGeometryStore` are live. I checked that `private(set) var fragments` does not hide the memberwise init from another file (scratch `swiftc -typecheck`); AnchorCompensatorTests already calls it.
- fragmentRangesTileTheChapter — deleted: `ChapterOutline.make`'s paragraph tiling. Covered now by: legacy-only. Live outlines come from scroll items through `grouped`/`measured`, which copy each item's range (measuredOutlineMatchesChunksExactly).
- chapterWithoutTrailingNewlineTiles — deleted: `make` tiling. Covered now by: legacy-only, nothing to cover
- blankParagraphsBecomeFragments — deleted: `make` tiling. Covered now by: legacy-only, nothing to cover
- estimatedHeightScalesWithCharacterCount, narrowColumnDoesNotDivideByZero, cjkAdvancesWiderThanLatin — deleted: `EstimatedHeightModel`. Covered now by: legacy-only, nothing to cover
- cjkFractionDetectsScript — deleted: `ChapterOutline.cjkFraction`. Covered now by: legacy-only, nothing to cover
- emptyChapterIsEmpty — ported: through the new hand-built `makeOutline`; checks an empty outline's `totalEstimatedHeight` / `hasEstimates`.
- fragmentLookupByCharacterOffset — ported: `makeOutline` now builds one estimated `FragmentDescriptor` per paragraph by hand (`NSString.paragraphRange`) and calls `ChapterOutline(chapterIndex:fragments:)`; the test body is unchanged.
- storeTotalMatchesSumOfFragments, fragmentOffsetsAccumulateAcrossChapters, prependedChapterComesFirst, removingChapterDropsItsGeometry, recordingOutOfRangeHeightIsIgnored — ported: same `makeOutline` change; bodies unchanged.
- measuredOutlineMatchesChunksExactly, flatIndexWalksChaptersInScrollOrder, groupingCoversEveryChunk, groupingEmptyChunksYieldsNothing, verticalOutlineUsesWidthAsExtent — ported: the sliced `CoreTextChunk`s became a private `MeasuredItem: ScrollFragmentMeasuring` (chapterIndex, charRange, width, height) with uneven, non-round sizes (`measuredItems(_:chapterIndex:)`). Assertions are unchanged. What's lost: "real CoreText numbers" — the sizes are now hand-written.
- measuredHeightNeverRegresses, demotingAnEstimatedFragmentIsANoOp — unchanged (FragmentDescriptor only)
- helper slicedChunks — replaced by `MeasuredItem` / `measuredItems`. The `makeOutline` parameter `contentWidth` was dropped (no caller passed it).

### CoreTextPipelineTests.swift — trimmed (the `CJKTypographyProcessorTests` suite, 13 tests, stays; the other two suites in the file are deleted)
- Suite `CSSPropertyApplierTests` ("HTMLCSSPropertyApplierRegistry"): fontStyleItalic, fontStyleNormal, fontWeightBold, textAlignCenter, textAlignLeft, fontSizePx, displayBlock, unknownPropertyIgnored — deleted: the legacy builder's CSS applier registry (`HTMLCSSPropertyApplierRegistry`, `HTMLCSSApplyContext`, `HTMLAttributedStringBuilder.ResolvedStyle`). Covered now by: the browser engine's CSS cascade. App: LexborComputedStyleCoverageTests (coverageTableMatchesMigrationContract, fontSizePrecedesDependentLengthsRegardlessOfDeclarationOrder, cssWideValuesRespectInheritanceAndCSSInitialValues, …) and BrowserLayoutPageEngineTests.selectedEPUBFontOverridesAuthorFamilyAndResets (bold/italic traits). Package: its Engine suites. NOT COVERED as a one-property-per-test table: italic/normal, bold, text-align left/center, px font-size, display:block and an unknown property being ignored on the browser cascade.
- Suite `ChapterLayoutTests` ("CoreTextPaginator.ChapterLayout"):
  - withUpdatedColorsPreservesStructure, withUpdatedColorsChangesTextColor, withUpdatedColorsEmptyStringReturnsSelf — deleted: `CoreTextPaginator.ChapterLayout.withUpdatedColors`. Covered now by: legacy-only. The browser engine's theme swap is CoreTextScrollTests.themeChangeKeepsNonColorRenderSettings plus the engine's own theme tests.
  - readerBackgroundImageOverridesAuthoredPageBackground — deleted: `CoreTextPageView.renderPage` with a reader background over an authored one. Covered now by: BrowserReaderParityTests.snapshotUsesReaderArtworkOverAuthoredBackground (browser display list: reader artwork replaces the authored background paint)
  - helpers makeLayout, solidImage, renderedPixel — removed with the suite
- Also removed with the CSS suite: helpers makeDefaultStyle, makeContext

### OnlineReaderPipelineUnificationTests.swift — trimmed + ported
`OnlineProviderAttributedStringBuilder`, `AttributedStringBuildingError`, `HTMLAttributedStringBuilder.internalLinkAttribute`, `CoreTextPageEngine` and `CoreTextPaginator` are gone. `ChapterFetcher.buildRenderableNormalizedHTML` is live: it is the fetch-time normalizer whose output the browser engine lays out through `OnlineChapterHTML.prepared`. Many tests had two halves: normalized-HTML assertions, then a legacy build. They are ported by keeping the HTML half.
- renderBodyIsExplicit, breakInsideAuthoredBlockStaysSoftLineBreak, authoredParagraphStructureKeepsInteriorBreaks, cacheOnlyReportsMissingContent — unchanged
- chapterSizeExcludesInlineSVGArtwork — deleted: the legacy builder's `chapterDataSize` leaving base64 artwork out. Covered now by: legacy-only. `OnlineBrowserLayoutResourceAdapter.chapterDataSize` returns 0, so online books never estimate from bytes.
- plainChapterSizePreservesLiteralText — deleted: same `chapterDataSize`. Covered now by: legacy-only, nothing to cover
- providerHTMLKeepsParagraphs — deleted: legacy build of `<p>` paragraphs. Covered now by: OnlineChapterHTMLTests.paragraphs (browser engine)
- singleHTMLParagraphWithInteriorNewlinesRendersDistinctParagraphs — ported (reduced; retitled "…becomes distinct <p> paragraphs"): kept the normalized-HTML check (4 `<p>`); dropped the legacy build's line split. Browser side of "each `<p>` is its own paragraph": OnlineChapterHTMLTests.paragraphs.
- breakSeparatedSourceContentRendersIndentedParagraphs — ported (reduced; retitled "…becomes one <p> per paragraph"): kept the normalized-HTML checks (4 `<p>`, no `<br>`); dropped the legacy build's indent check. Browser indents: OnlineChapterHTMLTests.paragraphs.
- plainBodyWithRetainedSourceTitleArtwork (3 arguments) — ported (reduced): kept the SwiftSoup checks on the normalized HTML; dropped the legacy build (no `data:`/`showCmt` in the text, the title picture in the title paragraph with a title-review href). Browser title picture: OnlineChapterHTMLTests.titleKeepsItsPictures.
- leadingTitleReviewImageJoinsChapterHeading — ported (reduced): kept the `<h1>`/body HTML checks; dropped the legacy build (attachment in the title paragraph, at the title's font size). Browser: OnlineChapterHTMLTests.titleKeepsItsPictures. NOT COVERED: "the title bubble is drawn at the title's size" on the browser engine (reviewPictures checks body bubbles at text size only).
- standaloneParagraphReviewAnchorsRejoinPrecedingParagraph — ported (re-expressed on live code): the legacy check ("review link in the same attributed paragraph") is replaced by a SwiftSoup check on the normalized HTML: both `a.yd-review-image` have a `<p>` parent whose text is 第一段。 / 第二段。. `ChapterFetcher.reattachStandaloneParagraphReviews` does this repair; ChapterBuildStageTimingTests.reviewRepairPlacement checks the same placement at scale.
- fullReviewCardStartsSeparateParagraphAfterBadge — ported (reduced): kept `data-yd-review-style="full"` in the normalized HTML; dropped the legacy build; title reworded to "a FULL review card after an inline badge is marked as a full card". NOT COVERED: a FULL card inside the same `<div rs-native>` as text and a badge starting its own line on the browser engine (OnlineChapterHTMLTests.reviewPictures has the card as a sibling between paragraphs, not inside one).
- fullHotReviewCardStaysTappableThroughPagination — ported (reduced): kept stage 1 (sanitizing yields the review anchor); trimmed the doc comment and retitled it "a FULL hot-review card is sanitized into a review anchor"; dropped stage 2 (attributed link) and stage 3 (`CoreTextPaginator` attachment). Browser "a drawn card/bubble carries its ydreview link": OnlineChapterHTMLTests.reviewPictures, OnlineBrowserLayoutResourceAdapterTests.reviewBubbleFollowsTheTheme.
- fullReviewCardsPreserveNewlineParagraphGeometry — ported (reduced; retitled "…keep newline-separated prose in <p> paragraphs"): kept the normalized-HTML checks (3 `<p>`, no full-card wrapper div); dropped the legacy indent/段距 check. Browser: OnlineChapterHTMLTests.paragraphs.
- qimoReviewsPreserveCRLFParagraphGeometry — ported (reduced; retitled "…keep CRLF-separated prose in <p> paragraphs"): same as above (3 `<p>`, 2 full cards).
- providerCacheMissBecomesEngineSignal — deleted: legacy builder's `contentNotCached` mapping. Covered now by: OnlineBrowserLayoutResourceAdapterTests.pendingChapterArrives, BrowserChapterContentPendingTests.pagedChapterWaitsForItsContent (browser engine)
- failingProviderLeavesPagedReaderAlive — deleted: `CoreTextPageEngine` with a throwing provider. Covered now by: BrowserLayoutPageEngineTests.unreadableChapterShowsFailurePage / failedChapterIsSettledAcrossCancels (browser engine; mock resource, not `FetchError.emptyContent` / `URLError(.timedOut)` from an online provider)
- providerBuilderRendersReviewBadgesFromCachedHTML — deleted: legacy build of a cached `<comment>` into a linked attachment. Covered now by: OnlineChapterHTMLTests.reviewsTakeNoCharacter (cached `<comment>` rewritten by `OnlineChapterHTML.prepared`, each drawn bubble has a ydreview link)
- nativeReviewBlocksKeepOnlineParagraphGeometry — deleted: legacy build + CTFramesetter geometry of `<div rs-native>` blocks. Covered now by: NOT COVERED: on the browser engine, every `<div rs-native>` leaf block gets the 2em indent, 段距 and a full line advance (OnlineChapterHTMLTests.paragraphs covers `<p>` only)
- providerBuilderRendersCachedHTMLImages — deleted: legacy build of a data-URI `<img>` into a run-delegate attachment. Covered now by: OnlineChapterHTMLTests.reviewPictures (data-URI pictures laid out in an online chapter), OnlineBrowserLayoutResourceAdapterTests.offlineCopyFirst / networkWithHeadersAndDecode (picture loading)
- chapterCommentCardSurvivesProviderPipeline — deleted: legacy build of an un-normalized cached `<img src="data:…;base64,…,{click config}">`. Covered now by: NOT COVERED: a cached body that skipped `ChapterFetcher` normalization and still has the Legado click-config suffix in a data-URI src, on the browser path. ChapterCommentCardRasterTests.cardRasterizesEndToEnd covers the card's rasterization only.
- providerImagesStayInsideContentColumn — deleted: legacy image draw width ≤ content column. Covered now by: YueduCoreText package tests (BrowserLayoutReplacedSizeCapTests / BrowserLayoutInlineImageFitTests) for images capped to the containing block
- idOnContentContainerKeepsParagraphIndents — deleted: legacy converter's `.anchorTarget` wrapper dropping indents under an id'd container. Covered now by: legacy-only. Browser indents are the user sheet's `p { text-indent }` (OnlineChapterHTMLTests.paragraphs); no browser test uses an id'd container.
- breakParagraphsInsideContainerBlockStayIndented, headingSiblingKeepsBreakParagraphPromotion, noticeParagraphKeepsBreakParagraphPromotion — ported (reduced; the first retitled "…become <p> paragraphs"): helper `bodyParagraphIndents` became `bodyParagraphs`. It returns the normalized HTML's `<p>` texts ending in 段。 (SwiftSoup), so each test checks `<br>` promotion into `<p>`; the indent check was dropped (browser: OnlineChapterHTMLTests.paragraphs).
- helpers FixedChapterContentProvider, ThrowingChapterContentProvider, settings, renderSettings — removed (only the legacy builds used them; all were file-private)
- MARK lines for the deleted sections removed; one renamed to "Review pictures in the normalized chapter"

### PaintedLineGeometryTests.swift — deleted whole file
Every test measured the legacy drawer's `CoreTextHorizontalLineDrawer.PaintedLine(s)` against chapters built by `OnlineProviderAttributedStringBuilder`. Both are gone. The browser engine places selection, highlights, taps and inline boxes on its own shaped `TextFragment.ctLine`, so the frame-vs-painted mismatch these tests guarded against does not exist there.
- rectsCoverDrawnGlyphs (arguments bubble, punctuation) — deleted: legacy painted-line char rects vs frame line. Covered now by: BrowserLayoutSelectionContractTests.selectionUsesPreciseCTLineGeometry, BrowserTextInteractionTests.precisePartialSelectionAndEmojiHitUseShapedOffsets (browser engine). NOT COVERED: the specific line a 段評 bubble's tail leaves short (Feedback #30) on the browser engine
- selectionStepCost — deleted: legacy painted-line selection timing. Covered now by: BrowserViewportHotPathTests.positionQueriesAndGeometryUpdatesAreMeasuredSeparately (browser geometry timing; not a selection-drag step at 120 Hz). NOT COVERED: a timed selection-drag step on the browser engine
- inlineImagePlacementCost — deleted: legacy inline image placement timing. Covered now by: legacy-only, nothing to cover (browser images are placed by the package's layout)
- inlineBoxFollowsDrawnGlyphs — deleted: an inline box in a justified legacy line. Covered now by: YueduCoreText package tests, InlineMarginTests (an inline box's fill follows its text across line edges). NOT COVERED: an inline box inside a justified line on the browser engine (I found no justified-line case)
- helpers milliseconds, worstMiss, inkSpan (×3), glyph, build, OneChapterProvider — removed with the file (all private)

### CommentBubbleLineEndTests.swift — deleted whole file
Every test built the chapter with `OnlineProviderAttributedStringBuilder` and measured the result with `CoreTextPaginator`, `CoreTextHorizontalLineDrawer`, `CoreTextChunkAttachmentExtractor` or `HTMLAttributedStringBuilder`'s word-joiner glue. All of these are gone. On the browser engine, a 段評 bubble is an added picture (`BrowserAddedPicture`), and the package keeps it on its character's line.
- bubbleNeverOpensALine — deleted: legacy bubble attachment never starts a line. Covered now by: YueduCoreText package tests, AddedContentTests.badgeEndsItsParagraph and KeptPictureTests (characterGoesDown, atomicUnitGoesDown, twoBadgesStayTogether, …)
- bubbleIsGluedOutsideItsLink — deleted: the legacy builder's U+2060 glue outside the review link. Covered now by: legacy-only. The browser engine keeps the badge with no glue character (AddedContentTests.sourceIsUntouched, KeptPictureTests.badgeTakesItsLinkAlong).
- lineBeforeBubbleKeepsItsSpacing — deleted: the line a bubble's tail leaves short is not spread (Feedback #30). Covered now by: YueduCoreText package tests, KeptPictureTests.shortLineIsNotSpread
- squeezedMarksKeepTheTailUp — deleted: the line's full-width marks give up blank to keep the tail and bubble (Feedback #62/#67). Covered now by: YueduCoreText package tests, KeptPictureTests.punctuationGivesWay / traditionalGivesWay
- bubbleLineKeepsTheLineHeight — deleted: a legacy bubble line keeps the baseline grid (paged and scroll chunk). Covered now by: NOT COVERED: on the browser engine, a line holding a 段評 bubble keeps the same line step as its neighbours (no test found in the app or package)
- bubbleSitsLevelWithItsLine — deleted: legacy bubble ink centred on its characters' ink across font sizes, line heights and bubble sizes (Feedback #87). Covered now by: BrowserChapterAdditionsTests.bubblePicture (the browser bubble picture leaves room under the bubble so it sits mid-line; picture size only). NOT COVERED: the drawn bubble's ink measured level with its characters on the browser engine
- helpers pagedBubbleOffset, scrollBubbleOffset, bubbleOffset, lines, stretchPerGap, inkRows, InkExtent, inkRightEdge, build, layout, the private `Array.nearest(to:)` extension, SingleChapterProvider — removed with the file (all private; the `nearest(to:)` in BrowserViewportHotPathTests belongs to `BrowserViewportIntervalIndex`)

### CommentBubblePerformanceTests.swift — trimmed
`NodeAttributedStringRenderer`, `ReaderDocumentTrace` and `RenderLeafMetrics` are gone; every timed test rendered through them. Two tests remain; both draw bubble pictures with the live `CommentBubbleSVGRecognizer`. I rewrote the suite doc comment to describe them. The file and suite names stay ("performance" no longer fits); I did not rename because a new file would be outside my list.
- commentMarkerCountsRemainDistinct, customColorTokensPreservePalettes — unchanged
- offOnMatrix — deleted: legacy renderer timing for OFF / source / builtin / custom bubbles over 120 paragraphs, plus prose and link checks. Covered now by: OnlineChapterHTMLTests.reviewsTakeNoCharacter (same chapter text with or without reviews, each bubble carries its ydreview link) and BrowserChapterAdditionsTests.injects (browser engine). NOT COVERED: timing of a 段評-heavy chapter per bubble mode on the browser engine
- realJianghuMatrix — deleted: the same matrix with a local `.qitheme` (skipped without the file). Covered now by: same as offOnMatrix; NOT COVERED: the same timing gap
- unrecognizedTextSizedImageKeepsPixels — deleted: legacy renderer keeping an unrecognized text-sized SVG's links and untrimmed pixels. Covered now by: OnlineChapterHTMLTests.reviewPictures (an unrecognized source bubble is drawn as it is, with its ydreview link, on the browser engine). NOT COVERED: the untrimmed-pixel check
- qidianShapedChapter — deleted: legacy-renderer replay of Crashlytics dde5251b (bridged `NSTextStorage` SVG path, alone and contended). Covered now by: SVGPathTokenizerTests.bridgedInput / bridgedSVGParsesNative (bridged path data tokenized and parsed into native strings, the root cause). NOT COVERED: the timed 150-bubble chapter replay with contention
- helpers paragraphCount, prose, jianghuPackPath, qidianParagraphCount, qidianRun, nextQidianRun, qidianNodes, qidianInput, qidianSVG, qidianPathData, runMatrix, nodes(mode:), href, verify, rasterImage, rasterSVG, renderSettings — removed (only deleted tests used them; all private)

### AILiveBookVerificationTests.swift — ported
- testProvisionedBookAtHalfProgress — ported: `TXTLazyAttributedStringBuilder(mappedTextFile:chapterIndexes:).localChapterText(at:)` → `TXTChapterTextSource(chapters: TXTBookChapters(mappedTextFile:chapterIndexes:)).localChapterText(at:applyingReplaceRules: true)` (same text: replace rules + 青空 markup plain text).
- helper verifyExistingBook (used by testCurrentPassageAtChapterBoundary / testCharacterMemoryAtHalfProgress) — ported the same way.

### AozoraEmphasisProbeTests.swift — trimmed
- legacyDrawsEachOnItsSide — deleted: legacy builder's ruby/decoration attributes + CoreTextPaginator/CoreTextPageView render. Covered now by: AozoraEmphasisProbeTests.browserAutoDrawsEachOnItsSide (browser engine, same constructs, both modes); YueduCoreText `TextEmphasisTests`, `TextDecorationTests`.
- suite doc comment: dropped the legacy half.

### AozoraPageCentringTests.swift — trimmed + ported
- theWriterMarksOnlyTheCentredChapter — ported: the legacy-builder half (`EPUBAttributedStringBuilder…centresSinglePage` + `firstDifference(…legacy: true)`) replaced by `AozoraEngineParityTests.expectPlannedText(in:chapters:spines:[centred]…)` (browser paged + scroll text equals planned text). The writer/`PublicationPageAlignment` assertions are unchanged. NOTE: depends on `AozoraEngineParityTests.expectPlannedText` (file owned by group A/A2; it is browser-only so it should stay).
- legacyCentresTheTitlePage — deleted: CoreTextPageEngine page ink centring. Covered now by: AozoraPageCentringTests.browserAutoCentresTheTitlePage (browser engine).
- `@Test(arguments: LegacyTextEmphasisDecorationTests.modes)` → local `nonisolated static let modes` (that file is deleted).
- suite doc comment: "both engines" → "the engine".

### AozoraScriptShiftProbeTests.swift — deleted whole file
- theConvertersScriptsShiftInLegacy — deleted: legacy builder's font size / baselineOffset for 上付き/下付き/返り点/送り仮名/割り注. Covered now by: YueduCoreText `ScriptShiftReferenceTests` (Engine/ScriptShiftReferenceTests.swift, vertical-align super/sub pinned against WebKit); AozoraEngineParityTests.parity reads the same 上付き/返り点 fixture text through the browser engine (text only, not shift geometry). The converter's markup for scripts: AozoraXHTMLWriterTests.
- raisedAndLoweredInkMovesAcrossTheLine — deleted (not in scan's `touched`; it reached legacy through `LegacyTextEmphasisDecorationTests.layout/render`): legacy paged/scroll ink shift. Covered now by: YueduCoreText `ScriptShiftReferenceTests`.

### LegacyTextEmphasisDecorationTests.swift — deleted whole file
All tests build with `EPUBAttributedStringBuilder` and paint with CoreTextPaginator/CoreTextPageView/CoreTextChunkDrawView (scan listed only 2; the other 4 reach legacy through the file's `build/layout/render` helpers).
- marksSitOnTheirSideOfEachCharacter — deleted: legacy paged/scroll emphasis marks. Covered now by: YueduCoreText `TextEmphasisTests` (linesGrowToHoldTheirMarks, columnsGrowToHoldTheirMarks, …); AozoraEmphasisProbeTests.browserAutoDrawsEachOnItsSide.
- marksLeaveTheTextAndRubiesAlone — deleted: legacy ruby-annotation attributes. Covered now by: YueduCoreText `TextEmphasisTests.marksLeaveTheSourceTextAlone`.
- linesSitOnTheirSide — deleted: legacy decoration line sides. Covered now by: YueduCoreText `TextDecorationTests.horizontalPlacementMatchesWebKit` / `verticalPlacementMatchesWebKit`; AozoraEmphasisProbeTests.browserAutoDrawsEachOnItsSide (underline sides, both modes).
- lineStyles — deleted: legacy double/dotted/dashed/wavy painting. Covered now by: YueduCoreText `TextDecorationTests.dashesDotsAndDoubleLines` (double/wavy also in AozoraEmphasisProbeTests.browserAutoDrawsEachOnItsSide).
- uncolouredMarksAndLinesFollowTheTheme — deleted: legacy `withUpdatedColors`. Covered now by: YueduCoreText `TextEmphasisTests.marksInTheTextColourFollowTheTheme`.
- decorationsPropagateAndNoneRemovesTheUAs — deleted: legacy builder's ReaderTextDecorationMark. Covered now by: YueduCoreText `TextDecorationTests.propagation` / `userAgentDecorations`.
- helpers css/entries/build/layout/render/Pixels/modes — removed with the file; their only other users were AozoraScriptShiftProbeTests (deleted) and AozoraPageCentringTests (now uses its own `modes`).

### AozoraRubyProbeTests.swift — trimmed
- legacySetsEachReadingOnItsSide — deleted: legacy builder's CTRubyAnnotation per side + CoreTextPaginator/CoreTextPageView render. Covered now by: AozoraRubyProbeTests.browserAutoSetsEachReadingOnItsSide (browser engine, same constructs, both modes).
- suite/constructs doc comments: dropped the legacy wording.

### AozoraStylesheetGeometryTests.swift — trimmed
- legacyPlacesEveryConstruct — deleted: legacy builder's paragraph styles/fonts for 字下げ/地付き/字詰め/見出し/罫囲み/傍点/斜体. Covered now by: AozoraStylesheetGeometryTests.browserAutoPlacesEveryConstruct (browser engine, same constructs, both modes).
- helper location(of:in:) — removed (only the deleted test used it).
- helper lineLengths(of:in:mode:) — removed (only the deleted test used it; it called `CoreTextPaginator.frameAttributes`).
- suite doc comment: "both engines and" dropped.

### AozoraTXTTests.swift — ported (one test deleted)
The file's `build` helper ran the legacy TXT builders (`TXTLazyAttributedStringBuilder` / `NodeAttributedStringBuilder`) and `expectRuby` read `HTMLAttributedStringBuilder.rubyAnnotationAttribute`, so 9 of 11 tests reached legacy (the scan listed 3). The behaviour (青空文庫 ruby/notes in TXT) is live: the reader now reads a TXT chapter through `TXTChapterHTML.paragraphs(of:)` (same `paragraphsForChapterContent` → `AozoraMarkupParser` flow the legacy builder used).
- helper build(_:mapped:mode:) — replaced by `readText(_:mapped:)` / `readText(_:at:)`: chapter text from `TXTBookChapters` (whole-text init or mapped-file init) → `TXTChapterHTML.paragraphs` → text (each paragraph + "\n", as before) and the `.ruby` nodes' (base, reading).
- helper expectRuby — now checks the `.ruby` node list for (base, reading) instead of the CTRubyAnnotation attribute.
- rubyInBothTXTBuilders — ported and renamed `rubyInBothTXTChapterSources(mapped:)`: the two sources are now TXTBookChapters' whole-text and mapped-file inits (the Node builder path no longer exists).
- explicitNonKanjiBase, implicitRangeAndUTF16, stripsAllEditorialNotes, literalBracketsRemain, chineseBookTitlesRemain, halfwidthKanaReading — ported (helper swap only; same assertions).
- rubyAcrossSampleBoundary — ported: `TXTBookChapters(mappedTextFile:chapterIndexes:)` chapter at the 512 KB boundary → `readText(_:at:)`.
- storedV6LocationsMigrateOnce — ported: the old/new rendered strings now come from `LegacyTXTText.unsizedString(_:of:parsesAozoraMarkup:settings:rules:)` (false for the v6 index, true after migration), the same strings `TXTReaderIndexMigrationService` reads legacy places by. Migration/journal assertions unchanged.
- markupLocationMigration — unchanged (no legacy).
- annotationLineHeight — deleted: legacy paragraph style `maximumLineHeight == 0` for ruby paragraphs. Covered now by: YueduCoreText `BrowserLayoutRubyLayoutTests` / `RubyPositionReferenceTests` (ruby room on the browser engine).

### BookSourceHealthCheckerPerformanceTests.swift — ported
### BookSourceManagementScaleTests.swift — ported
### BookSourceSessionMemoryTests.swift — ported
The only deleted name in these is `MemoryFootprint` (a test-only `phys_footprint` reader that lived in `Modules/Core/ReaderCore/CoreText/MemoryFootprint.swift` and went with the legacy files). The tests are about book sources, not layout.
- Each file now declares a file-scope `private enum MemoryFootprint` with the same body (`git show HEAD:…/MemoryFootprint.swift`), plus `import Darwin`; call sites untouched. Three copies because I may not add a shared test helper file.
- BookSourceHealthCheckerPerformanceTests.realCorpusThroughput — ported (helper only).
- BookSourceManagementScaleTests.saveAndLoad, validateLargeLibrary, validatePassingLibrary, and the internal `FootprintSampler` (also used by BookSourceHealthCheckerPerformanceTests) — ported (helper only).
- BookSourceSessionMemoryTests.evictedSessionsReleaseFootprint — ported (helper only).

### BrowserLayoutReportedTitlePageTests.swift — ported
- autoAcceptsAuthoredTitlePage — ported: removed the side-by-side legacy render (`EPUBAttributedStringBuilder` + `CoreTextPageEngine` → `legacy.png`, no assertions on it). The browser choice/layout/K1 width assertions and the report are unchanged. Uses `BrowserLayoutRedChamberRegressionTests` fixture helpers (file not in any group; untouched).

### BrowserReaderParityTests.swift — ported
- readerLineHeightInheritsAndAuthorDeclarationWins — ported: the body element now comes from `SwiftSoup.parse(...).body()` (as `ComputedStyleTreeTests` in BrowserLayoutEngineTests.swift does) instead of the deleted `HTMLBuilderDOMParser`; added `import SwiftSoup`. The ComputedStyleTreeBuilder line-height assertions are unchanged.

### CalibreProgressTests.swift — trimmed + ported
- preparedVerticalTextKeepsDOMPrecision — deleted: legacy `CoreTextPaginator.preparedAttributedString` (vertical leading-space spacers changed the string) mapped back to DOM offsets. Covered now by: legacy-only, nothing to cover — the browser engine does not change vertical text (CalibreCFIMapper.normalize comment), so rendered == DOM text, which CalibreCFIMapperTests.textOffsetUsesServerDOM / inlineAndCommentTail cover.
- verticalSnapshotRetry — ported: renders nothing now; `renderedText` is the source string itself (what the engine's text holds for a vertical chapter), `isVertical: true` kept. The persisted-retry and CFI assertions are unchanged.

### ChapterTitleDesignRendererTests.swift — trimmed
- attributedMarker — deleted: legacy `ChapterTitleAttributedBuilder.compileDesignBlock` marker (paragraph style reserving the canvas, transparent text, plan attribute). Covered now by: OnlineBrowserLayoutResourceAdapterTests.titleDesign ("進階樣式 design: drawn in a picture the title starts with, the title's text kept and taking no room") and titleDesignFollowsThemeAndWritingMode (browser engine, `ChapterTitleArtImage.plan`).

### ChapterTitleFontTests.swift — trimmed + ported
- txtChapterTitleUsesPickedFont — ported to the browser engine: `TXTChapterHTML.title` + `TXTChapterHTML.html(paragraphs:)` laid out by `BrowserLayoutPageEngine` over `MockBrowserLayoutResource` with `preparesChapterText = true` (as the TXT adapter does), stylesheet `TXTChapterHTML.stylesheet`; asserts the title fragment's font family is the picked one and the body's is not.
- onlineHTMLChapterTitleUsesPickedFont — ported the same way via `OnlineChapterHTML.prepared(.html(...))` (pattern of OnlineChapterEngineTests.layout); keeps the "title once" assertion on `layout.sourceText`.
- onlinePlainTextChapterTitleUsesPickedFont — ported the same way via `OnlineChapterHTML.prepared(.plainText(...))`.
  Port notes: the picked font is now the system `HiraMinProN-W3` (family "Hiragino Mincho ProN"), as ReaderChapterTitleEngineTests.aPickedTitleFontSetsTheTitleAndNothingElse uses, instead of the imported Ahem (no Han glyphs; the legacy test read the CJK stand-in's `askedFont`, which has no browser-engine equivalent). `titleStyle` now also sets `weight = .regular` (only the ported tests use it). The Ahem import stays for the two resolver tests. Depends on `MockBrowserLayoutResource` (BrowserLayoutPageEngineTests.swift, group A/A2) and `BrowserLayoutTestSupport.allTextFragments`.
- epubHeadingAdoptsExplicitTitleFont — deleted: legacy `NodeAttributedStringRenderer` heading font. Covered now by: ReaderChapterTitleEngineTests.aPickedTitleFontSetsTheTitleAndNothingElse (browser engine; note the picked font now applies to an EPUB h1 only while 套用書本間距 is off, decided 2026-12-19).
- epubHeadingKeepsPublisherFaceByDefault — deleted: legacy renderer with 跟隨閱讀字體 on. Covered now by: ReaderChapterTitleEngineTests.aPickedTitleFontSetsTheTitleAndNothingElse (book spacing on → not the picked family) and theSheetSaysOnlyWhatTheSettingsAsk (no `font-family` without a picked font).
- helper font(for:in:) (legacy `askedFont`) — replaced by `font(of:in:)` over browser text fragments.
- helper StubChapterProvider — removed (only the legacy online builder tests used it).
- suite doc comment: points the EPUB h1 path at ReaderChapterTitleEngineTests.

### ChapterTitleRenderableLayoutTests.swift — trimmed
- paginatorExtraction — deleted: `CoreTextPaginator.extractChapterTitleRenderablesForTesting` (legacy paged title plan extraction). Covered now by: OnlineBrowserLayoutResourceAdapterTests.titleDesign (browser engine: one `ChapterTitleArtImage` picture carrying the plan, the title's text kept and drawing nothing).
- scrollExtraction — deleted: `CoreTextChunkSlicer.extractBlockRenderables` (legacy scroll chunk title plan). Covered now by: OnlineBrowserLayoutResourceAdapterTests.titleDesign / titleDesignFollowsThemeAndWritingMode (paged browser layout); NOT COVERED: a design title in a browser *scroll* tile specifically (no scroll-tile test for `ChapterTitleArtImage` found).
- helper makeAttributedTitleWithRenderPlan — removed (only the two deleted tests used it; it set `ChapterTitleAttributedBuilder.designRenderPlanAttribute`).
- verticalRect — unchanged (`ChapterTitleCanvasGeometry` is live).

### ChapterTitleTemplateBridgeTests.swift — ported
- builtinPresetRendersSomething — ported: instead of `ChapterTitleAttributedBuilder.append` producing a non-empty string, the preset's settings go through `ChapterTitleArt.drawn(forTitle:settings:)` (what the TXT/online text stage calls), which must give `.template`, and `OnlineChapterHTML.titleHTML(_:art:)` must contain the title's name. Marked `@MainActor` (`drawn` is MainActor).
- suite doc comment: `ChapterTitleAttributedBuilder` → `ChapterTitleArt.resolve`.

### ChapterWritingModeEngineTests.swift — trimmed
- legacyEngine — deleted: `CoreTextPageEngine` + `EPUBAttributedStringBuilder` per-chapter writing modes. Covered now by: ChapterWritingModeEngineTests.browserAuto (browser engine, same book and spines) and steppingIntoTheTOC.
- suite doc comment: "in both engines" dropped.

### ChunkCharacterOffsetTests.swift — deleted whole file
Every test slices with `CoreTextChunkSlicer` and asks `CoreTextChunk.topOffset(forCharacterIndex:)` (the scan listed one; the other four reach legacy through the file's `slicedChunks` helper).
- offsetGrowsWithCharacterIndex — deleted: legacy chunk top offset. Covered now by: BrowserScrollDocumentTests.documentYAndCharOffsetRoundTrip (browser scroll document, char offset ↔ y).
- lateCharacterResolvesBelowTop — deleted: same. Covered now by: ContinuousScrollRestoreTests.shortLineProgressSurvivesDiskSaveAndColdReopen (browser, line-accurate restore) / BrowserScrollDocumentTests.documentYAndCharOffsetRoundTrip.
- outOfRangeIndexesReturnNil — deleted: legacy chunk range guard. Covered now by: legacy-only, nothing to cover (browser scroll chapters are one document per chapter, no per-chunk range).
- laterChunkUsesItsOwnRange — deleted: legacy chunk-relative indexing. Covered now by: legacy-only, nothing to cover (same reason).
- verticalWritingReturnsNil — deleted: legacy vertical chunk declines. Covered now by: legacy-only, nothing to cover.
- helper slicedChunks — removed with the file.

### CommentBubbleRenderThreadTests.swift — trimmed
- chapterBubblesDrawOffMain — deleted: legacy `NodeAttributedStringRenderer.render` (+ `ReaderDocumentTrace`/`RenderLeafMetrics`, both gone) drew 150 bubbles off the main thread. Covered now by: NOT COVERED: keeping a chapter's 段評 bubbles off the main thread is a live user-facing property and no browser test checks it. Note: `BrowserAddedPicture.image(settings:renderWidth:load:)` is `@MainActor`, so on the browser engine the bubbles may well be drawn on the main thread — worth a look, not decided here.
- samplerSeesMainThreadBubble — unchanged (live: `CommentBubbleSVGRecognizer.draw` + `MainThreadActivity`).
- helpers chapter(run:), renderSettings, paragraphCount, prose — removed (only the deleted test used them); bubbleSVG kept (sampler test uses it).
- suite doc comment rewritten to what the remaining test checks.

### CommentBubbleSVGRecognizerTests.swift — ported

### CoreTextAppearanceOffMainTests.swift — deleted whole file
All three tests build a `CoreTextPageEngine` (helper `makeEngine`, outsideLines 55/57) or call `CoreTextPaginator`/`ChapterLayout.withUpdatedAppearance`/`CoreTextChapterFramesetter` directly (Crashlytics 27c07ad8 regression in the legacy appearance step).
- preloadingAWholeBookChapterDoesNotFrameItsPagesOnTheMainThread — deleted: legacy preload appearance step. Covered now by: BrowserLayoutPageEngineTests.largeChapterLayoutDoesNotBlockMainThread (browser engine, main-thread watchdog on a large chapter).
- themeChangeRestylesALongChapterOffTheMainThread — deleted: legacy `applyThemeChange` restyling `ChapterLayout`s. Covered now by: BrowserLayoutPageEngineTests.themeChangeKeepsBrowserPages (browser theme change keeps pages); NOT COVERED: main-thread CPU budget of a browser theme change on a 300k-character chapter.
- appearanceCostBreakdown — deleted: legacy-only measurement (framesetter + page frames), nothing to cover.
- helpers makeEngine, wholeBookChapter — removed with the file (grep: no other file uses them).

### CoreTextCFIProgressTests.swift — trimmed
- coreTextEPUBStartIgnoresLegacyCFIProgressAfterLayoutChanges — deleted: legacy `CoreTextPaginator` + `CoreTextPageEngine` (with an `AttributedStringBuilding` stub) starting at page 0 despite a stale `EPUBProgressStore` CFI record. Covered now by: legacy-only, nothing to cover (no engine reads `EPUBProgressStore` any more: grep of Modules/Targets finds only its declaration).
- partialCFIRoundTripsStableReadingPosition — unchanged (live `EPUBPartialCFI`/`ReaderLocator`).
- helpers StaticChapterBuilder, attributed(text:fontSize:), renderSettings(fontSize:) — removed (only the deleted test used them); longChapterText kept.

### CoreTextChunkSlicerImageLineTests.swift — deleted whole file
Every test slices with `CoreTextChunkSlicer` (three via the `chunks(epub:spine:settings:)` helper on `EPUBAttributedStringBuilder`, outsideLines 41–93); the suite doc says "Legacy scroll slicing".
- glossaryCoverChunkDraws — deleted: legacy chunk must lay out the cover image. Covered now by: NOT COVERED: no browser scroll test checks that an image-only part of a chapter reaches a tile (nearest: BrowserScrollDocumentTests.adjacentTilesCoverTheDocumentWithoutLoss, which checks text items only); the two real-book EPUBs under the local test-book folder are used by no browser test I found.
- theDealLastImageChunkDraws — deleted: same; same coverage note.
- appDefaultsChunksDraw — deleted: same; same coverage note.
- verticalPinnedImageColumnDrawsAndCompacts — deleted: legacy vertical chunk compaction with a pinned run-delegate image line. Covered now by: legacy-only, nothing to cover.
- helpers settings, chunks, assertEveryChunkDraws, diagnose, verticalImageParagraph — removed with the file (grep: no other file uses the suite).

### CoreTextLongChapterPaginationTests.swift — deleted whole file
All three tests measure the legacy engine (Crashlytics 7d6c4b95): two call `CoreTextPaginator`/`CoreTextChunkSlicer` directly and `longChapterPaginationIsLinear` reaches `CoreTextPaginator` through the `layout(characterCount:)` helper (outsideLines 99/106). The chapter fixture goes through `EPUBTestFixtures.renderIR` (legacy attributed-string pipeline).
- longChapterPaginationIsLinear — deleted: legacy pagination linearity. Covered now by: NOT COVERED: no linear-time check on browser-engine pagination of one long chapter found (BrowserLayoutPageEngineTests.largeChapterLayoutDoesNotBlockMainThread checks main-thread blocking only).
- cancelledPaginationStopsAndIsNotCached — deleted: legacy paginator cancellation. Covered now by: YueduCoreText package tests (BrowserPageLayoutOwnerTests.cancelledOwnerThrowsCancelled / cancelledLayoutStopsPartWayOnlyWhenTheCallerOptsIn: a cancelled layout stops); "a partial result is not cached" is NOT COVERED as such (nearest: BrowserLayoutPageEngineTests.cancellingPendingWorkKeepsAFinishedChapter, which checks the opposite case: a finished chapter survives a cancel).
- longChapterSliceBookkeepingStaysSmall — deleted: legacy chunk slicer metrics. Covered now by: legacy-only, nothing to cover.
- helpers layout(characterCount:), chapter(characterCount:) — removed with the file.

### CoreTextRubyRedrawTests.swift — deleted whole file
Every test paginates with `CoreTextPaginator` and draws with `CoreTextPageEngine.renderImage` through the `paginate`/`render` helpers (outsideLines 118–215), or reads `HTMLAttributedStringBuilder.rubyAnnotationAttribute`. The defect is in Core Text's `CTRubyAnnotation` redraw; the YueduCoreText package sources do not use `CTRubyAnnotation` (grep of Sources: no hit), it lays ruby out as its own text fragments.
- horizontalRubyPageRedrawsIdentically — deleted: legacy frame redraw. Covered now by: legacy-only, nothing to cover (the browser engine draws no `CTRubyAnnotation`).
- stressRubyChapterRedrawsIdentically — deleted: same.
- rebuiltRubyLineMatchesFrameLineFirstDraw — deleted: legacy drawer's rebuilt-line workaround. Covered now by: legacy-only, nothing to cover.
- verticalRubyPageRedrawsIdentically — deleted: same.
- helpers paginate, render, draw, stressChapterText, chapterText, Alignment — removed with the file (grep: no other file uses them).

### EPUBAuthoredFontCascadeTests.swift — ported
- missingGlyphUsesNextCSSFamilyInLegacyPagedAndScrollAfterRestoringDefault — ported and renamed `missingGlyphUsesNextCSSFamilyInPagedAndScrollAfterRestoringDefault`: dropped the legacy `EPUBAttributedStringBuilder.buildChapter` output from the compared strings; the browser paged layout and browser scroll tile are still checked for each font setting (nil → Georgia → nil).
- repeatedFallbackPreparationPreservesAuthoredOrder — unchanged (live `ReaderFontCascade`).

### EPUBPageBarsLifecycleTests.swift — ported
- imageOnlyEPUBPagesPaintBothConfiguredBars — ported: instead of a `CoreTextPaginator` image page drawn by `CoreTextPageView.renderPage`, it opens an EPUB whose only chapter is a full-width JPEG (`proseSmoke` + `cover.jpg` manifest item), loads it through `EPUBPageRenderer` on the browser engine, and compares `renderSnapshot(forPage: 0)` with and without the bars provider in the header band and the footer band; both must differ.
- firstTranslatedChapterSnapshotKeepsPreboundBars, bindingBeforeAsyncEPUBOpenReachesCreatedEngine, replacementAndPreferenceChangesKeepOneProvider — unchanged (browser engine already). Note: `loadText` uses `loadTXTBook`, a test-side extension in ScrollTestSupport.swift (not my file).

### EPUBPronunciationTests.swift — ported
- renderableNodeCarriesSSMLIPAAttribute — ported and renamed `chapterCarriesSSMLIPAHint`: instead of reading `HTMLAttributedStringBuilder.ipaPronunciationAttribute` from the legacy `EPUBAttributedStringBuilder` output, the Georgia EPUB is loaded through `EPUBPageRenderer` (browser engine) and `engine.chapterPronunciationHints(forSpine: 1)` must contain the `ssml:ph` IPA hint on "30°" of `engine.chapterText(forSpine: 1)` — the pair 聽書 reads (`ReaderView+SourceChange`). Added `import Combine` for `$isCoreTextReady.values`.
- annotatorPrefersSSMLOverLexiconAndAppliesRemainingLexiconMatches — ported: attribute key `HTMLAttributedStringBuilder.ipaPronunciationAttribute` → `BrowserTextAttributes.ipaPronunciation` (YueduCoreText; what `AuthoredPronunciation.hints(in:)` reads). Assertions unchanged.
- parsesPLSLexiconEntries, chunkerProjectsChapterHintsIntoChunkLocalRanges, systemUtteranceUsesIPAAttributedString — unchanged.

---

### LottieRingTemplateTests.swift — ported
- survivesTitleWithoutNumber — ported: compiles the imported design with `ChapterTitleDesignRenderer.compile(title: "小小灵娥", …)` (what `ChapterTitleArt.plan` uses for the browser engine) instead of `ChapterTitleAttributedBuilder.append`, keeps the "both slots, one empty" expectations and paints the plan through the file's `rasterize` (the empty slot must draw without crashing).

### MOBIEngineParityTests.swift — trimmed
- legacy — deleted: the legacy `EPUBAttributedStringBuilder` paragraph styles/fonts for MOBI 6 markup. Covered now by: MOBIEngineParityTests.browserAuto (browser engine, same assertions on laid-out fragments).

### MathMLBaselineTests.swift — trimmed
- linearAlgebraFixtureMathRunMetricsMatchDrawHeight — deleted: legacy builder's `ImageRunInfo` for an inline MathML run (reserved ascent+descent == drawHeight, small descent). Covered now by: MathMLBaselineTests.inlineIdentifierBaselineTracksInkBottom (the `MathMLImageRenderer` metrics the browser math embed uses: ascent+descent == bitmap height, baseline at ink bottom) and BrowserExternalEmbedTests (formula laid out by the browser engine). NOT COVERED: an inline formula's line-box ascent/descent inside a browser-engine page.

### ModuleScriptAndCommentsTests.swift — trimmed, ported
- splice — deleted: `ReaderTranslationLayout.splice` (the legacy attributed-string display↔source map for added comments and translations). Covered now by: BrowserChapterAdditionsTests.sourceTextIsUntouched (comments add no source character on the browser engine), BrowserLayoutPageEngineTests.translationLaysOutOnTheBrowserEngine. NOT COVERED: a position inside a translation staying the same place once comments arrive (translation + comments together on the browser engine).
- decorator — ported: the decorator half (asked once, placements, target) is unchanged; the legacy tail (`ReaderCommentPieces.decorations`, `HTMLAttributedStringBuilder.internalLinkAttribute`, `ReaderCommentPieces.hasSourceComments`) is replaced by `BrowserChapterAdditions.inject` on equivalent HTML (bubble picture named for the count, `href` = the placement's href, after the paragraph's text) and `BrowserChapterAdditions.hasSourceComments`.

### OnlineBrowserLayoutResourceAdapterTests.swift — ported
- mediaRequests — ported: dropped the one `ReaderWebEmbed.isEmbeddablePage` expectation (member gone); the header/Referer/host expectations stay.

### OnlineChapterImageCacheTests.swift — ported
- readerPrefersTheDownloadedCopy — ported: reads the picture through `OnlineBrowserLayoutResourceAdapter(imageCacheDirectory: roots.textImagesDirectory(bookId:), imageSession:).loadImage` instead of building the chapter with `OnlineProviderAttributedStringBuilder`; still asserts a picture and zero requests.
- cacheMissFallsThroughToTheFetch — ported: same swap; still asserts exactly one request.
- helper renderSettings — removed (only the two legacy builder calls used it).

### OnlineChapterImageHeaderTests.swift — ported
- builderCarriesSourceHeadersToImageDownload — ported: prepares the chapter with `OnlineBrowserLayoutResourceAdapter.chapterHTML` and loads its pictures with `prefetchImages` (what the browser engine calls) instead of `OnlineProviderAttributedStringBuilder.buildChapter`; asserts the source UA, no rejection, and both pictures loaded (was: U+FFFC in the attributed string). Test title now says "through the online chapter's pictures".
- helper renderSettings — removed (only that test used it).

### OnlineInlineVideoTests.swift — ported
The file's `build` helper ran chapters through `OnlineProviderAttributedStringBuilder` and read `HTMLAttributedStringBuilder.mediaAttachmentAttribute`/`webEmbedAttribute`; it is replaced by `media(_:)`, which runs the same fetcher sanitizer, then `OnlineBrowserLayoutResourceAdapter` + `BrowserLayoutPageEngine` and returns `testLayout(for: 0).mediaAttachments` (resolved by the adapter); a frame's live page is read through `InlineLiveContent(media:)`, as a tapped browser card starts it.
- eggVideoEndToEnd — ported: same URL/Referer/UA/poster expectations on the browser engine's resolved video attachment.
- iframeVideoFileIsVideo — ported (untouched by the scan, but used the legacy `build` helper): the video's decoded src instead of the raw src.
- iframePageIsWebEmbed — ported: src and Referer are now read from the card's encoded src (`OnlineImageRequestOptions.decode`), title and host as before. Dropped: `aspectRatio` from width/height (a browser card's size comes from layout; package EmbeddedContentTests.aFrameIsABorderedBox covers frame sizing) and the `CoreTextPaginator` hand-off of the embed to the drawn card (legacy-only; BrowserMediaPronunciationParityTests.tappedCardsGoLiveOverTheirCards covers a browser card going live).
- sourceBuiltPageIsWebEmbed — ported (helper user): inline page/baseURL/host/title as before; dropped the `aspectRatio` check, as above.
- trackingIframeIsNotACard — ported (helper user): no web card on the browser engine.
- relativeIframeStaysAsItWas — ported (helper user): no web card, no video.
- helpers videoAttachment, build, webEmbed(in: NSAttributedString) — replaced by media/video/webEmbed(in: [EPUBMediaAttachment]).

### ParagraphReviewMarkerTests.swift — trimmed
- rendersBadgeAttachment (suite `ParagraphReviewRenderingTests`) — deleted: `HTMLAttributedStringBuilder` turning a 段評 marker into a CTRunDelegate attachment with a `ydreview://` internal link. Covered now by: OnlineBrowserLayoutResourceAdapterTests "a 段評 is drawn at the reading size…" (browser engine: the bubble is added content with a `ydreview://` link target).
- helper ParagraphReviewRenderingTests.renderSettings and the whole `ParagraphReviewRenderingTests` suite — removed (it held only that test). The other suites in the file are untouched.

### ReaderArchitectureBenchmarkTests.swift — trimmed
- readerStageLatency — deleted: legacy document store + `CoreTextPaginator` first-page/full-pagination timings. Covered now by: legacy-only, nothing to cover (no browser-engine stage benchmark in the test target; SourcePerfTrace spans in the engine remain).
- helper BenchmarkChapterProvider — removed (only that test used it). `sourceSessionLatency` stays; it still uses `CoreTextPerformanceFixtures` (CoreTextPerformanceFixtures.swift, in no group list, no deleted names).

### ReaderBoldCJKFontSizeTests.swift — trimmed
- boldKeepsCJKAtTheReaderFontSize — deleted: `NodeAttributedStringRenderer` shaping CJK/Latin at the reader size under 粗體. Covered now by: BrowserReaderTypographyTests.boldLatinPrimaryKeepsCJKFallbackAtReaderSize and embeddedResolverStillReceivesReaderBoldAndConcreteCascadeSizes (browser engine); ReaderBoldCJKFontSizeTests.cascadeFallbackKeepsRequestedSize (kept; `ReaderFontCascade` now lives in the package).
- helpers sample, settings(isBold:fontSize:), shapedSize — removed (only the deleted test used them).

### ReaderBookSearchTests.swift — trimmed, ported
- searchHitIgnoresNarrationHighlightSetting — deleted: `CoreTextChunkCollectionCell.applyPlaybackHighlight` washing a search hit with 朗讀高亮 off and not washing narration. NOT COVERED, and the behaviour is gone: 朗讀高亮's switch (`ttsHighlightEnabled`), colour (`ttsHighlightColorHex`) and 底色框 settings (`ttsHighlightBox*`) are read in W only by `TTSPanelView` (its controls) and `GlobalSettings`; at HEAD they were read only in the deleted `CoreTextPageView.swift` (~2444, 2513, 2521–2528) and `CoreTextChunkCell.swift` (~540). The browser page wash is a fixed colour (`BrowserLayoutPageView.swift` ~243, `systemYellow` at 0.28) and `setPlaybackHighlight` / `BrowserScrollTileCell.applyPlaybackHighlight` have no setting gate, so narration and search hits are washed alike and the switch, colour and box settings do nothing. This was already true for EPUB on the browser engine; with the legacy engine gone it is true for every format. See "needs a decision".
- searchesALongTXT — ported: reads chapters through `TXTChapterTextSource(chapters: TXTBookChapters(text:chapterIndexes:))` (what the reader hands 全書搜尋 now) instead of `TXTLazyAttributedStringBuilder.localChapterText`; test title/comment say "chapter text source".

### ReaderBookSpacingEngineTests.swift — trimmed
- theLegacyEngineTakesTheReadersIndentToo — deleted: `NodeAttributedStringRenderer.withoutBookSpacing` on the legacy node tree. Covered now by: ReaderBookSpacingEngineTests.offPutsTheReadersSpacingOverTheBooks and theReadersSheetIsOnlyThereWhenTheSwitchIsOff (browser engine: reader's 行距 and indent via `ReaderBookSpacingStyleSheet`).

### ReaderDialogueBubbleMarkerTests.swift — trimmed, ported
Every test went through the file's `apply`/`mark` helpers (`ReaderDialogueBubbleMarker`, gone). Side assignment is live in `ReaderDialogueBubblePlanner`, which the legacy marker only wrapped and which `ReaderDialogueBubbleSegmenter` (browser engine) plans from. The helpers are replaced by `plan(_:_:)`, which walks the paragraphs the way the old marker and the segmenter do (`DialogueHighlighter.dialogueRanges`, `.byParagraphs`, `planner.plan`) and returns each paragraph's runs (text, side, speaker), nil for a paragraph with no speech.
- marksWholeParagraphSpeech — ported: paragraph 1 is one right bubble; 0 and 2 have no plan.
- splitsEmbeddedSpeech — ported: the runs are 他說 / 「好」 / ，然後轉身走了。 with sides nil/right/nil (was: the legacy string with inserted breaks).
- alternatesWithinAParagraph — ported: sides right/nil/left/nil.
- keepsAlternatingAcrossNarration — ported.
- alternatesSides — ported.
- honorsFixedSide — ported.
- honorsMergeSetting — ported: merged = one right run of the whole text; unmerged = 「甲。」 / ， / 「乙。」 right/nil/left.
- keepsSplitQuotationTogether — ported: sides and speakers from the plan (`Segment.speaker`, was `mark.metrics.name`).
- themeRecolorPreservesBubbleColorPolicy — deleted: `TXTLazyAttributedStringBuilder` + `CoreTextPaginator.scrollAppearanceRecolor`/`withUpdatedColors` keeping bubble text colours and hidden quotes through theme changes. NOT COVERED: bubble text and fill colours through a theme change on the browser engine (ReaderDialogueBubbleEngineTests.aBubblesOwnFontSizeAndColourReachItsText checks a bubble's own colour in one theme only; no theme-change test with bubbles found).
- txtBuilderPreservesDialogueAndNarration — deleted: legacy TXT builder marking dialogue. Covered now by: ReaderDialogueBubbleEngineTests.speechBecomesBubblesAndTheTextStaysAsWritten (browser engine; TXT chapters go through the same segmenter via `TXTChapterHTML`).
- splitsMultipleParagraphs — deleted: legacy inserted paragraph breaks into the string. Legacy-only, nothing to cover (the browser engine never edits the text; ReaderDialogueBubbleEngineTests.speechBecomesBubblesAndTheTextStaysAsWritten checks the text is unchanged).
- reservesPaddingInIndents — deleted: legacy paragraph indents reserving the bubble's padding. Covered now by: ReaderDialogueBubbleEngineTests.speechBecomesBubblesAndTheTextStaysAsWritten (bubble box position/width on the browser engine).
- collapsesQuotesWithoutEditingText — deleted: legacy font collapse of quote marks. Covered now by: ReaderDialogueBubbleEngineTests.quoteMarksAreHiddenNotRemoved.
- respectsDisabledStyle — deleted: legacy marker's `isEnabled` gate (the planner never reads it; the gate is `ReaderDialogueBubbleSegmenter.segmenter`). Covered now by: ReaderDialogueBubbleEngineTests.speechBecomesBubblesAndTheTextStaysAsWritten (style off → no bubbles).
- helpers columnWidth, fontSize, checkColors, apply, make, mark — removed (replaced by `Piece`, `plan`, `sides`).

### ReaderDialogueBubblePaintingTests.swift — deleted whole file
Every test marked text with `ReaderDialogueBubbleMarker` and drew it with `CoreTextHorizontalLineDrawer` (both gone).
- nightThemeRetainsBubbleText — deleted: legacy recolor + line drawer keeping bubble fill and text visible through theme changes. NOT COVERED: bubble fill/text pixels after a theme change on the browser engine (ReaderDialogueBubbleEngineTests paints in one theme only).
- paintsOnAssignedSide — deleted: legacy drawer painting on the assigned side. Covered now by: ReaderDialogueBubbleEngineTests.speechBecomesBubblesAndTheTextStaysAsWritten (right/left box positions) and theReadersDrawerPaintsTheBubble (pixels).
- keepsBubbleInsideColumn — deleted. Covered now by: ReaderDialogueBubbleEngineTests.speechBecomesBubblesAndTheTextStaysAsWritten (side inset and width < 70% of the paragraph).
- paintsNothingWhenDisabled — deleted. Covered now by: ReaderDialogueBubbleEngineTests.speechBecomesBubblesAndTheTextStaysAsWritten (style off → no bubble fills).

### ReaderDialogueSpeakerTests.swift — ported
- pinsSpeakerToSide — ported: plans the three paragraphs with `ReaderDialogueBubblePlanner` (same walk as the segmenter) and keys sides by each bubble run's text, instead of `ReaderDialogueBubbleMarker.apply` + attribute enumeration.

### ReaderEngineContractTests.swift — ported
- pagedEnginesExposeExplicitCapabilityContracts — ported: asserts `BrowserLayoutPageEngine` (with `FixedLayoutPageEngine`) instead of the deleted `CoreTextPageEngine` and `TXTPageEngine`.

### ReaderIndentAlignmentSettingsTests.swift — trimmed, ported
The file's `txtBodyParagraphStyle` helper (outside line 132, `TXTLazyAttributedStringBuilder`) fed two TXT tests besides the touched one.
- aTXTParagraphIsIndentedByTheSetting — ported (helper user): lays the TXT chapter out with `TXTBrowserLayoutResourceAdapter` + `BrowserLayoutPageEngine` and measures the second paragraph's line starts (first line − later lines == 20pt × em, later lines flush), instead of reading the legacy `NSParagraphStyle`. The paragraph is now 4× longer so it wraps. Dropped: the `.justified` alignment check (see the next test).
- aTXTParagraphIsRaggedWhenAskedTo — ported (helper user): checks that 對齊 reaches the engine as `BrowserLayoutConfigInputs(...).makeConfiguration().defaultTextAlignment` (`.justified` by default, `.natural` for `.start`), the default every paragraph without its own `text-align` takes, TXT's included. Geometry of justified vs ragged lines is BrowserLayoutJustificationTests' job.
- theNodeRendererFollowsTheSettingOnlyWhereTheContentSaysNothing — deleted: `NodeAttributedStringBuilder` paragraph style (alignment/indent) for `UnifiedChapter` formats. Covered now by: ReaderIndentAlignmentSettingsTests.aTXTParagraphIsRaggedWhenAskedTo (setting → engine default alignment), BrowserLayoutJustificationTests.explicitAlignmentAndInheritedAlignmentOverrideReaderDefault and authoredJustifyWorksWithNaturalReaderDefault (an authored or inherited `text-align` beats the reader's default), ReaderBookSpacingEngineTests (indent through the reader sheet).
- helper txtBodyParagraphStyle — replaced by txtBodyLineStarts; new helper configuration(_:).

### ReaderLoadingPlaceholderBackgroundTests.swift — ported
- pagedEngineHandsBackgroundImageToPlaceholder — ported: a two-chapter `MockBrowserLayoutResource` on `BrowserLayoutPageEngine` (started, so chapter 1 is not laid out yet) vends chapter 1's 載入中 page; same theme-colour and background-image expectations (was: `CoreTextPageEngine` with `MockAttributedStringBuilder`). Now `async`.
- Doc comments that named `CoreTextPageView` / `backgroundImageRect` now say "a laid-out page" / `ReaderPageBackground.imageRect(for:in:)`.

### RegexHighlightEditorInteractionTests.swift — trimmed
- shiftedImagesSurviveScrollPartitions — deleted: legacy scroll chunk (`CoreTextChunkSlicer`, `CoreTextChunkDrawView`, `CoreTextPaintFragment`) painting a regex rule's shifted background image intact across fragment boundaries. Partly covered now by: BrowserViewportFragmentTests.highlightAroundRubyIsOneBoxAcrossFragments and overlappingRuleDecorationsStayUnderAllGlyphsIncludingShadows (a rule's box across browser fragments, pixel-equal to a whole-page draw). NOT COVERED: a rule's offset background *image* across browser scroll fragments.

### RemoteEPUBPublicationTests.swift — ported
New private helper `firstChapterLayout(_:bookId:)`: `EPUBBrowserLayoutResourceAdapter(session:)` on `BrowserLayoutPageEngine`, started at 320×480, returns `testLayout(for: 0)`.
- loopbackHTTPFirstPageUsesPartialTransfer — ported: lays chapter 0 out with the helper and checks pages exist and the text contains 遠端閱讀正文 (was `EPUBAttributedStringBuilder` + `CoreTextPaginator`). Transfer assertions unchanged; the browser engine may read more of the package (CSS, font) than the legacy builder, so `bytesSent < 1 MiB` is a never-run assertion on this path.
- rangeOpeningAndCoreTextRendering — ported and renamed `rangeOpeningAndFirstPageLayout` (title unchanged; no other references): same port; range/byte assertions unchanged (same never-run caveat).

### ReviewCardPageTapTests.swift — deleted whole file
Every test builds through the file's helpers (`OnlineProviderAttributedStringBuilder`, `CoreTextPaginator`, `CoreTextPageView`, `CoreTextChunkSlicer`; outside lines 137–244), so testscan's single touched test undercounts: all four go. A port would be a new harness on `BrowserLayoutPageView`/`onLinkActivate`, not a small edit.
- blankTapFallsThroughToPageTurn — deleted: legacy page snapping a blank tap to the card's line. Covered now by: BrowserLayoutLinkInteractionTests.tappingBesideALinkDoesNotFollowIt (browser hit-testing returns a link only within about 10pt of its region rect — 4pt containment slop plus 6pt nearest slop, `LinkInteractionRegionSet.hitTest` — so a tap 80pt off the card, as the deleted test made, cannot reach it). NOT COVERED: the blank part of a page holding nothing but a 本章说 card on the browser engine.
- cardTapOpensReview — deleted: legacy page routing the card's tap to `onImageAttachmentTap` with its review href. Partly covered by: BrowserLayoutLinkInteractionTests.blockLevelImageInsideAnchorIsTappable / imageLinkHitRectEqualsTheImageFragmentRect; BrowserChapterAdditionsTests (added review cards carry their `ydreview://` link target). NOT COVERED: `BrowserLayoutPageEngine`'s `onLinkActivate` sending a `ydreview://` href to `presentReview` instead of link navigation (BrowserLayoutPageEngine.swift ~1353; no test found).
- reviewLinkThroughTextOpensReview — deleted: legacy text-link branch handing a review href to navigation. NOT COVERED: same `onLinkActivate` review routing as above.
- scrollBlankSpaceIsNotTheReview — deleted: legacy scroll chunk `stringIndex(atLocalPoint:snapsToNearestLine:)` snapping. Legacy-only mechanism (snapping to the nearest line at any distance); browser hit-testing stops about 10pt from a link's rect (see the first entry). NOT COVERED: wide line/paragraph spacing around review bubbles in browser scroll mode.
- helpers cardAlonePage, reviewAttachments, pageView, layout, build, scrollTaps, private ReviewCardChapterProvider — removed with the file (all private).

### ShiftedTOCChapterIdentityTests.swift — trimmed
- earlierChapterLayoutKeepsVisiblePageAndNextTurnInItsChapter — deleted: `CoreTextPageEngine` over a lazy-byte-scan builder, an earlier chapter landing renumbering the pages under a mounted `CoreTextPageEngineView`. Covered now by: ReaderTapTurnStepTests.distantChapterLandingKeepsThePosition (browser engine: an earlier chapter landing renumbers the page on screen; the reader stays and reports it by position) and ReaderTapTurnStepTests.staleBindingStillCurlsToTheNeighbour (the next turn is one page from the page on screen).
- helper drainMainQueue, private actor LazyOnlineLikeBuilder — removed (only the deleted test used them).
- Suite doc comment now says where the second route is pinned.

### ShuqiReaderLiveRegressionTests.swift — ported
Live tests (off unless RUN_SHUQI_READER_LIVE_TESTS=1). New private helper `readerLayout(_:settings:size:)`: `OnlineBrowserLayoutResourceAdapter(provider:rules:)` on `BrowserLayoutPageEngine`, returns `testLayout(for: 0)`.
- firstChapterReaderPipeline — ported: the fetched chapter lays out through the helper; expects non-empty `sourceText` and pages (was `OnlineProviderAttributedStringBuilder` + `CoreTextPaginator`). Title drops "CoreText".
- discoverDetailTOCPipeline — ported: same; the printed line reports the engine text's length and page count.

### TXTHighlightBoxTests.swift — deleted whole file
Both tests render through the legacy engine (`TXTLazyAttributedStringBuilder`, `CoreTextPaginator`, `CoreTextPageView.renderPage`, `CoreTextChunkSlicer`, `CoreTextChunkCollectionCell`, `CoreTextChunkDrawView`); the `render` helper (outside lines 135–160) fed the untouched one too.
- verticalBoxMatchesHorizontal — deleted: legacy vertical highlight box thickness and centring. Covered now by: BrowserReaderTypographyTests.verticalHighlightOpenedBySidewaysQuoteStaysOnItsColumn (browser engine: same “…” quote, box centred on its text, as thick as the horizontal line's box). TXT goes through the same engine (`TXTChapterHTML`).
- verticalScrollChunkPaintsAboveTheColumn — deleted: legacy scroll chunk cell painting highlight art above the column and keeping overlays in chunk coordinates. Covered now by: BrowserVerticalReaderRouteTests.scrollTilePaintsHighlightArtPastTheColumnTop (fill above the column top; the tile still reports positions in its own window). Legacy-only: the chunk cell's overlay frames and its reuse as a horizontal chunk.
- helpers same, render, private struct PagePixels — removed with the file.

### TXTReaderIndexMigrationTests.swift — ported
These guard saved positions and bookmarks through a TXT re-split; the service (`TXTReaderIndexMigrationService`) is live and reads a legacy place by `LegacyTXTText.unsizedString`. Each test used `TXTLazyAttributedStringBuilder` only to find where a word stands in the legacy string, to seed a legacy-space place. New file-level private helper `legacyTXTString(_:of:parsesAozoraMarkup:settings:)` returns `LegacyTXTText.unsizedString(..., rules: ReplaceRuleStore.rules(for: ""))`, the same string and rules the service reads such a place by. Nothing else in the tests changed.
- migrationPreservesBookmarksAndReplaysInterruptedCommit — ported: the old (v5) index's chapter 2 via the helper with `parsesAozoraMarkup: false` (as the service reads a v5 index); comment about the title's spacer reworded.
- placesInTheEngineTextMoveByTheEngineText — ported: its local `legacyString(_:in:)` calls the helper, `parsesAozoraMarkup: indexes != oldIndexes` (old v5 index false, new index true, as the service).
- bookmarksInTheEngineTextAreCheckedInTheEngineText — ported: legacy string via the helper.
- aFittingBookmarkOfAnotherIndexStaysOnceMovedIntoTheEngineText — ported: legacy string via the helper (`EPUBPageRenderer.legacyTXTChapter` and `BookStore.moveLegacyBookmarks` are live and unchanged).
- stampedPlacesAreReadByTheirIndex — ported: legacy string via the helper.
- syncedBookWithoutLocalIndexOpens — ported: legacy string via the helper.

### TXTScrollJumpDiagnosticTests.swift — ported
- loggedPositionsMigrateBySource — ported (runs only when the maintainer's local corpus file exists, so never-run here): the old and new chapters' legacy strings come from `LegacyTXTText.unsizedString` (old v5 index `parsesAozoraMarkup: false`, new index true, rules `ReplaceRuleStore.rules(for: "")`) instead of two `TXTLazyAttributedStringBuilder`s; `TXTLocationMigration.map` and the assertions unchanged.

### TestFlightCrashRegressionTests.swift — ported
- sourceChaptersFollowSpines — ported: chapter text comes from `EPUBChapterTextSource(session:).localChapterText(at:applyingReplaceRules: true)` (the live source `EPUBPageRenderer.localChapterText` forwards to) instead of `EPUBAttributedStringBuilder.localChapterText`.
- curlBookBoundaries — ported: a one-chapter `MockBrowserLayoutResource` (80 paragraphs) on `BrowserLayoutPageEngine` instead of `CoreTextPageEngine` + `MockAttributedStringBuilder`; the unused temp directory for `CharOffsetStore` is gone. Curl coordinator assertions unchanged.

### TextConversionTests.swift — trimmed, ported
- txtConvertsBeforeReplaceRules — ported: the chapter lays out through `TXTBrowserLayoutResourceAdapter` (default rules = `ReplaceRuleStore.rules(for: "")`, where the test's rule is added) on `BrowserLayoutPageEngine`; same expectations on `engine.chapterText(forSpine: 0)` (研讀國語。, no 国 in title or body). Was `TXTLazyAttributedStringBuilder`.
- nodeRendererConvertsText — deleted: legacy `NodeAttributedStringRenderer` converting HTML-rendered text. Covered now by: TextConversionTests.browserEngineConvertsText and browserEngineConvertsTextAfterASettingsChange (browser engine, same file).

### UserFontSettingsTests.swift — trimmed
The six touched tests checked the font a legacy builder (`NodeAttributedStringBuilder`, `EPUBAttributedStringBuilder`, `OnlineProviderAttributedStringBuilder`) put on its attributed string, reading `GlobalSettings.selectedReaderFontPostScript` directly. The browser engine takes the font from `ReaderRenderSettings.fontPostScriptName` for every format (`BrowserLayoutConfigInputs`), whatever the resource.
- txtBuilderUsesSelectedReaderFont — deleted. Covered now by: BrowserLayoutPageEngineTests.selectedEPUBFontOverridesAuthorFamilyAndResets (browser engine draws the selected family; resource-independent) and ReaderRenderSettingsSnapshotTests (the selected reader font reaches `fontPostScriptName` for paged and scroll).
- epubFontOverrideAndRestoration — deleted. Covered now by: BrowserLayoutPageEngineTests.selectedEPUBFontOverridesAuthorFamilyAndResets (Courier over an authored Georgia, bold/italic traits, reset restores the author family, text unchanged). Partly: an unavailable selected font falling back to the book's font — BrowserFontDemandTests (font requests with "UnavailableFixtureFont") checks the requests, NOT COVERED: the drawn font in that case.
- onlineHTMLChaptersUseSelectedReaderFontAsDefault — deleted. Covered now by: BrowserLayoutPageEngineTests.selectedEPUBFontOverridesAuthorFamilyAndResets + ReaderRenderSettingsSnapshotTests (same engine path for online chapters). NOT COVERED: an online chapter specifically.
- onlineTXTFallbackUsesSelectedReaderFont — deleted. Same coverage as the line above.
- regularOnlyCustomFontGainsSyntheticBoldInTXT — deleted. Covered now by: YueduCoreText package tests `BrowserSyntheticBoldTests` (boldFacelessFontGetsOffsetMarkerNotStroke, syntheticBoldWidensAdvancesForLayout, offsetMarkerPaintsASecondPass) and SyntheticBoldPassTests (app). NOT COVERED: an *imported* regular-only user font, resolved by the app, emboldened on the browser engine.
- regularOnlyCustomFontGainsSyntheticBoldForOnlineHTML — deleted. Same coverage as the line above.
- helpers defaultRenderSettings, private struct FakeOnlineBookProvider — removed (only deleted tests used them). `askedFont(at:)` lives in CJKFontTestSupport.swift (not in my list), left alone.

### MOBIEngineParityTests.swift — header
- Suite doc comment no longer says "both engines are asked"; it is the reader's engine now.
