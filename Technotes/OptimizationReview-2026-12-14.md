# 全 App 效能與穩定性審查（2026-12-14）

擁有者 2026-12-14 要求：在不買新伺服器、不增加 Firebase／gateway 費用、不要求使用者換裝置的前提下，「最大化的提升我們整個 App 以及所有模組的穩定性和性能，我希望能提高100倍以上」。同一份提示詞交給兩方各自審查，互不看對方的結果：

- **Gemini**：唯讀，不能跑指令，看整個 repo。
- **Claude**：分四塊各自讀程式碼——排版與聽書（`Core/ReaderCore`、`Core/TTS`）；書源與網路（`BookSource`、`RuleEngine`、`Network`、`Online`、`RSS`）；書架與同步（`LibraryStore`、`iCloud`、`WebDAV`、備份、帳號、遷移、統計、作品、Widget、ShareExtension）；畫面與後端（`Features`、`SharedUI`、`SharedApp`、`functions/`、`gateway/`）。

兩份由 Claude 合併。標「已核對」的項目，Claude 親自打開檔案確認過行為。**這次沒有任何量測**：所有倍數都是讀程式碼得出的估計，每一項動手前後都要照「怎麼量」補毫秒數（AGENTS.md：Performance claims need numbers）。行號以 main `b887532c` 為準。

## 一、能不能快 100 倍

**整個 App 一起快 100 倍做不到。** 兩份審查在這點上一致：

- 搜尋和讀目錄的總時間，主要卡在網路和 Legado 規定的每源 30 秒逾時。
- 翻頁卡在 CoreText 排版本身。
- 書架、設定、搜尋發布節流、書源背景讀取，在 2026-10 那一輪（`Technotes/PerformanceAudit-2026-10-09.md`）已經量測修過，程式碼註解裡有毫秒數。
- 縮短逾時、跳過失敗的來源、刪掉 `jsWait` 可以變快，但這些是已定的 Legado 相容決定，不採用。

**能到約 100 倍以上的，是下面這些單一操作**（重度使用者才碰得到）：

| 操作 | 為什麼能到 | 項目 |
|---|---|---|
| RSS「全部標為已讀」 | O(N²) 改成 O(N)：1 萬篇時約 1 億次比較降到 1 萬次 | A1 |
| 熱門書名搜尋時合併同一本書的幾千個來源 | O(k²) 改成增量：3000 個來源時約 450 萬次操作降到 3000 次 | A2 |
| 每次回前景，核對已下載的章節 | 已下載完成的書不再逐章讀檔、算 SHA-256 | A3 |
| 5 萬來源時「搜索範圍」頁每點一下 | 每次 body 掃 5 萬筆 2–4 次，改成 O(1) | A5 |
| 打開 2000 章的直排目錄 | 一次建數萬個 view，改成只建看得到的欄 | A6 |
| 一次刪 100 本書 | 100 次整份書架寫檔變 1 次 | A16 |
| 沒有變動時的 iCloud 同步、WebDAV 自動備份 | 不再整份下載或上傳 | C1、C2 |
| 5 萬來源時改一個來源的開關 | 單一 290 MB 檔整份重寫，要改儲存結構才降得到 KB 級 | D1 |

其餘項目是某段快幾倍、把卡頓移出主執行緒，或防止資料遺失。

## 二、兩份審查的對照

**兩份一致**：
- RSS 標已讀 O(N²) 和全量寫檔。
- 搜尋快照重跑 ICU 正規化、同書多源 O(k²)。
- 正則快取太小、有兩套。
- iCloud 同步沒變動也全量下載、每項重複雜湊。
- WebDAV 全量上傳，還原時吞掉 manifest 錯誤。
- 寫檔前把整份檔讀回比對。
- 小工具每次存檔都重新整理。
- `BookSearchView` 每次 body 過濾 5 萬來源。
- gateway 限流表從不清理。
- functions 每小時的稽核連鎖。
- `JSRuleEngineRunner` 是死碼。
- 5 萬來源只有改儲存結構才能到 100 倍。

**只有 Gemini 提到、Claude 核對後採納**：
- A3 回前景核對已下載章節：Claude 核對了呼叫路徑，確認每章都讀檔、解 JSON、算 SHA-256。
- A4 取代規則快取超過 64 條就整個清空：已核對。
- 重新包成一條：書籤和劃線一壞就整本清空（B 組）。

**只有 Claude 的四塊審查提到**：
- 搜索範圍頁、直排目錄、換源排序、一次刪很多本書。
- 主執行緒的圖片 I/O 和逐張載入。
- 位置存檔讓書架版本號前進。
- 分享擴充的競態。
- 一整組「讀壞＝空＝下次存檔覆蓋」的資料遺失路徑（B 組）。

**不採納或待核實**：見第七節。

## 三、A 組：低風險、可以馬上做（依「收益 ÷ 工夫」排序）

**A1. RSS 全部標為已讀是 O(N²)，而且每次點擊都在主執行緒把五個檔整份寫一次**（兩份一致，已核對）
- 位置：
  - `Modules/Services/RSS/RSSStore.swift:369-382` 每個 id 呼叫一次 `updateCachedArticle`（:489-496），它每次掃全部來源的全部文章。
  - `save()` 預設 `.all`（:686-697），會寫五個檔，包括含 fullTextHTML 的文章檔。
  - `markRead`（:323）、`toggleFavorite`（:347）、`updateReaderScrollY`（:337，捲動停 180 ms 就觸發）、`updateFullText`（:477）都呼叫 `save()`。
  - 整個類別是 `@MainActor`（:5）。
- 修法：
  - id 先收成 `Set`，只掃一遍。
  - 只寫 `.statuses`：`article(id:)` 和 `articles(for:)` 讀取時本來就會再套一次狀態。
  - 寫檔改到背景佇列合併寫入，照 `BookSourceStore.save(reason:)` 的寫法。
  - 讀寫的 `try?`（:699-711）改 do/catch，讀壞就禁止寫入（B 組）。
- 倍數（估計）：全部標已讀 100 倍以上；每次點擊或捲動寫入的位元組少 10–100 倍，主執行緒耗時近 0。
- 怎麼量：新增 span `rss.markAllRead`；既有的 `writeCounts`（:681）和 DiskWriteTally；用 `RSSStore+TestSeed` 灌 1 萬篇。

**A2. 搜尋：每次發布都對每列重跑 ICU 正規化；同一本書的來源合併是 O(k²)**（兩份一致，:305 已核對）
- 位置：
  - `Modules/Services/Online/SearchAggregator.swift:922` 每次發布對每列呼叫 `publicationSnapshot()`，它的 private init 在 :305 重跑 `Self.normalize(name)`，違反 `normalizedName`「建構時只算一次」的本意。
  - `SearchBook.append`（:262-280）每加一個來源就重建全部 `preparedOrigins`，再重跑 `resolveRowPresentation`（:313）。
  - `SearchResultPresentation.swift:342-352` 的 `isOnlyListNumber` 每次重新編譯 regex。
  - `mergeBook` 用 `origins.contains` 判斷重複（:1081）。
  - `shouldAutoPause`（:949）每有一個來源回應就掃全部列。
- 修法：
  - 快照直接帶 `normalizedName`，一行。
  - 合併改成增量維護：最長簡介的位置、內容類型、每列一個 `Set("sourceId|bookUrl")`。
  - 自動暫停的計數增量累加。
- 倍數（估計）：`search.listPublish` 在幾千列時 3–10 倍；熱門書的 `search.presentation.mainMerge` 約 100 倍。
- 怎麼量：既有 span `search.listPublish`、`search.presentation.mainMerge`；基準測試餵 1 本書 × 2000 個來源。

**A3. 每次回前景，逐章核對所有已下載的書**（Gemini 提出，Claude 核對）
- 位置：
  - `Targets/Yuedu/SharedApp/yuedu_appApp.swift:411-414` 每次 `.active` 都呼叫 `reconcileInterruptedDownloads`。
  - `Modules/Services/Offline/OfflineDownloadManager.swift:232-300` 走訪每本 `offlineDownloadTask != nil` 的書，含早已下載完成的，對每個 `requestedIndices` 呼叫 `validationState`。
  - 每章都會讀檔、解 JSON、算全文 SHA-256（`ChapterCacheRepository.swift:269` 起，`OfflineChapterStore.swift:185-251`）。
- 影響：在背景 actor 跑，畫面不卡，但 50 本 × 2000 章就是每次回前景約 10 萬次讀檔加雜湊：耗電，也搶開書和翻頁的 I/O。
- 修法：回前景只處理還在下載或排隊的任務。已完成的書，只在快取被清過、或使用者手動按驗證時才重驗。
- 倍數（估計）：這段背景工作 100–1000 倍，視下載量而定。
- 怎麼量：在 `reconcileInterruptedDownloads` 加 span `offline.reconcile books= checked=`；既有 `offline.validation` 的次數。

**A4. 正則：取代規則的快取超過 64 條就整個清空；全域 RegexCache 太小、有兩套；固定的 regex 每次重編**
- 取代規則快取（Gemini 提出，已核對）：
  - `Modules/Core/Replace/ReplaceRuleEngine.swift:113` 寫的是 `if cache.count > 64 { cache.removeAll() }`。
  - 匯入 Legado 常見的 100–500 條淨化規則的人，每一章都在重編譯全部正則。
- 全域 RegexCache（兩份一致）：
  - `Modules/Core/RuleEngine/ModernParser/Cache/RegexCache.swift:19-30` 全部來源共用 64 格，而且先跑 `sanitize()` 才查表。
  - `RuleEngine.swift:27-36` 還有第二個 NSCache 版的 regex 快取。
  - `LRUCache.swift:10-15` 每次命中都是 O(容量)。
- 每次重編的固定 regex：
  - `AnalyzeUrl.swift:307, 433, 451`、`JsonExtractor.swift:550`、`WebNovelParser.swift:501, 511`、`ChapterFetcher.swift:507`、`LegadoJSBridge.swift:2455, 2859`、`HTMLParser.swift:536`、`NextPageLinkExtractor.swift:17, 31, 52`。
  - 用 `.regularExpression` 選項的同類：`ChapterAlignment.swift:104-113, 159`、`LegadoRequestParser.swift:8, 16, 141, 147`、`OnlineBookRecords.swift:142-143, 222`。
- 修法：
  - 三套合成一套；用原始 pattern 查表，沒命中才 sanitize。
  - 淘汰改成「滿了才找最舊的」，不全清；這是改既有快取的淘汰規則，不是新增快取層。
  - 固定的 regex 改 `static let`。
- 倍數（估計）：規則超過 64 條的人，每章套規則快 10–100 倍；其餘合計 5–20%。
- 怎麼量：新增 span `replace.apply rules=`；200 條規則 × 100 章的基準測試。

**A5. 「搜索範圍」頁每次 body 掃 5 萬來源 2–4 次**（Claude）
- 位置：`Modules/Features/Search/SearchSourceScopeSheet.swift:82, 114, 118, 123, 167-189`。`canSave` 在 toolbar 和 footer 各算一次，每次重建 5 萬個 key 的 Set；`filteredSources` 也算兩次。
- 修法：init 時算一次 `enabledKeys`；`canSave` 改成 `!selected.isDisjoint(with:)`；body 開頭 `let shown = filteredSources`。
- 倍數（估計）：5 萬來源時每次點擊約 100 倍。
- 怎麼量：用 `BookSourceListView` 已有的 5 萬來源測試設施，加 span。

**A6. 直排目錄不是 lazy**（Claude，:185 已核對）
- 位置：`Modules/Features/Reader/ReaderTOCViews.swift:185` 用 `HStack`；:42 每個字各是一個 `Text`。2000 章 × 最多 24 字，打開時一次建數萬個 view。
- 修法：改 `LazyHStack`。陷阱：`scrollTo` 用 `.id(chapter.index)`，`ForEach` 的 identity 是 `chapter.id`，lazy 之後捲不到還沒建的欄。`ForEach` 要改成 `id: \.index`，並去掉 `Array(enumerated())`。
- 倍數（估計）：打開時間從跟章數成正比，變成只跟可見欄數有關，約 100 倍。
- 怎麼量：從 showTOC 到第一次 onAppear 加 span；Instruments SwiftUI。

**A7. `BookSearchView` 每次 body 把 5 萬來源過濾 2–4 次**（兩份一致；10-09 審查 P1-12 仍未修）
- 位置：`Modules/Features/Search/BookSearchView.swift:295`，在 :339、:483、:518、:635 讀取；背後是 `Modules/Core/BookSource/BookSourceStore.swift:716` 的 `sources.filter`。
- 修法：在 `BookSourceStore` 唯一的寫入點記住啟用清單，比照 `BookStore.ShelfDerivation`。
- 倍數（估計）：每次搜尋結果發布省數毫秒；打字時 50–100 倍（Gemini 估計）。
- 怎麼量：搜尋時 Time Profiler。

**A8. 分頁根畫面觀察了它們不讀的 store**（Claude）
- 位置：
  - `ExploreHome.swift:39`、`LibraryTabRoot.swift:20`、`LibraryEntries.swift:213` 宣告 `@ObservedObject BookSourceStore`，body 不讀，只用 `.onReceive`。
  - `Targets/Yuedu/SharedApp/ContentView.swift:4` 觀察 `BookStore`，只在閉包裡用（:247、:257）。
- 修法：改成 `private let` 或不觀察的參照。
- 倍數（估計）：小到中；每次來源庫或書架發布，少跑幾個根畫面的 body。

**A9. 翻頁閱讀器每換一章就通知背後的書架重建**（Claude）
- 位置：`Modules/Features/Reader/ReaderView+Logic.swift:537` 的 `updatePosition` 沒帶 `notifyLibraryViews`，預設 true；由 `ReaderView.swift:2818`（換章）和 onDisappear 呼叫。
- 對照：固定版面閱讀器和 `ReaderSessionCoordinator.swift:67` 已經不通知；FB-133 那次是 61.7 → 14.2 ms/頁。
- 修法：改成 `notifyLibraryViews: force`。
- 倍數（估計）：300 本書時每個章界省 10–30 ms。

**A10. 小工具資料每次書架存檔都重送、無條件重新整理**（兩份一致）
- 位置：`Modules/Services/LibraryStore/BookStore.swift:1814-1836`（由 :1759 呼叫）。下載中最多每 10 秒一次：全部書排序、寫 UserDefaults、`reloadTimelines`，內容沒變也耗掉 WidgetKit 的每日額度。
- 修法：排序改 `max(by:)`；進度取到 1%；和上次的資料比對，有變才重新整理。
- 倍數（估計）：下載期間重新整理次數少 10 倍以上。

**A11. gateway 限流表從不清理**（兩份一致，已核對）
- 位置：`gateway/src/rateLimit.ts:39` 的 `prune()` 沒有任何呼叫者；三個 `Map` 隨 IP 和 inbox 只增不減，長駐程序的記憶體一路漲。
- 修法：每 N 次 consume 清一次，或 `setInterval(...).unref()`。
- 怎麼量：`/health` 回報 `process.memoryUsage().heapUsed`。

**A12. 每次啟動多解碼一次整個書架**（Claude）
- 位置：`Modules/Services/Migration/StorageMigration.swift:27-33, 95-108`（由 `yuedu_appApp.swift:82` 呼叫）。遷移早就做完，`repairMisplacedCovers` 每次啟動仍在 App.init 的主執行緒解碼整份 `books_meta.json`，`BookStore.loadMeta` 接著再解一次。
- 修法：加只跑一次的旗標，或先列 Documents，有散落的圖檔才解碼。
- 倍數（估計）：啟動時書架解碼段約 2 倍。
- 怎麼量：新增 span `launch.storageMigration`，對照 `library.shelf.load`。

**A13. 主執行緒上的圖片讀檔和解碼**（Claude 與 Gemini）
- 線上章節的已下載插圖：`OnlineProviderAttributedStringBuilder.swift:430-433`（類別是 `@MainActor`）。`OnlineImageDiskCache.swift:49-50` 同步 `Data(contentsOf:)`，加上 `kCGImageSourceShouldCacheImmediately` 當場解碼。
- EPUB 圖片：`EPUBAttributedStringBuilder.swift:375`、`EPUBBrowserLayoutResourceAdapter.swift:169`、`OnlineProviderAttributedStringBuilder.swift:456-457` 直接 `UIImage(data:)`，沒有像素上限，延到繪製時在主執行緒解碼。快取上限 32 MB（`EPUBAttributedStringBuilder.swift:41`），一張 3000×4000 解碼後 48 MB，快取永遠留不住。
- 閱讀背景圖三份一樣的實作：`CoreTextPageEngine.swift:205-211`、`TXTPageEngine.swift:44-50`、`BrowserLayoutPageEngine.swift:1195-1200`。
- 開屏圖：`LaunchImageSplashOverlay.swift:35, 49, 98-105` 在 body 和 `.task` 各解一次。
- 修法：
  - 統一走 `OnlineImageLoader.decodedImage`，在主執行緒以外呼叫，只留一條解碼路徑。
  - 背景圖共用一個 helper，在背景 `byPreparingForDisplay()`。
- 倍數（估計）：翻到插圖頁每張少 30–100 ms 卡頓；一章 20 張插圖約 200–800 ms 主執行緒工作歸零；大圖記憶體從 48 MB 降到 16 MB 以下。
- 怎麼量：新增 span `online.image.diskHit main=`；Instruments Hangs。

**A14. 圖片一張一張依序載入，最壞 N×8 秒**（Claude）
- 位置：
  - `NodeAttributedStringRenderer.swift:333` 頂層迴圈，:1623、:1743 在節點裡直接 await 圖片。
  - `loadTableImages`（:1926 起）逐張。
  - `EPUBBrowserLayoutResourceAdapter.swift:129-131` 的 `prefetchImages` 逐張。
  - `SVGWebViewRasterizer.swift:99` 開了 4 條通道，但一次只送一張。
- 修法：渲染前先收集這章不重複的 src，用 TaskGroup 同時載入（上限 4–6）；結果放在只活在這次建構裡的字典，不是持久快取。請求頭和 loader 不變，書源相容不受影響；要顧同一個 CDN 的並發上限。
- 倍數（估計）：圖多的章節 3–6 倍；插圖 CDN 掛掉時從 N×8 秒降到 8–16 秒。這是排版範圍內唯一能到兩位數倍的項目。
- 怎麼量：`coreText.document.renderLeaves` 裡的 imageLoad 時間；新增 span `online.images.prefetch n= ms=`。

**A15. 換源搜尋：每個來源發布一次，每批結果全量重排**（Claude）
- 位置：`Modules/Features/ChangeSource/ChangeSourceSearch.swift:466` 每完成一個來源就通知 6 個以上觀察者（`ChangeChapterSourcePage.swift:68` 每次重建 2000 章的陣列）；:505 每批跑 `rerank()`（:529），總成本 O(n² log n)；:869、:881 每次探測也重排。
- 修法：進度拆成獨立的小 observable；套用 SearchAggregator 現有的發布閘門；新結果二分插入。
- 倍數（估計）：結果約 1000 筆時排序 CPU 少 10–100 倍。
- 怎麼量：既有 span `changeSource.search`，新增 `changeSource.rerank`。

**A16. 一次刪很多本書**（Claude）
- 位置：`HomeView.swift:862-869` 迴圈呼叫 `delete`；`BookStore.swift:1036-1038, 1099-1102`；`ShelfWorkService.swift:280, 470` 也逐本刪。刪 K 本就是 K 次完整書架編碼、寫檔、讀回比對、K 次發布；已下載書的快取資料夾在主執行緒刪。
- 修法：加 `delete(bookIds:)`，一次改完、一次存檔；資料夾先改名移到暫存處，再在背景刪。
- 倍數：刪 100 本時寫入 100 次變 1 次。

**A17. 死碼**（刪之前以編譯確認）
- `Modules/Core/RuleEngine/JSRuleEngineRunner.swift`，553 行：一條以 WKWebView 為基礎的第二套解析路徑，正式程式碼沒有呼叫者，只有 `WebKitDelegateWitnessTests.swift:41` 引用型別（兩份一致，已核對）。刪掉 silent-try −16、timing-wait −2。
- `Modules/Features/WebBrowser/BrowserView.swift:556-621`（`fetchChapterContent`、`navigateAndExtract`）和 :654 起的 `BackgroundWebViewHandler`：timing-wait 有 8 處在這裡。
- `Modules/Features/Reader/ReaderViewFactory.swift` 整檔；`BrowserScrollTileCell.swift:20-83` 的 `BrowserScrollTileView`。
- `ICloudSyncManager.swift:1685-1724, 1811-1985` 的舊版 `backup`／`restore`／`resolveConflict`／`syncAfterSignIn`／`performRestore`，約 250 行，裡面有直接覆蓋本機的路徑。
- `CharOffsetStore`：正式版從沒讀寫，但每次建引擎都在主執行緒建一個目錄（`CharOffsetStore.swift:28-32`；`EPUBPageRenderer.swift:546, 611, 657, 711`；`FixedLayoutPageEngine.swift:34`），每本書留一個空目錄。要改約 60 個測試檔的建構參數，單獨一批。
- `TXTPageEngine`（453 行）只有測試建立。
- 三份 SHA256 轉十六進位：`ICloudSyncManager.swift:1681, 2252`、`FirestoreSyncManager.swift:675`。
- 已在 2026-12-14 這批刪掉：`HTMLAttributedStringBuilder.synthesizedObliqueFont`，它只是轉呼叫套件的 `FontTraits.synthesizedObliqueFont`。

## 四、B 組：防資料遺失（建議最先做）

這是同一種寫法重複出現：**讀檔失敗就當成空的，下一次存檔把使用者的資料蓋掉**，而且大多不留紀錄。

| 位置 | 讀壞之後會怎樣 | 核對 |
|---|---|---|
| `Modules/Core/BookSource/BookSourceStore.swift:239-252` `readLibrary` | 回傳 `[]`；註解自己寫了「the next save would replace it」。使用者再點任何操作，整份來源配置就沒了 | 已核對 |
| `Modules/Services/RSS/RSSStore.swift:615-621, 699-711` | 訂閱、資料夾、文章狀態變空，下次存檔覆蓋 | 已核對 |
| `Modules/Services/LibraryStore/Models.swift:463-501` `ReadingBook` 的解碼器 | :479 只要一個書籤壞掉，整本書的書籤和劃線變 `[]`，寫回再同步上傳；新版才有的 enum 值被改成預設值寫回。每本書約 10–15 次 keyNotFound，解碼也慢（估計 1.5–3 倍） | 已核對 :479 |
| `Modules/Core/ReaderCore/ReadingPositionStore.swift:81, 131-139` | 位置檔壞了就當沒有位置，書從頭開，下次存檔覆蓋 | 已核對 |
| `Modules/Services/Stats/ReadingStats.swift:231-242` | `sessions = []`，下一次閱讀結束只剩新的一筆；每次存檔在主執行緒整份重寫 | |
| `Modules/Services/iCloud/FirestoreSyncManager.swift:781-787` `SyncShadowStore.load` | 回傳 `[:]`，合併走「第一次合併以雲端為準」（`ICloudSyncManager.swift:1201, 1402`），本機較新的進度被雲端舊值蓋掉 | |
| `Targets/Yuedu/SharedApp/GlobalSettings.swift:2684, 3562`；`RootTabCustomization.swift:375`；`ReaderChromeCustomization.swift:471` | 使用者字體、自訂主題、分頁和閱讀器自訂變空，下次儲存（:1759、:3595）覆蓋 | |
| `Modules/Services/WebDAV/WebDAVManager.swift:245-246` | 還原時 manifest 抓不到就略過衝突檢查，直接覆蓋本機；同檔 :226-229 的 `remoteManifest()` 本來就會拋錯 | 兩份一致 |
| `Modules/Services/iCloud/ICloudSyncManager.swift:1591` | 編碼失敗回傳隨機 UUID 當雜湊，被當成「全部剛被編輯」 | Gemini |
| `Modules/Services/LibraryStore/BookStore.swift:1944-1952` | 舊版 UserDefaults 遷移在寫檔失敗時仍刪掉原 key | Gemini |
| `Modules/Services/Account/GatewaySessionStore.swift:270-274`、`FirebaseAuthManager.swift:156` | Keychain 寫入失敗不記錄，下次啟動被登出；Apple 只給一次的全名寫不進去就永遠拿不回來 | 動到登入，推送前要 `codex-review --deep` |
| `ShareExtension/ShareViewController.swift:50-53` 對 `SharedImportQueueDrainer.swift:361-364` | 擴充「讀、加、寫回」，App「讀、全刪」，中間擴充剛寫的連結會被刪掉；機率低 | |

**修法（一條路徑）**：做一個共用的讀檔結果。
- 檔案不存在才是「空」。
- 其他錯誤：記 `AppLogger`，把壞檔另存一份，這次啟動不准寫回。`BookStore` 已有 `writesBlocked` 的先例。
- `ReadingBook` 不能只換成 `decodeIfPresent`，一個欄位型別錯會讓整個書架解不開。改寫寬鬆的 helper：缺欄位給預設值；型別錯記 log 再給預設值；書籤逐筆解碼，壞的那筆記 log 後跳過。

**擋住同類（寫成檢查）**：`check_conventions.py` 的 [silent-try] 現在只掃線上書源和網路的資料夾。把範圍擴大到 `Services/LibraryStore`、`iCloud`、`WebDAV`、`Stats`、`RSS` 的持久化檔案；照規則，已有的記成欠帳，只許減少。

**怎麼驗**：每一處一個單元測試——放一個壞檔，做一次會觸發存檔的操作，確認原檔內容沒被改。

**做完的部分（2026-12-15）**：上表前 8 列加上 `GlobalSettings` 的 15 種設定都改走 `StoredFile`／`StoredDefaults`，每種一個測試；新檢查 [silent-read] 守住同類（欠帳 283 → 211）。本機這一半另外修了三件事：
- 書架兩個檔其中一個寫不進去時，從能寫的檔搬去另一個檔的書留在原檔一起寫（`BookStore.carryingMovedBooks`），其他書照常存；下次啟動那本書回到搬之前的位置。
- 來源配置檔、RSS 訂閱檔讀不到時，任何修改前先重讀一次（開機後第一次解鎖前在背景啟動就是這種情況）；讀得到就接上檔裡的內容再改，還是讀不到就擋下。新增和匯入跳出錯誤、保留使用者還沒存的內容（`BookSourceStore.libraryTakesChanges`、`RSSStore.filesTakeChanges`，錯誤字串五種語言）。
- 從備份或 WebDAV 還原時，書架檔讀不到就在還原任何東西之前停下，說「書架檔目前讀不到」，不再說「書架正在變動」（`BackupError.shelfUnreadable`）。

Codex 第 4 輪審查後再補：
- 留在原檔的書恢復搬走前的版本關係（`carryingMovedBooks` 從原檔讀回 `versionOf`）。換源時被留下的本機書仍是書架上自己的一本書；之前會帶著「是線上那本的版本」留在書架上，下次合併同一部作品時可能變成自己的版本，刪書時無限遞迴。
- 來源配置先等啟動那次讀檔完成，才判斷能不能改（`libraryTakesChanges`、`replaceSourcesFromSync` 都先 `ensureLoaded`）。之前啟動讀到一半就新增，旗標還是初始的「可寫」，畫面說成功、實際沒存。
- 閱讀統計和來源配置的置頂記號檔：讀不到的檔在下次修改前先重讀。統計讀得到就和這次啟動後的紀錄按 ID 合併再存（`ReadingStatsStore.fileReadsAgain`）；置頂記號檔還是讀不到時，整個置頂、置底、取消都不做，排序和記號不會對不上，來源配置清單跳「操作失敗」（`pinsTakeChanges`）。
- RSS 編輯訂閱只有換資料夾時才需要資料夾檔；被擋時編輯畫面不關、顯示原因，新網址的文章也不會寫到這個訂閱下（`updateSource` 改成會拋錯）。

Codex 第 5 輪審查後再補：
- 另存失敗的檔（磁碟滿）之後每次存檔前再試一次另存，成功就照常存：書架兩個檔（`BookStore.keepBlockedFilesAsideAgain`）和設定（`StoredDefaults.takesWrites`）。之前只要啟動時另存失敗，整次啟動都不存，就算後來騰出空間，這次啟動加的書籤、筆記、匯入的書也只留在記憶體，重開就不見。
- 從 iCloud 收到的留言氣泡樣式，存不進去時不套用，也不算同步完成（`applyCommentBubbleSync(styles:)` 回傳 false），下次同步再套。之前會在畫面上套用、實際沒存，同步紀錄卻記成已套用；重開後那個樣式不見，再下一次同步就把它當成這台刪掉的，從雲端刪除。
- RSS 收藏改成照按鈕上的狀態設定（`setFavorite`），不再用切換。文章狀態檔讀不到又恢復時，清單顯示的是讀不到時的狀態，切換會把原本已收藏的取消掉。通知上的「收藏」一律設成收藏。
- RSS 文章快取讀不到時，訂閱換網址仍會把舊的 ETag／Last-Modified 從檔裡拿掉（檔裡只留原本就有、還沒被清掉的），下次啟動新網址整份重抓，不會因為 304 留著舊訂閱的文章。

iCloud 和 Firestore 同步的行為和線上版一樣，只多一處：從 iCloud 還原時，還原的來源配置檔寫回後重新允許存檔（`replaceSourcesWithRestoredFile`）。同步那一半的設計在下一節，設計定案前不動同步的程式。

**還沒做**：
- 表中 `SyncShadowStore.load`、`ICloudSyncManager.swift:1591` 的隨機雜湊、`BookStore` 舊版遷移刪 key、Keychain、ShareExtension 這 5 列。
- 取代規則（`ReplaceRuleStore.readRules`）、留言卡片樣式、自訂背景、閱讀設定同步紀錄在讀壞時仍回傳空的（記了 log），下次存檔會蓋掉；要改走 `StoredFile`／`StoredDefaults`。
- 只壞了一部分的書（單一欄位或單筆書籤解不開）仍算讀完整。壞掉的原檔已另存一份。
- 只有 RSS 資料夾檔讀不到的那次啟動，會照訂閱的分組補上臨時資料夾（新的 UUID）。檔案恢復後第一次重新命名、刪除或排序資料夾，用的是畫面上的舊 ID 和舊順序，會找不到目標而沒有作用（Codex 第 4 輪建議，未修）。
- 換源搜尋和資源庫裡的置頂被擋時只記 log、不跳提示；只有來源配置清單會跳。
- 另存還是失敗時（磁碟仍滿），這次啟動的修改照樣只留在記憶體，也不跳提示（Codex 第 5 輪建議改成拒絕修改並說明原因）。這時連書架檔本身也寫不進去。
- 閱讀設定同步（`applyReadingSettingsSync`）也會寫 `StoredDefaults` 管的三個鍵（章節標題樣式、正則高亮、對話氣泡）。這三個鍵存不進去時它照樣套用、記下同步紀錄；紀錄存在另一個鍵，雲端不會被刪。歸在同步那一半，沒改。
- 來源配置檔被擋時，下一次修改在主執行緒同步重讀整份檔（Codex 第 5 輪建議，未改）：只有背景啟動讀不到檔的那次會發生，來源很多時會卡一下。
- 同步那一半（下一節）。

### 同步那一半（設計，程式還沒動）

**問題**：兩條同步路徑都用「影子有、本機沒有＝本機刪了」推斷刪除。iCloud 是 `ICloudSyncManager.mergeType` → `resolveMerge`，Firestore 是 `FirestoreSyncManager.pullCollection` → `FirestoreSyncMerge.merge`，兩者都對影子裡本機沒有的每個 id 寫墓碑。本機讀不完整時，缺的那部分就被當成刪除推上雲端，其他裝置跟著刪。反方向也有問題：合併結果寫不進讀不到的檔，影子卻記成已套用，下一次又把那些項目當成本機刪了。

本機讀不完整有三種，前兩種本機那一半已經擋住覆蓋，第三種不會被擋：
1. 讀不到（還沒解鎖、權限）：這次啟動不准寫，記憶體是空的。下次啟動多半讀得到。
2. 解不開：原檔另存成 `<名稱>.corrupt-<時間>.<副檔名>`，從空的開始，准寫。之後的存檔讓檔案「完整但少了舊的」，下次啟動讀起來是完整的。
3. 部分解不開（寬鬆解碼丟掉一筆書籤或一個欄位）：算讀完整。

所以「讀不完整」要存到磁碟、跨啟動保留，直到一次同步確認本機和雲端一致為止。只放記憶體的標記擋不住第 2 種：下次啟動就忘了，那一次同步把另存的那些項目全部寫成墓碑。

**範圍**：iCloud 20 種合併（加上一筆一檔的閱讀樣式圖片），Firestore 6 個集合（書架、來源配置、取代規則、RSS 訂閱、RSS 資料夾、RSS 文章狀態）。RSS 一共 5 個檔：訂閱、資料夾、文章狀態會同步；文章快取和 `feedMetadata` 只在本機，`feedMetadata` 跟著文章快取存（已在 `RSSStore.save` 處理）。

| 同步種類 | 本機從哪讀 | 讀壞時現在怎樣 |
|---|---|---|
| 來源配置 | `book_sources.json`（`StoredFile`） | 分得出 1、2；同步照樣推斷刪除 |
| 書架 | `books_meta.json`＋`books_meta.reading.json`（`StoredFile`） | 分得出 1、2；同步只在兩檔都能寫時套用（`syncAppliesAreStored`），上傳照樣推斷刪除 |
| 閱讀位置 | 每本書一個檔（`StoredFile`） | 壞檔略過並記 log；同步照樣推斷刪除 |
| 取代規則 | `replace_rules.json`（`try?`） | 分不出來，當空的 |
| 留言氣泡樣式、氣泡選擇 | UserDefaults（`GlobalSettings`） | 解不開回傳空的並記 log |
| 留言卡片樣式 | UserDefaults（`loadCommentCardCustomStyles`） | 回傳空的並記 log |
| 自訂背景 | UserDefaults（`loadReaderCustomBackgrounds`） | 回傳空的並記 log |
| 閱讀設定（各分區） | UserDefaults（`readingSettingSyncRecords`） | 回傳空的並記 log |
| 閱讀樣式圖片 | 素材庫檔案 | 一筆一檔，沒有清單層級的刪除推斷，不在這次範圍 |
| 選單列配置、螢幕常亮 | UserDefaults 單值 | 單一紀錄，讀壞給預設值；會把預設值當新值上傳 |
| 模組、模組偏好、模組倉庫 | 模組庫檔案（`syncItems()`／`syncList()` 會拋錯） | 讀壞時拋錯，這一種的同步停下：已經安全 |
| 首頁配置、選擇、順序、首頁照片 | `HomePageStore`（`StoredFile`；`syncItems()` 會拋錯） | 拋錯時停下；另存後從空的開始時照樣推斷刪除 |
| 中繼資料補齊順序 | UserDefaults（`syncRecord()` 型別錯會拋錯） | 已經安全 |
| 聚合設定 | UserDefaults（`AggregationSettingsStore`） | 解不開記 log 後用預設值 |
| RSS 訂閱、資料夾、文章狀態（Firestore） | `rss_*.json`（`StoredFile`） | 分得出 1、2；`replaceFromSync` 照樣把合併結果放進記憶體（檔案不寫），上傳照樣推斷刪除 |

**設計**：
1. **持久標記**：新的 `SyncIncompleteLedger`，一個小 JSON 檔（Application Support，`StoredFile` 讀），每筆是「同步鍵 → 原因（讀不到／另存了哪個檔／部分解不開）＋記下的時間」。`StoredFile.load` 和 `StoredDefaults.load` 回報讀不到或 `lostContents` 時，由各 store 記上自己的同步鍵；`BookStore` 兩個檔共用書架的鍵。帳本本身讀不到時，當成每一種都不完整（寧可這次不推斷刪除）。
2. **合併規則**：有標記的種類，合併時不從「影子有、本機沒有」推斷刪除。那些 id 照雲端的值（雲端也沒有就照影子）放回本機。兩條路徑都要改（`resolveMerge`、`FirestoreSyncMerge.merge`），不另做一套。
3. **套用與影子**：本機寫不進去時，記憶體不動，也不推進影子；這一種這次只上傳本機確實有的新改動，不上傳墓碑。上線版已經有一半：`applyLocally` 回傳 false 時，本機和合併結果不同的鍵保留舊的影子。
4. **什麼時候清掉標記**：這一種在「不推斷刪除」模式下合併、合併結果寫進可寫的檔、上傳成功，三件都完成才清。只要求「這次合併本機和雲端一致」不夠：第 3 輪審查找到的兩個 P1 都出在這裡（見下）。
5. **設定類**（UserDefaults）：留言卡片樣式、自訂背景、閱讀設定紀錄、聚合設定先改走 `StoredDefaults`，`lostContents` 接到帳本。選單列配置和螢幕常亮是單值，讀壞時不上傳預設值，等使用者真的改過。
6. **RSS**：`RSSStore.replaceFromSync` 對讀不到的檔不改記憶體（現在會改，只是不寫檔）；`pullCollection` 吃帳本的標記。

**第 2、3 輪試過、沒採用的做法**（2026-12-15 的分支，沒推）：
- `resolveMerge(localMayLack:)` 只放在記憶體：重啟就忘，擋不住第 2 種。
- 本機讀不到時用空的影子合併：審查找到閱讀位置會被雲端舊值倒回。
- 第 3 輪：略過的閱讀位置套用仍提交影子，之後本機較舊的值蓋掉雲端較新的；位置檔在同步中途變得可讀時，被雲端舊值蓋掉。結論：寫不進去時記憶體和影子都不能動；清標記要以「真的寫進檔」為準，不是「合併一致」。
- 書架用 `keepsEveryBook` 擋寫入：書搬過一次後，之後所有書架修改都存不進去。本機那一半已改成把搬走的書留在原檔一起寫。

**驗收**：每一種一個測試：放一個讀不到的檔和一個解不開的檔，跑一次同步，確認沒有墓碑上傳、雲端的項目放回本機；重啟一次（重建 store）標記還在；一次寫進檔的同步之後標記清掉。iCloud 用現有的合併測試替身，Firestore 用 `FirestoreSyncMerge` 的單元測試。

**順序**：帳本＋`StoredFile`／`StoredDefaults` 的接口 → 兩條路徑的合併規則 → 來源配置、書架、閱讀位置、RSS → 設定類轉 `StoredDefaults` → 其餘種類。推送前跑 `codex-review --deep`：這是會刪使用者雲端資料的路徑。

## 五、C 組：中等工作量

**C1. iCloud 同步：沒變動也整份下載；每項雜湊 4–5 次；閱讀進度排在書源後面**（兩份一致）
- 位置：
  - `ICloudSyncManager.swift:1230, 1465-1485`：每輪約 15 次串行請求，每個資料區塊（含好幾 MB 的書源）都整份下載。只抓 change tag 的機制已經有（:1326-1329、:2327-2353）。
  - :1400、:1430、:1454 每個項目 sortedKeys 編碼加 SHA256 共 4–5 次；整份 blob 另外雜湊兩次（:1516、:1528）。
  - :2083、:2242-2250 上傳紀錄每個檔都從 UserDefaults 重建一次，O(F²)，只增不減；每輪從磁碟把書架解兩次（:1995-2002）。
- 修法：
  - 批次抓所有區塊的 change tag；tag 沒變、本機 store 自上次合併後也沒改，就整段跳過。
  - `mergeType` 開頭一次算好 `[id: hash]`。
  - 閱讀進度和小設定先同步，書源最後。
- 倍數（估計）：沒變動的同步 10–1000 倍（Claude 估 10–100，Gemini 估 500–1000；書源越多越接近上限）；有變動時 CPU 3–5 倍。
- 待決定：存 change tag 算不算「新的快取層」（見第八節）。
- 怎麼量：新增 span `sync.merge.<record> count= skipped= bytes=`；5 萬書源 fixture 下 Instruments Allocations。

**C2. WebDAV 自動備份：沒變動也全部上傳，而且全讀進記憶體**（兩份一致）
- 位置：`WebDAVAutoSync.swift:76` 每次進背景都設成有未送出的變更；`WebDAVManager.swift:175-206` PUT 全部檔案，先全部讀成 `[String: Data]`（5 萬書源時 300 MB 以上）。書架備份沒用 sortedKeys，每次 bytes 不同，無法比對。
- 修法：記下每個檔上次上傳的雜湊，沒變的跳過；備份編碼加 sortedKeys；用 `upload(fromFile:)` 串流上傳。
- 倍數（估計）：沒變動時流量約 100 倍；尖峰記憶體 5 倍以上。流量在使用者自己的伺服器，不花錢。

**C3. 寫檔前先把整份檔讀回來比對**（兩份一致）
- 位置：`BookChapterStore.swift:206` 每次寫目錄先讀回並解碼 2–4 MB 比對；`BookStore.swift:1721, 1747-1750` 每次存書架先讀回整份檔。違反 yuedu-swift 規則 7。
- 修法：
  - 目錄：先編碼，大小不同就直接寫；大小相同先比 bytes。可以避開 key 順序不同引起的全面重寫（1.08 GB 那次事故）。
  - 書架：自己寫完後記下大小和修改時間，之後比屬性。
- 倍數（估計）：背景存檔 2–3 倍（Gemini 估無變更時 10–50 倍）。
- 怎麼量：既有 span `library.chapters.write`、`library.shelf.save`。

**C4. 書架：一次編輯複製、發布好幾次；存一次位置就讓版本號前進**（Claude）
- 一次編輯多次發布：
  - `BookStore.swift:59-63`；連續指派在 :665-667、:721-727、`BookStore+OnlineBooks.swift:274-278, 300-303, 368-372`（連續 5 次）。
  - 每次都整個陣列複製、`objectWillChange`、`@Published` 各一次。
  - `MetadataFillCoordinator.swift:63-68` 每次建 N 筆字典；`FirestoreSyncManager.swift:75-79` 每次過濾 N 筆再丟掉（資料同步是停用的）。
- 位置存檔讓書架版本號前進：
  - `BookStore.swift:62, 565-567`。
  - 書架結果暫存（:100-106）每翻一頁就失效。
  - 作品索引（`WorkIndexService.swift:106, 139`）丟掉結果，雖然 `SourceRecord.derived` 不讀位置欄位。
  - iCloud 書架合併只要版本號變了就不套用（`ICloudSyncManager.swift:836-842`）；聽書時位置一直在存，作品索引和同步合併可能一直落不了地（推測）。
- 修法：
  - 統一用 `updateRecord(id:) { inout }`，:924-929 已經是這種寫法。
  - 資料同步停用時不訂閱書架。
  - 把「內容版本號」和位置分開；同步套用以合併結果為準，再疊回本機比快照新的位置。
- 倍數（估計）：每次編輯 2–5 倍；翻頁時這段從 O(N) 變 O(1)。

**C5. 書源解析**（Claude）
- 目錄解析逼出 JS 執行環境：`ModernParserBridge.swift:1364-1365, 1420-1424, 1466`。每一列都寫 book／chapter 的 JS 全域（`JSCoreEngine.swift:1016-1029, 2132-2141`），還跑兩次 `dumpRuntimeVariables`（:3274-3285）。結果是純 CSS 的來源也要建 JSContext、跑 jsLib，2000 章目錄約 4000 次 `queue.sync` 加 2 萬次 JSC 寫入。
  - 修法：狀態先存在 Swift 端，只在真的要跑 JS 之前推進 JSC。
  - 倍數：純 CSS 大目錄的 `toc.rules` 2–5 倍（推測）。中風險，要跑目錄測試和 legado-compat 回歸。
- 聚合來源每次搜尋新建 bridge：`ModernParserBridge.swift:2008, 2070-2105` 每次建最多 4 個新的 ModernParserBridge，繞過 AGENTS.md「每個來源一個 bridge」；:2029 `try? … ?? []` 吞掉子來源錯誤。
  - 修法：pool 改由 BookSourceSession 持有；錯誤記 log。
- 每源逾時擋不住卡住的請求：`BookSourceSearchFanOut.swift:121-140, 156-174`。task group 結束前一定等搜尋子任務收尾；卡在 `java.ajax` 等待（`LegadoJSBridge.swift:3235, 3280, 3349`）時只受 60 秒請求逾時限制。
  - 修法：把取消傳進那些等待；不縮短逾時、不跳過來源。
  - 倍數：搜尋尾段最多約 2 倍（推測）。
- `SourceHealthStore.swift:30-35, 78-84`：最多 5 萬筆整塊存在 UserDefaults，在主執行緒編碼，刪掉的來源從不清除。
  - 修法：改成 Application Support 的檔案，背景寫入。

**C6. 其他**
- 章節快取：`ChapterCacheRepository.swift:85-115, 180-261` 每章 5 次原子寫入，寫完立刻全部讀回、重算 SHA-256（Gemini）。`cachedChapterIndices` 每個已快取章節各開一次 `.meta.json`。修法：寫前驗證，不再寫後讀回。估計下載 3–5 倍、`toc.cacheMarks` 20–50 倍。風險是讀回驗證原本擋的「半截檔」，所以要先查它擋過的真實案例。
- 聽書：`TTSChunkAudioPlayer.swift:153, 171` 每句在主執行緒建解碼器（Claude）；`HTTPTTSEngine.swift:149-238` 切段和注音投影在主執行緒（Gemini）。修法：移到背景再交回。
- RSS 畫面：`RSSFeedView.swift:41, 214` 在 body 裡重複排序；`DateFormatter` 放在屬性裡（:35、:204、:761）；`RSSListView.swift:87` 用 eager `VStack`，每次 body 都建好匯出用的兩份文件（:266、:278）。估計 2–20 倍。
- 回饋中心輪詢：`FeedbackThreadView.swift:191, 207` 每 30 秒拉全部訊息和整個 threads 集合；`gateway/src/routes/feedback.ts:43-60` 沒有 limit。修法：拿單一 thread，`updatedAt` 沒變就不拉。
- functions：`functions/src/index.ts:240-284` 每小時稽核寫回 `purchaseBindings`，連鎖觸發 `reconcileTestFlightMembership`，它在 :245-246 連查兩次同樣的 query；`signedDate` 每次都比較新，所以每次都寫（推測）。修法：只有 `signedDate` 不同時不寫；查詢排除已撤銷；PEM 和 verifier 改 lazy（:60-83）。估計操作次數少 3–5 倍以上。降低頻率會拉長撤銷生效時間，由你決定。
- `RSSFaviconView.swift:60` 圖示快取 `[String: UIImage]` 沒上限，存原尺寸。
- 浮動元素前的每一頁 CTFrame 建兩次：`CoreTextPaginator.swift:1274-1316`，那些頁最多 2 倍。
- 預渲染佇列不丟過時請求：`CoreTextPagePrerenderer.swift:87-95`。
- `OnlineImageLoader.swift:66-70` 為了日誌把整個 data URI 轉小寫，每張圖寫一筆 error 等級的日誌，診斷記錄被洗掉。

## 六、D 組：要動架構

**D1. 5 萬個來源存在單一約 290 MB 的 JSON**（兩份一致：只有改儲存結構才到 100 倍）
- 位置：`BookSourceStore.swift:77`（每次變動在 `didSet` 重建 `positions`）、:716、:1276（`save(reason:)` 合併寫入，但仍整份重寫）。
- 選項：
  1. 系統內建的 SQLite（`libsqlite3`，WAL 模式；iOS 和 Mac 共用；Legado Android 用 Room 存同樣的表）。專案目前沒有 SQLite 依賴。
  2. 每個來源一筆紀錄的檔案，或增量日誌加定期壓縮。
- 兩個選項都要保持匯入、匯出、iCloud／WebDAV 格式不變，一次性遷移並保留舊檔一個版本週期。
- 倍數（估計）：改一個開關的寫入 290 MB → KB 級（一萬倍以上）；啟動記憶體與載入 50–200 倍。
- 工作量高，牽動同步、匯出和遷移。要你決定（第八節）。

**D2. 每次存書架都重新編碼全部書**（Claude）
- 位置：`BookStore.swift:1648-1658, 1693`，在背景。改一本也編碼 N 本。
- 做法：每本書一個檔（像 BookChapterStore），或暫存每本書編好的片段；後者可能算新的快取層。估計 500 本時單本編輯的編碼 CPU 快數百倍；工作量大。

**D3. 模組邊界（配合原生 Mac 版）**
- `Core`／`Services` 反過來依賴 `Features` 或 App 層的具體位置：
  - `CoreTextPageView.swift:672, 2624, 2782, 2801, 2828`、`BrowserLayoutPageView.swift:26, 909` 用到 Features 的 view。
  - `SourceCallBackService.swift:151` → `BookSourceFormLoginView.presentToastAlert`。
  - `BackupPayload.swift:108, 121-124, 228-229` → `ReaderSettingsExportSnapshot`、`ReaderSettingsImportService`、`AppearanceCustomizationBundle`。
  - `ReadingPositionStore.swift:110` → `FirestoreSyncManager`。
  - TTS 讀 `GlobalSettings.shared`（`HTTPTTSEngine.swift:159-230`、`TTSCoordinator.swift:641, 846`）並依賴 `BookStore`。
  - `BookStore+Sync.swift:1-10` import 了用不到的 UIKit、WidgetKit、SwiftSoup、ReadiumShared。
- iCloud 的合併邏輯和同步紀錄（`FirestoreSyncMerge`、`SyncShadowStore`）放在 import Firebase 和 UIKit 的 `FirestoreSyncManager.swift`；應搬到 iCloud 自己的檔案。
- 終點（Gemini 的提案，Claude 同意方向）：`Core` 和 `Services` 抽成本地 Swift Package，由編譯器擋住反向依賴，取代 `xcconfig/YueduMac.xcconfig` 的逐檔清單。時機在 Mac 第一版之後；現在每一批 Mac 移植順手切斷碰到的反向依賴。
- 兩套封面解碼：`BookCoverLoader.swift:156-171` 和 `CoverImagePipeline.swift:217-249`。前者解不了時退回 `UIImage(data:)`，正是後者禁止的主執行緒全尺寸解碼。合併到 `CoverImageDecoder`。
- `HTMLAttributedStringBuilder` 和 `NodeAttributedStringRenderer` 兩條舊 HTML 路徑：已在 `docs/browser-layout/legacy-retirement/PLAN.md` 的淘汰計畫裡。線上書第三階段改走新引擎後一起退場，不另開。

## 七、清債：silent-try 275、timing-wait 49

- **silent-try**：前 7 個檔佔 160 處：RSSUtilities 41、WebNovelParser 27、ModernParserBridge 26、ChapterFetcher 21、ChapterCacheRepository 17、JSRuleEngineRunner 16、RSSFetcher 12。
  - 刪 `JSRuleEngineRunner` 直接 −16。
  - 要改成記 log 的真正失敗：
    - `ModernParserBridge.swift:2029`、`RSSStore.swift:699-711`；
    - `ChapterCacheRepository.swift:265-266, 318-320`（壞檔和沒檔分不出來）、`:492-493, 508-513`；
    - `SearchResultCache.swift:93-95`、`RSSFetcher.swift:115, 117`（JSON 壞掉被當成「不是 feed」）、`ChapterFetcher.swift:922`；
    - `OnlineImageLoader.swift:279`、`OnlineProviderAttributedStringBuilder.swift:324, 456, 467`；
    - `ReaderHTMLUtilities+OnlineChapterMarkup.swift:620`、`WebNovelParser.swift:151`（SwiftSoup 失敗靜默降級成 strippedHTML）。
  - 確實等於空、可以加 `// convention-allow: silent-try` 的：固定 selector 的 SwiftSoup 呼叫（`ChapterFetcher.swift:344-356, 421-431`）、仿 Gson 的寬鬆解碼（`ModernParserBridge.swift:2213-2235`）、探測文字是不是 JSON（`ModernParserBridge.swift:43`）。
  - 改法統一用 `BookSourceFetcher+Cache.swift:77-109` 的 `readCachedPackage`／`removeCacheFile` 寫法。
- **timing-wait**：WebViewFetcher 11、BrowserView 8（死碼）、LegadoHeadlessWebView 3、LaunchImageSplashOverlay 3。
  - 和 sleep 賽跑的逾時是正當用法（`BookSourceSearchFanOut.swift:125, 160`、`WebViewFetcher.swift:299, 349, 459, 595, 668, 742`、`BookOriginSearchService.swift:229`、`ModernParserBridge.swift:2890`）。收成一個 `withDeadline` helper：欠帳一次降下來，C5 的取消也只改一處。
  - Legado 規定的延遲（`WebViewFetcher.swift:284, 335, 419, 423`、`LegadoHeadlessWebView.swift:431, 494`）不能動，加豁免註解。
  - 真正在輪詢、要改成等信號的：
    - `WebViewFetcher.swift:180-193`：改成頁面主動發訊息。
    - `LaunchImageSplashOverlay.swift:57-66`：每 100 ms 輪詢 `isProActive`，改等 publisher，上限 1.5 秒。
    - `VolumeKeyHandler.swift:102`：用 0.15 秒擋 KVO 回音，改成值等於 `previousVolume` 就忽略。
- **並行逃生口**：抽查的 `@unchecked Sendable`、`nonisolated(unsafe)` 都有鎖保護，沒發現 data race。可以逐批改成 `OSAllocatedUnfairLock<State>`，讓編譯器檢查。`CTRunDelegate` refCon 的強制轉型重複 16 處以上（例如 `CoreTextPaginator.swift:825, 1892, 2197`），目前安全，但以後多一種 refCon 型別就是記憶體損壞；收成一個會檢查型別的 helper。

## 八、不採納、待核實、要你決定

**不採納**：
- 縮短逾時、跳過失敗來源、刪 `jsWait`：違反已定的 Legado 相容決定。
- Cloud Functions `minInstances`：會加錢。
- Gemini 的 `ChapterCacheRepository` 只在 debug 保留讀回驗證：要先查清它擋過的真實案例（C6）。

**待核實**（Gemini 提出，Claude 這次沒有確認）：
- `AppDependencies.swift:463-471, 487-490` 的 `MainActor.assumeIsolated`：只有在背景先碰到 `AppDependencies.live` 才會崩潰；目前 App 啟動在主執行緒先碰到它，看起來是低機率。
- 移除沒用到的 Firebase 產品（`FirebaseDatabase`、`RemoteConfig` 等）可以縮短冷啟動：要先查每個產品有沒有被 import。
- Widget timeline 改 `.never`：要確認 relative 時間文字自己會更新。
- `BookSourceFetcher+TOC.swift:43-56` 把下一章 URL 存進每章的 `runtimeVariables`，讓目錄檔約大 2 倍：要確認書源 JS 讀 `nextChapterUrl` 的路徑不受影響。
- `CoreTextScrollEngine.swift:129-152` 每次新增 chunk 就重建全部幾何。
- gateway 的 callable 改成直接透傳已驗證的 token，省一次 Google token 交換（`callableProxy.ts:46`）：動到登入權限，要 `codex-review --deep`，不在這輪。

**要你決定**：
1. D1 書源儲存改 SQLite 還是每源一檔（或先不動）。
2. C1 存 iCloud change tag 算不算「新的快取層」。
3. functions 稽核要不要降頻（會拉長撤銷生效時間）。
4. Firestore 資料同步（`FirestoreSyncManager.swift:43` `dataSyncEnabled = false`，約 500 行碰不到）是刪還是留給 Android。留的話，停用期間至少不要訂閱書架和書源（C4）。

## 九、建議順序

1. **B 組（防資料遺失）**，連同擴大 [silent-try] 檢查範圍。
2. **A 組**：A1–A6 是收益最大、改動最小的；A17 刪死碼順便降欠帳。每一項單獨一批，附前後毫秒數。
3. **C 組**：C1、C2、C3 先做。
4. **D 組**：等你對第八節的選擇。

Mac 移植的每一批照規則清理它碰到的資料夾。這份清單裡和 Mac 那一批無關的項目，在 Mac 的下一個里程碑之後分小批做。
