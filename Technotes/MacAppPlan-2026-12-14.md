# 原生 macOS 版計畫（2026-12-14 草案）

擁有者 2026-12-14 提出「做原生閱讀 Mac 端」。本文件記錄盤點結果、做法與分階段里程碑；2026-12-14 擁有者選定「原生 macOS」（不走 Mac Catalyst）。

## 結論

- 在同一個 `Yuedu-Reader.xcodeproj` 加一個 macOS app target（暫名 `Yuedu Mac`，SwiftUI 生命週期，閱讀頁用 AppKit），共用 `Modules/` 裡平台無關的程式碼。不走 Mac Catalyst，也不用「Designed for iPad」。
- 最低版本 macOS 14 Sonoma：與 iOS 17 同一代 SDK，Observation、`NavigationSplitView`、`Settings` scene 都可用。
- 約束：每一步 iOS 的 `yuedu app` target 都要能建置、行為不變；共用程式碼只有一條路徑（AGENTS.md「One path per concern」），不為 Mac 複製一套管線。

## 盤點（main `561666f`）

| 區塊 | Swift 檔 | `import UIKit` | 說明 |
|---|---:|---:|---|
| `Core/` 非閱讀部分（BookSource、RuleEngine、Replace、TXT、MOBI、Aozora、Dictionary、AI…） | 249 | 19 | UIKit 少，但和 App 層綁在一起，見「依賴實測」 |
| `Services/`（Network、Online、OPDS、RSS、LibraryStore、WebDAV、iCloud、Works、RuleModules…） | 321 | 27 | UIKit 多是 `UIImage`、`UIApplication` 背景任務；和 App 層綁在一起，見「依賴實測」 |
| `Core/ReaderCore` | 192 | 97 | 排版層（paginator、attributed string、CSS）只用 `UIColor`/`UIFont`/`UIImage`/`UIBezierPath`/`UIEdgeInsets`/`UIGraphicsImageRenderer`，靠型別別名就能跨平台；真正的 UIKit view 集中在 `CoreTextPageView`、`FixedLayoutPageViewController`、翻頁控制器、選取選單與手勢 |
| `Features/`（SwiftUI 畫面） | 419 | 139 | 371 個檔 `import SwiftUI`。iOS 專屬修飾：toolbar 位置 98 檔、鍵盤／自動大寫 31 檔、`fullScreenCover` 19 檔、`UIViewRepresentable` 37 檔、`UIApplication` 46 檔 |
| YueduCoreText（`../YueduCoreText`） | 104 | 58 | 幾乎只有 `UIFont`（116 處）、`UIColor`（81）、`UIImage`（43）；`UIView` 1 處。`Package.swift` 只宣告 iOS |

相依套件：Firebase、GoogleSignIn、Nuke、iosMath、SwiftSoup、CLexbor、ZIPFoundation、Fuzi 都支援 macOS。

- **Readium**（swift-toolkit 3.8.0）只宣告 iOS，`ReadiumShared` 有 10 個沒加條件的 `import UIKit`（封面服務、HTTP client、PDF、媒體）、`ReadiumStreamer` 1 個。我們只在 14 個檔用 `ReadiumShared`/`ReadiumStreamer`（開 EPUB 容器、讀資源）。Mac 需要：照 `Packages/` 慣例 vendor 一份加上 macOS 條件的 Shared＋Streamer，或改用自己的 ZIPFoundation 容器讀取。
- **LNPopupUI**（TTS 正在播放列）只有 UIKit：Mac 改用自己的播放列。
- iOS 專屬框架：ActivityKit（下載 Live Activity）、BackgroundTasks（書源檢查、RSS 背景刷新）、VisionKit、SafariServices；Widget 與 ShareExtension target。Mac 排除或替換。

## 依賴實測（2026-12-14）

原本打算照 `Core/Concurrency`、`Core/Replace`、`Core/RuleEngine`、`Core/BookSource`、`Services/Network`、`Core/TXT`、`Core/EPUB` 的順序逐個資料夾搬進 Mac target。實測只有 `Core/Concurrency`（加記錄鏈）能單獨進去，其餘的不行。以下數字是照名稱比對頂層宣告估的（同名宣告在多個檔的名稱略過），是估計值：

- `Core/Replace` 要用 `Core/RuleEngine` 的 `JSCoreEngine`、`JSScriptWatchdog`、`LegadoRhinoNormalizer`、`RegexMatching`。
- `Core/RuleEngine`、`Core/BookSource`、`Services/Network`、`Services/Online` 互相引用，是一個循環。它們還直接用 App 層：`BookStore`、`GlobalSettings`、`AppConfig`、`RSSStore`、`ChapterFetcher`、`ReadingPositionStore`。
- `Core/TXT`、`Core/EPUB` 要用 `BookStore`、`Models.swift`、`ReaderCore` 的幾個型別、`Core/Aozora`、`Core/Markdown`、`Services/RemoteLibrary`。
- `Core/` 和 `Services/` 約有 45 處引用 `Features/`、`SharedUI/` 裡宣告的型別（約 30 個檔）。例如 `BookReaderSettingsStore` 用 `FixedPageReadingMode`；`CoreTextPageEngine`、`BrowserLayoutPageEngine` 用 `Features/Reader/ReaderBarRenderer.swift` 的 `ReaderPageBars`；`CoreTextPageView` 用 `FootnotePopoverHost`；`Services/RSS/RSSNotificationManager.swift` 裡的 `RSSAppNotificationDelegate` 其實是整個 App 的 `UIApplicationDelegate`。
- 從那 7 個資料夾照名稱算遞移閉包，會拉進約 1100 個檔，幾乎是整個 App。

所以接下來先在 iOS 上拆這些反向依賴，每一步 iOS 建置與行為不變：純值型別從 `Features/` 搬到 `Core/`／`Services/`；`AppConfig` 搬進 `Modules/`；App delegate 搬回 `Targets/Yuedu/`；`ReaderCore` 的 UIKit view 和引擎分開資料夾。設定的值型別和 `UserDefaults` 讀寫搬進共用層，iOS 的 `GlobalSettings` 只留 iOS 專屬的部分；不在 Mac 另寫一份讀同一組鍵的設定物件，避免同一件事兩條路。哪一個功能先在 Mac 上能用（本機 EPUB／TXT 閱讀，或線上書源）由擁有者決定，決定前不往下搬。

## 做法比較

| | 原生 macOS（選定） | Mac Catalyst | Designed for iPad |
|---|---|---|---|
| 工作量 | 分階段，約數月 | 約一到兩週 | 幾乎零 |
| 體驗 | 選單列、多視窗、觸控板、Mac 控制項都道地 | iPad 介面放進 Mac 視窗，可調整但有上限 | iPad app 原樣，僅 Apple Silicon |
| 維護 | 引擎、書源、同步、多數 SwiftUI 畫面一份；閱讀頁 view 層兩份 | 一份 | 一份 |
| 之後轉原生 | — | 等於重做 view 層 | 等於重做 |

## 架構

- **平台型別別名**：`Modules/Core/Platform/PlatformTypes.swift` 定義 `PlatformColor`、`PlatformFont`、`PlatformImage`、`PlatformFontDescriptor`、`PlatformBezierPath`、`PlatformEdgeInsets`（iOS 對到 UIKit，macOS 對到 AppKit），AppKit 那邊補 UIKit 才有的 API（例如 `cgImage`、圖片繪製）。共用程式碼改用這些名字；`#if os(iOS)` 只包真正 iOS 專屬的行為。
- **target 成員**：Mac target 用同一個 file-system-synchronized group（`Modules/`）；Mac 專屬的 app 殼放 `Targets/YueduMac/`，Mac 閱讀頁放只屬於 Mac target 的資料夾。
  - 哪些 `Modules/` 資料夾編進 Mac target 由 `xcconfig/YueduMac.xcconfig` 決定：`EXCLUDED_SOURCE_FILE_NAMES` 排除整個 `Modules/`，`INCLUDED_SOURCE_FILE_NAMES` 把已移植的資料夾加回來。移植一個資料夾＝在 `YUEDU_MAC_PORTED_MODULES` 加它的四個樣式。
  - 不用 membership exception：Xcode 27.2 實測，synchronized group 的 `membershipExceptions` 只認檔案路徑，寫資料夾（`Core/AI` 或 `Core/AI/`）會被忽略、整個資料夾照樣編進去；逐檔列要 1200 行，而且 iOS 專屬資料夾新增的檔會自動跑進 Mac target。
  - 樣式是 fnmatch，`*` 不跨 `/`（`Core/AI/*` 只抓那一層），所以每一層巢狀要一個樣式；`**` 和不帶 `*` 的資料夾路徑都不生效。
- **閱讀頁**：一個 `NSView` 畫共用 CoreText 引擎算好的頁面（與 iOS 同一份 `CoreTextPaginator`／BrowserLayout 結果），閱讀位置仍是 `(spineIndex, charOffset)`。先做單頁／雙頁並排與捲動；翻頁效果之後再加。
- **Mac 介面**：`NavigationSplitView` 側欄（書架、資源庫、探索、搜尋、RSS、書源），設定用 `Settings` scene，選單列 `.commands`（翻頁、目錄、字級），閱讀開在獨立視窗（`WindowGroup(for:)`），鍵盤與觸控板翻頁。
- **上架**：同 bundle id 可做 Universal Purchase，讓 Pro 訂閱共用；上架前再決定。不經 App Store 的 DMG 版從 iCloud 讀 Pro（2026-12-25 那則）。

## 階段

0. **地基（不改 iOS 行為）**
   - 本計畫、平台型別別名。
   - YueduCoreText：`platforms` 加 `.macOS(.v14)`、改用平台別名，發布新版（照它自己的 `AGENTS.md` Releases），app 提高需求版本。
   - Readium：vendor 加上 macOS 條件的 Shared＋Streamer（或自寫容器讀取）。
   - `ReaderCore` 排版層改用平台別名。
1. **Mac target 骨架**：建 target、納入平台無關的 Core／Services；app 殼有書架清單與匯入本機 EPUB／TXT；Mac 上能建置。
2. **閱讀器 MVP**：`NSView` 頁面、單頁／雙頁、捲動模式、鍵盤／觸控板翻頁、目錄、閱讀位置與 iCloud 同步。
3. **線上書源**：搜尋、探索、書籍詳情、換源、書源管理（多數 SwiftUI 畫面共用，iOS 專屬修飾包成跨平台 helper），WebView 登入（WKWebView 在 macOS 可用）。
4. **其餘功能**：RSS、TTS（AVSpeechSynthesizer 在 macOS 可用）、WebDAV／本地備份、統計、AI、Pro 訂閱（StoreKit）、Firebase 登入。
5. **打磨與上架**：選單列與快捷鍵、多視窗、沙盒 entitlements、App Store 記錄、五種語言、VoiceOver。

## 驗收

- 每一步：iOS `xcodebuild -project Yuedu-Reader.xcodeproj -scheme Yuedu-Reader -destination "$(bash scripts/sim.sh dest)" build` 通過，相關測試照 AGENTS.md 跑。
- 有 Mac target 之後：Mac scheme 用 `-destination 'platform=macOS'` 建置通過。
- 雲端是 Linux、沒有 Xcode，建置要在擁有者的 Mac 上跑。

## 待決定

- Bundle id 與 Universal Purchase。
- Readium：vendor 修補版，還是自寫 EPUB 容器讀取。

## 進度

- 2026-12-14：Mac target `Yuedu Mac` 骨架（scheme `Yuedu Mac`、macOS 14、Swift 6 strict concurrency、bundle id 與 iOS 相同、模組名 `yuedu_app` 與 iOS 相同以免 NSKeyedArchiver 類別名不同、暫用「Sign to Run Locally」簽名、沒有 entitlements）。目前只編 `Modules/Core/Platform/` 和 `Targets/YueduMac/`，視窗是佔位畫面。
- 2026-12-14：Readium vendor 進 `Packages/swift-toolkit`（3.8.0，只留 `ReadiumShared`、`ReadiumStreamer`、`ReadiumInternal`，加 macOS 14）。iOS 上型別與行為和上游相同；13 個檔的修改列在它的 `VENDOR-MANIFEST.json`。沒人 import 的 `ReadiumAdapterLCPSQLite` 一起拿掉，SQLite.swift、GCDWebServer、DifferenceKit 不再進依賴樹。
- 2026-12-14：YueduCoreText 0.31.0 支援 macOS 14（公開的 `Platform*` 型別別名在 `YueduCoreTextTypography`；iOS 上型別不變）。App 升到 0.31.0，Mac target 連結 `YueduCoreText` 和 `YueduCoreTextTypography`。
- 2026-12-14：Mac target 加入 `Core/Concurrency`，以及每個資料夾都會呼叫的記錄鏈（`AppLogger`、`DiagnosticLog`、`DiagnosticEntry`、`CrashContext`、`MainThreadMonitor`、`MetricKitCallStack`、`SourcePerfTrace`、`StorageLocations`，逐檔列在 `YueduMac.xcconfig`）。`AppLogger.swift` 從 `Targets/Yuedu/SharedApp/` 搬到 `Modules/Services/Diagnostics/`，`localized(_:)` 從 `GlobalSettings.swift` 搬到 `Modules/Core/Localization/Localized.swift`。Mac target 連結 `FirebaseCore`、`FirebaseCrashlytics`：`CrashContext` 只在 `FirebaseApp.configure()` 之後才碰 Crashlytics，Mac 版還沒設定 Firebase，所以麵包屑只進 os_log 和診斷記錄。Mac 版還沒帶 `.lproj`，`localized` 目前回傳鍵值（2026-12-15 已加，見「Mac 閱讀器第一版」那則）。
- 2026-12-14：Mac target 開 App Sandbox（`Targets/YueduMac/YueduMac.entitlements`，目前只有沙盒本身）。沒有沙盒時 `StorageLocations` 的 Documents、Application Support、Caches 就是使用者自己的 `~/Documents` 和共用的 `~/Library` 資料夾，書架和書檔會直接寫進去。Debug 的 bundle id 改成 `com.zhangruilin.yuedureader.dev`：這台 Mac 裝了 App Store 版的 iOS App，它的容器以 App Store 簽章為準，本機簽的開發版被拒在外；Release 維持和 iOS 相同的 id（Universal Purchase）。
- 2026-12-14：iOS 專屬的依賴往回拆：純值型別搬出 `Features/`、`AppConfig` 搬進 `Modules/Core/Config/`、App delegate 回到 `Targets/Yuedu/SharedApp/`、頁首頁尾與書籤緞帶的繪製搬進 ReaderCore、`GlobalSettingsSnapshot` 搬進 `Modules/Core/Config/`（讀法改成 `GlobalSettingsSnapshot.current`）、`ReaderRenderSettings` 搬出 `Models.swift`。Mac target 連結 iosMath、`ReadiumShared`、`ReadiumStreamer`、`ReadiumZIPFoundation`、SwiftSoup。
- 2026-12-14：YueduCoreText 0.32.0 把 UIKit／AppKit 轉接（`PlatformShims`、`PlatformGraphics`）公開，App 共用同一份，不另寫。App 升到 0.32.0。用 Mac 編譯器實測舊排版器（`CoreTextPaginator` 一系）：連帶要編的檔會牽到段評卡片、SVG 點陣化（WebKit）、書源規則引擎和 AI，要先切開這些依賴；新引擎排的 EPUB 章節不經過它，所以 Mac 版先用新引擎畫 EPUB 頁。
- 2026-12-14：Mac 繪製先驗證過，再動 App 的程式碼。同一批章節（清單、直排插圖、著重號、直排傍點與注音，以及《紅樓夢》橫排、脂評直排和《鬼吹燈》圖文版的真書章節）用 0.32.0 在 iOS 模擬器和 Mac 各畫一次，逐像素對照。方向、直排字形旋轉、標點位置、插圖和清單符號兩邊一致。差別有兩個，都是平台本身的：系統字型 iOS 是 `.SFUI`（字高 20.29），Mac 是 `.SFNS`（20.02），所以預設字型的行距不同；Mac 的點陣圖和畫面都有字型平滑，筆畫看起來較粗。中文字型（PingFang）兩邊的字高相同。
- 2026-12-14：EPUB 解析加入 Mac target（`YUEDU_MAC_PORT_EPUB` 逐檔列出），內容包括 `Modules/Core/EPUB` 的解析檔、新引擎從出版品讀的樣式和字型，以及設定快照。要先拆的：書的內容型別從 `Models.swift` 搬到 `Modules/Core/BookModels/`；字型註冊、書寫方向、位置換算、解析器登記各自獨立成檔；HTML 工具檔裡只有線上章節用的段評、Legado 點擊設定、圖片請求標頭搬到 `ReaderHTMLUtilities+OnlineChapterMarkup.swift`；Calibre 位置對應搬到 `Services/RemoteLibrary`。還沒進 Mac 的：解析器登記（它會帶進 TXT，TXT 經青空標記連到舊排版器）、`EPUBBookService`（書架）、固定版面 EPUB（WebKit）。EPUB 裡 `data:` 和 `http(s)` 的圖片在 Mac 上先不畫，因為負責的 `OnlineImageLoader` 連著段評氣泡和 WebView 的 SVG 點陣化；它加入 Mac 時，刪掉 `EPUBBrowserLayoutResourceAdapter.loadImage` 裡 macOS 那一段。
- 2026-12-14：書本紀錄加入 Mac target（`YUEDU_MAC_PORT_BOOK_RECORDS`）：`ReadingBook`、`Bookmark` 和它們欄位用到的型別，欄位一個都沒有用 `#if` 拿掉，所以 Mac 存的和同步的紀錄跟 iOS 完全一樣。為此從大檔裡搬出來的型別有：`OnlineBook`／`OnlineChapterRef`（搬到 `OnlineBookRecords.swift`）、`AudiobookPlayMode`、`ModuleBookReference`、`AnnotationStyle`／`AnnotationColor`、`TXTMappedChapterIndex`。章節網址的標記防護 `sanitizeExtractedURL` 從 `RuleEngine` 搬到 `OnlineChapterRef`，因為書架計算最新章節時要用；它原本用 RuleEngine 的正則快取，現在改成兩個固定的靜態正則。整個 `Modules/Core/MOBI` 一起加入，`LocalAudiobookArchive`＋`ZipEntryNames` 也加入了，但只是為了 `allowedAudioExtensions` 這一個常數。下一步是書架（`BookStore`）：它牽連 63 個型別，要先看哪些出現在存放屬性和 `init` 裡，那些才是真正要切開的地方。
- 2026-12-15：圖片尺寸照像素算。Mac 上 `NSImage(data:)` 會照圖檔裡的 DPI 換算尺寸（實測 300×150 像素、300 DPI 的 PNG 得到 72×36），iOS 的 `UIImage(data:)` 不會，排版引擎又直接用 `image.size`，帶高 DPI 的 EPUB 插圖在 Mac 會變小、分頁跟著變。平台圖片層加了兩邊同名的 `PlatformImage(pixelSizedData:)`（iOS 等於 `init(data:)`，Mac 把尺寸設成點陣圖的像素數，同一張圖改後是 300×150），新引擎讀 EPUB 圖片和閱讀樣式的圖片快取都走它。
- 2026-12-14：書架（`BookStore`）先照用途拆成幾個檔：線上書（加書、目錄、換源、從書源下載封面）、同步、TXT／Markdown／漫畫／PDF／有聲書匯入、文字標註，各自是 `extension BookStore`，只搬不改，iOS 測試全過。
- 2026-12-14：書架加入 Mac target（`YUEDU_MAC_PORT_LIBRARY`），包括 EPUB 匯入、封面檔與點陣圖快取（`CoverImagePipeline`）、閱讀位置、每本書的閱讀設定、匯入時讀到的中繼資料。為此從大檔拆出來的有：固定版面 EPUB 的章節清單（`FixedLayoutEPUBChapterRefs.swift`）、`SourceFailure`、翻頁協定 `PagePositionWalking`、`ReaderError.wrap`（只有線上錯誤用到，留在 iOS）、書名比對鍵 `SearchBookKey`、簡介轉純文字 `MetadataPlainText`、封面檔存放 `BookCoverFileStore`、高亮規則包匯入；預設封面和探索快取的路徑改到 `StorageLocations`。打開書時記錄題材改成經過 `BookOpenRecording` 協定，iOS 照樣交給 `ReadingGenreRecorder`。
- Mac 版目前用 `#if os(iOS)` 關掉、之後要補的（都在書架相關檔裡，搜 `MacAppPlan` 就找得到）：作品索引、中繼資料補全、系列編號回填、同一作品合併（都要讀書源和遠端書庫）；遠端書庫的副本查詢；AI 角色記憶與對白分配、多角色朗讀的清理；漫畫、PDF、TXT（匯入、刪除時的快取、TXT 書籤遷移、重讀 TXT 標頭）；從書源下載或補回封面；從相簿挑封面（解碼和網路封面共用 `BookCoverLoader`）；固定頁面閱讀器的預設模式；閱讀位置推到 Firestore（Mac 只存在本機）。
- Mac 結束程式時：`BackgroundTaskHold` 在 Mac 上只擋系統自己結束程式（sudden／automatic termination），使用者按「結束」不會等寫入佇列。Mac 殼要在 `applicationShouldTerminate` 回 `.terminateLater`，先呼叫 `BookStore.flushPendingMetadataSave()`（延遲兩秒的存檔這時還沒進寫入佇列），再等 `BookStore.queuedWritesLanded()`，之後才結束，否則最後一次的書架或進度寫入可能遺失。做 Mac 殼時一起做。
- 2026-12-15：封面縮圖改用兩邊同名的 `PlatformImage(cgImage:)`（Mac 版本來就有，尺寸是像素數），`CoverImagePipeline` 裡的平台分支拿掉了。
- 2026-12-15：新引擎排不了的章節在 Mac 上是一頁佔位頁。iOS 交給舊排版器的章節（新引擎判定不支援的寫法），Mac 沒有舊排版器可交，引擎改成直接出一頁「目前無法在 Mac 上顯示這一章」（`BrowserChapterFailureReason.noFallbackEngine`，五語文案），並把不支援的特性記進診斷。哪個平台怎麼處理由 `RefusedChapterHandling.platformDefault` 決定：iOS 照舊交給舊引擎，Mac 出佔位頁。捲動模式在 Mac 上還會向後備引擎要這些章節，開放捲動模式前要先補。五語的 `Localizable.strings` 在第 2 批加進了 Mac target（見「Mac 閱讀器第一版」那則）。
- 2026-12-15：全書進度的算法抽成 `BookContentUnits.progress(spineIndex:charOffset:chapterCount:characterCount:)` 和 `place(forProgress:chapterCount:characterCount:)`：掃完全書用 `ReaderContentUnitMap`，只掃了一部分用位元組，什麼都還沒掃用章節序號。`CoreTextPageEngine` 的本機書分支改呼叫它（線上書照舊用章節序號），Mac 的後備引擎接著也呼叫同一份，同一個位置兩邊的百分比一樣。
- 2026-12-15：Mac 閱讀器第一版。視窗中間的「開啟書籍…」（⌘O）挑一本 EPUB（第 3 批換成書架和「匯入書籍…」，見下一則），視窗一次一頁：方向鍵、空白鍵或點頁面左右半邊翻頁（直排書左邊是下一頁），工具列有目錄和全書百分比。頁面由 `MacReaderPageView`（AppKit `NSView`）用 iOS 同一個 `ReaderDisplayListDrawer` 畫新引擎的顯示清單；內容從新加的跨平台 `BrowserLayoutPageEngine.pageContent(at:)` 拿（排好的頁、佔位頁或失敗頁的文字、還沒排到的章節），iOS 照舊走 `pageViewController(at:)`。新引擎背後的引擎在 Mac 是 `MacBookProgressEngine`：不排任何頁，只掃各章大小給全書進度用（和 iOS 同一份 `BookContentUnits`）。閱讀位置仍是 `(spineIndex, charOffset)`：章節排好、視窗換大小後都從位置重新找頁；位置所在的頁還沒排到時保留目前這頁，不先跳到章首；往回翻進還沒排完的章節（就算第一頁已經排好），等整章排完（`chapterIsLaidOut`）才落在它最後一頁；翻頁只從確定的那一頁出發：位置還在等排版、往回翻在等章尾，或往前翻出一章而那章後面的頁還沒排完時，翻頁先記著，排好再翻；顯示一頁時順便排好前後章。排版引擎的換頁快取改用「第幾章第幾頁」記，不用全書頁碼：前面的章節後來排好、頁碼往後移時，不會拿到別頁的畫面（iOS 同一份）。VoiceOver 唸的是 iOS 同一份 `DisplayList.spokenText`（有分段和清單編號）。每個挑選的檔案（路徑、大小、修改時間）各用一個目錄快取資料夾，同名的兩本書不會共用目錄。拖曳視窗大小時不重排，放手後才重排（`viewDidEndLiveResize`）。開檔用沙盒的「使用者選取的檔案（唯讀）」權限。五語 `Localizable.strings` 加進 Mac target（`YueduMac.xcconfig` 的 `YUEDU_MAC_PORT_STRINGS`；`Resources/` 其他檔不進 Mac）。用 Gutenberg 的《愛麗絲》在 Mac 上實測（都用下面的 Debug 參數，App 在背景開）：封面（書自己的灰底）、內文、往前翻三頁、從第三章章首往回翻一頁落在第二章最後一頁、再往回翻兩頁、視窗定下大小後重排仍停在同一段。**還沒實際點過**（要螢幕操作權限）：從「開啟書籍…」挑容器外的檔案（沙盒唯讀權限）、方向鍵和空白鍵、點左右半邊、目錄跳章、工具列百分比、拖曳視窗後重排、VoiceOver 實際唸出的內容。Debug 版可用 `-mac-open-book <路徑> -mac-snapshot-page <路徑> -mac-start-spine <n> -mac-turn-pages <n> -mac-turn-back <n>` 不點擊開書、翻頁並把每頁存成 PNG（路徑要在 App 的容器裡）。
- 2026-12-15：Mac 書架與閱讀位置（第 3 批）。還沒進 main：審查第 3 輪找到的擋上線（兩個視窗都寫不進去時，先關的會讓後讀到的位置被丟掉）已修；第 4 輪又找到同一類，改做每本書一個視窗（見 12-16 那則），一起審、一起推。
  - 視窗先是書架：封面、書名、作者和讀到幾 %，最近讀的在前；雙擊或選取後按 Return 開書，右鍵可以刪除（和 iOS 同一個「確認刪除」）。書架是 App 唯一的 `BookStore`（`MacAppDelegate` 持有），封面走 iOS 同一條 `CoverImagePipeline`。
  - 「匯入書籍…」：書架工具列的「+」、空書架的按鈕、選單列「檔案」的 ⌘O（開著書也能用）。一次可選多個 EPUB，用 iOS 的 `BookStore.importEpub(requireValidPublication: true)` 複製進書庫；不是可讀 EPUB 的檔案不進書架，最後一起列在「匯入失敗：」。書進了書庫之後從書庫的副本開，不再需要沙盒的檔案權限。
  - 閱讀位置：每翻一頁、每次從目錄跳章，就把 `(spineIndex, charOffset)` 寫進和 iOS 同一個位置檔（`JSONFileReadingPositionStore`，新加的 `saveNow` 當場寫完），書架的 % 記在書的紀錄上。開書從位置檔接著讀。按「返回書架」、關視窗或結束 App 時，書架紀錄當場寫入（同一章裡翻頁，% 動得太少，書架自己不會寫）。結束 App 時在主執行緒等書架寫完才結束（`applicationShouldTerminate`）；用 `.terminateLater` 加 Task 不行：等回覆期間主執行緒的 run loop 跑在 modal panel 模式，主 actor 的工作不會執行，App 結束不了。
  - 翻頁一次翻一頁，每頁都從確定的頁出發：連按幾次就記下幾頁，一頁一頁翻；跨進或跨出還沒排完的章節時先等，排好再接著翻，不會用「還沒排的章算一頁」的估計跳過頁。重排期間按的翻頁等重排完；往回翻在等某章章尾時又重排，會確保那一章重排。最後一章還沒排完時按下一頁也會等。
  - 方向鍵、Page Up／Down、空白鍵（Shift＋空白鍵往回）和點左右半邊都由頁面的 `NSView` 處理，頁面一出現就是視窗的 first responder，點過工具列也照樣能用鍵盤翻頁。
  - 系統切換深淺色時，字色和底色一起換（`applyThemeChange`，頁面底色用和字色同一次解析的顏色）；開書排版期間切換的，排完第一次顯示前補上字色。
  - 不蓋掉閱讀位置：
    - 關掉的書（返回書架、關視窗、結束 App）不再顯示或存任何位置：還在跑的開書、跳章、重排和等著的翻頁都停下，引擎的回呼拿掉，開書中的引擎和全書大小掃描也停（`cancelPendingWork(cause: .readerTeardown)`，只有這個原因會停掃描，停了不會再開）。不然同一本書重開後，舊的排版排完還會把舊位置存回去。
    - 位置檔在、但讀不出來或解不開時（`loadChecked` 會丟錯；只有讀檔回報「檔案不存在」才是「沒有位置」，不用 `fileExists`：上層目錄不能搜尋時它也說不存在），從頭開，但這次閱讀不存位置、也不動書架 %，原檔留著。iOS 照舊用 `loadSync`（讀不出來當作沒有位置，從頭開，第一次存位置就蓋掉壞檔）；兩邊都經 `AppLogger` 記下讀不出來的錯誤，畫面上都沒有提示。副作用：檔案一直壞著的話，Mac 上這本書每次都從頭開、都不存位置。**介面上的待定問題**：讀不出閱讀位置時要不要告訴使用者、要不要把壞檔移開；要做就 iOS 和 Mac 走同一條共用路徑，不做 Mac 專用的介面。
    - 位置寫不進去（磁碟滿、目錄不能寫）時 `saveNow` 回傳 false：那個位置留著，關書時再寫一次；但檔案裡已經是同一本書更新的位置（別的視窗後來讀到、寫進去的）就不再寫。新舊照讀者讀到那裡的先後排，不照寫進檔案的先後：每次寫位置都依序編號，重試沿用原來的號碼；兩個視窗都寫不進去時，不管哪個先關，留下的都是後讀到的那個（編號後來拿掉，改成按書留位置的帳本，見 12-16 那則）。這段在共用的 `ReadingPlaceWriter`，`ReadingPlaceWriterTests` 測兩個視窗開同一本書的情況。書架 % 只跟著真的寫進去的位置走。
    - 關書時書架寫的是書架紀錄已有的 %（最新寫進去的那筆），不是這個視窗畫面上的值；沒存過任何位置的閱讀不寫書架。結束 App 時所有開著的書先關，書架只寫一次。
  - 實測（Debug 參數，App 在背景開）：匯入《愛麗絲》後翻 4 頁、從選單的「結束」路徑結束，位置檔是 1-760、書架 1.5%；重開接著翻 3 頁再結束，位置檔 1-1293、書架 2.4%；再重開直接停在 1-1293。往回連翻 3 頁（第三章章首 → 第二章最後三頁）、從第五章章首往回連翻 4 頁，每一頁都有，不再跳過；往前連翻 3 頁的頁面內容前後接得上。故意弄壞位置檔再開書翻頁，原檔不變、書架 % 不變。用 `-mac-close-while-opening` 在書排好、還沒顯示時關書：沒有任何一頁顯示，位置檔沒被寫、書架 % 不變（全書大小掃描在這本小書上已經先掃完，「掃描停下」這條沒看到）。改走 `ReadingPlaceWriter` 之後再跑一次：開書翻 2 頁再結束，位置檔 2-2286 → 2-4125、書架 4.9%，重開停在 2-4125。
  - Debug 參數另有 `-mac-import-book <路徑>`（匯入後開書）、`-mac-open-shelf-book YES`（開最近讀的那本）、`-mac-close-while-opening YES`（書排好、還沒顯示時就關書）、`-mac-quit-after <秒>`（照選單「結束」的路徑結束；加 `-mac-snapshot-window <路徑>` 會在結束前把視窗內容存成 PNG，工具列不在內）。螢幕錄影權限沒開時 `screencapture -l` 抓不到視窗，用這個看書架。
  - **還沒實際點過**（要螢幕操作權限）：除了上一則列的，再加上書架的雙擊、Return、右鍵刪除、匯入面板一次選多本、選單列的 ⌘O、返回書架。
  - 審查建議（不擋上線，還沒做）：
    - 結束 App 時還在匯入的 EPUB 不會等它做完，可能留下複製進去但沒進書架的檔案。
    - 書架檔啟動時讀不出來（`metadataWritesBlocked`）時仍可匯入，但書架寫不進去，下次啟動新書就不見；應在複製前擋下並說明。
    - 全書大小掃描完成前翻頁，書架 % 用的是按章數估的值；掃描完成後沒有回頭校正書架。
    - 預載下一章或重排期間切換深淺色，那一章的顯示清單可能記錯原始字色（引擎共用，iOS 同一條）。
  - 還沒做：TXT（iOS 的 TXT 走舊引擎，Mac 沒有）、固定版面 EPUB 專用閱讀器（目前照流式排版開）、同步（書架和位置只在這台 Mac）、雙頁、捲動、字級與主題。
- 2026-12-16：選單列與 VoiceOver 翻頁（第 4 批，和第 3 批一起留在分支）。
  - 選單列「前往」：下一頁（⌥⌘↓）、上一頁（⌥⌘↑，和「預覽程式」相同）、目錄；照閱讀順序，直排書也一樣。沒有開著書的視窗在前面時停用（`focusedSceneValue(\.macReader)`）。
  - VoiceOver：頁面是文字元素，值是這一頁的文字，換頁時通知 VoiceOver 重讀（`.valueChanged`）；動作有「下一頁」「上一頁」。
  - 實測（`-mac-check-commands YES`）：VoiceOver 讀到的是頁面內容、兩個動作都在，執行「下一頁」翻了一頁；選單項目和 ⌥⌘↓ 在，App 在背景時停用。**還沒實際點過**：App 在前面時選單會不會啟用、按了會不會翻頁（背景開的 App 沒有主視窗，測不到）；VoiceOver 實際唸出來的內容。
  - Xcode 2026-12-16 自動更新到 27.3，系統的 CoreSimulator 還是舊版：`simctl` 每次都會先跑 `xcodebuild -runFirstLaunch`（要管理員密碼），`sim.sh` 和 iOS 測試在裝好之前都會卡住（擁有者 12-16 裝好了 1215.3）。Mac 建置不用模擬器，用 `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` 直接建。
- 2026-12-16：每本書一個視窗（和第 3、4 批一起推）。審查第 3、4 批時第 4 次找到「同一本書開在兩個視窗、兩邊都寫不進位置檔」的先後問題（兩次都失敗、磁碟在兩次關閉之間才恢復時，後關的視窗把較舊的位置寫進去）。這次不再補寫入器，改成從結構上不讓同一本書開兩個視窗（`Technotes/MacLayout-2026-12-16.md` §4.1）：
  - 書架是 App 唯一的主視窗（`Window`，`MacLibraryWindow`），每本書開在自己的視窗（`WindowGroup(for: MacBookWindowTarget.self)`，`MacBookWindow`）。打開已經開著的書會叫出那個視窗，不開第二個；閱讀視窗沒有「新增視窗」（`.commandsRemoved()`）。
  - 閱讀視窗不再有「返回書架」，⌘W 關書。書架和書並排時，書架的 % 隨翻頁更新（不再用 `notifyLibraryViews: false`）。
  - 刪除開著的書：先關它的閱讀器（存好位置）、關掉視窗，再刪書。
  - 「匯入書籍…」（⌘O）在任何視窗都能用：叫出書架視窗和檔案面板（`MacBookImport` 改由 `MacAppDelegate` 持有）。
  - 系統會在下次啟動時重開上次開著的書的視窗；書已經刪掉的視窗顯示「無法開啟書籍」。
  - `ReadingPlaceWriter` 的編號後來在磁碟滿的修正裡拿掉了（見下面「連同這次改動重審」）。
  - 實測（`-mac-open-shelf-book YES -mac-open-shelf-book-again YES`，同一本書要求開兩次）：只開出一個視窗、只開一次書，翻 2 頁後位置檔 2-7098 → 2-8648。視窗一開始沒有閱讀器時要放佔位內容：空的 `Group` 不會 `onAppear`，視窗就不開書。**還沒實際點過**：雙擊已開的書叫出它的視窗、刪除開著的書、⌘W、從閱讀視窗按 ⌘O。
  - 審查建議（不擋上線，之後的批次做）：
    - 書架檔讀不出來（`metadataWritesBlocked`）時不准匯入，複製前就回報失敗。
    - ⌘Q 時等還在進行的匯入做完（或取消並清掉檔案）再結束。
    - 全書大小掃描完成後，用最後寫進去的位置重算書架 %。
    - 閱讀器還沒準備好（引擎還沒建好）時，選單的翻頁和目錄先停用。
    - VoiceOver 的「上一頁／下一頁」在書首書尾或沒翻動時回報失敗，或拿掉不能用的動作。
    - 系統在啟動時重開的閱讀視窗不要更新「最近閱讀」（現在每個重開的視窗都會改，書架順序變成重開的順序）；改在使用者真的開書或翻頁時更新。
  - 連同這次改動重審（2026-12-16）：兩個視窗搶寫位置那一類沒有了；另找到兩條磁碟滿的情形（審查確認 iOS 行為沒變），照 B 先修再推：
    - 讀到一半磁碟滿、關書時重試仍失敗，最新位置就丟掉（第 3 批新寫的 Mac 寫入器自己的問題，iOS 不用它）。改成 `ReadingPlaceWriter.Ledger` 按書留著最後一個寫不進去的位置，直到這本書有更後面的位置寫進去：關書時再寫一次；同一次執行中重開這本書，從留著的位置開（`keptPlace`）；結束 App 時最後寫一次（`writeKeptPlaces`，寫進去的書架 % 跟著更新），還是寫不進去就丟掉並記 log，畫面上沒有提示。寫入器存位置時一起收下這個位置的全書百分比，所以關掉的書在結束 App 時寫進去，書架 % 也對得上。刪書前先丟掉它留著的位置（`forget`），不然結束 App 時會替已刪的書寫出位置檔。位置一律照讀者讀到的先後：帳本只留每本書最後一次嘗試的位置，所以兩個閱讀同時開著時，不管哪個先關，寫進去的都是後讀到的那個（上一輪的編號拿掉了）。
    - 第一次開書時磁碟就滿、建不出存位置的資料夾，之後空出空間也一直寫進不存在的資料夾（iOS 和 Mac 共用的位置存取本來就有）。`JSONFileReadingPositionStore.saveNow`（只有 Mac 用）每次寫入前先建資料夾（已經在就什麼都不做）。iOS 的存位置流程不建：審查指出 iOS 上資料夾不在，可能是 `StorageMigration` 還沒從 Documents 搬過來（從很舊的版本升級、啟動時磁碟滿），這時建出新資料夾寫進位置，下次搬的時候新資料夾的同名檔優先，舊進度就被蓋掉。
    - 留著的位置只寫進讀得出來或不存在的位置檔（`fileMayBeReplaced`）：留著之後位置檔被換成這個版本讀不出來的（別的版本寫的），關書和結束 App 時都不蓋，等它讀得出來。開書時位置檔讀不出來的閱讀，自己不存位置（`MacReadingRecord.savesPlaces`），但關書時照樣重試留著的位置，從留著的位置開。
    - 實測（Mac，存位置的資料夾設成唯讀，翻一頁後改回可寫，再讓 App 自己結束）：翻到的那頁寫入失敗，結束時關書補寫進去，書架 % 跟著更新（7.51% → 7.73%）；一直唯讀到結束：位置檔不變、記錄裡有兩次寫不進去（關書、結束）。
    - 測試：`ReadingPlaceWriterTests` 改用唯讀資料夾模擬寫不進去（資料夾不在的話現在會被重建），加上「關書寫不進去，重開從留著的位置開」「後來寫進去的位置取代留著的」「結束 App 時寫留著的位置」「刪書就不寫」「後讀到的那個先關又寫不進去，另一個關時寫的是後讀到的」；`ReadingPositionLoadCheckTests` 加上「資料夾不見了，寫入時重建」。修之前這 6 條照預期失敗。第二輪加上「留著的位置不蓋讀不出來的位置檔」「iOS 的存位置不建資料夾」。
    - 這一區塊審了 6 輪，每輪都找到更邊角的情形，超過審查輪數上限，推不推上 main 由擁有者決定（2026-12-16 發了選項）。擁有者選「修完就推」，第 3、4 批連同這些修正推上 main（build 16）。
- 2026-12-16：外殼第 1 批第 1 段（`Technotes/MacLayout-2026-12-16.md` §8）。只改顯示，不寫書庫：
  - 主視窗加上側欄（`MacShelfSidebar`）：「書架」下列全部類型和書架上有的書籍類型（和 iOS 篩選同一條規則 `BookshelfCategory.offered`），「分組」下列書架上的分組（沒有分組時整段不出現）。選中的那一項沒有書了（最後一本刪掉或移到別的分組）就回到全部類型。選哪一項、顯示哪些書、排序都在共用的 `BookshelfScope`，`BookshelfScopeTests` 測。
  - 書架工具列加上「•••」，裡面先只有排序（最近閱讀、書名、作者，用 iOS 的 `BookSortOrder.sorted`，置頂的書照樣在前）。沒有「手動」：Mac 還不能拖曳排書。預設最近閱讀（iOS 預設手動），和這批之前的 Mac 書架一樣。選取、格狀／列表、顯示繼續閱讀等到 Mac 上有那些功能才放進來。
  - 「前往」選單改名「控制項目」（五種語言照 Apple 圖書手冊的選單名：Controls、コントロール、제어기、控制、控制項目），目錄移到「顯示方式」（⌘T）；「顯示方式」在主視窗在前面時多一個「排序 ▸」，加上系統的「顯示側邊欄」（⌃⌘S）。
  - 搜尋欄不在這一批：擁有者還沒決定放哪裡（§7 第 2 題），Mac 上也還沒有能搜的東西。
  - `ContentKind(_ pipeline:)` 從 `SourceRecordDerivation.swift` 搬到 `SourceRecord.swift`（Mac 已經編進來的檔），`BookshelfCategory.swift` 才能進 Mac。
  - 實測（Mac，App 在背景開，書架三本：兩本範例 EPUB＋《愛麗絲》，其中一本手動設成分組「中文」）：全部類型三本照最近閱讀排；選「中文」只剩那一本、視窗標題「中文」；本地書籍＋書名排序順序變了；指定一個不存在的分組時回到全部類型。側欄的列畫在截圖拍不到的圖層裡，所以改記側欄列數和選中的列（5 列：兩個段落標題、兩個類型、一個分組）；工具列有隱藏側邊欄、匯入書籍…、更多選項；選單列有「控制項目」，「顯示方式」有目錄 ⌘T 和顯示側邊欄。**還沒實際點過**（要螢幕操作權限）：點側欄切換、••• 選排序、App 在前面時「顯示方式 ▸ 排序」、⌃⌘S。
  - Debug 參數 `-mac-shelf-scope <類型>`（all、online、local、comic、audio、video）或 `-mac-shelf-scope group:<名字>` 開啟時選好側欄那一項；`-mac-snapshot-window` 另外記下側欄、工具列和選單列。
  - 審查（1 輪）：沒有擋上線的。建議：選了書名或作者排序，翻頁存進度時書架整個重排（iOS 有重用排序結果；要先量大書架翻頁的耗時，記下來之後做）；在分組裡匯入的書看不到（第 2 段修了：匯入的書不在目前這一項就回到全部類型）；儲存的排序是「手動」時兩個選單都沒有勾（第 2 段修了：當成最近閱讀）。
- 2026-12-16：外殼第 1 批第 2、3 段：
  - 多選照 Finder：點一下選一本、⌘-點選加減、⇧-點選選一段（從上一次點的那本到這本）、⌘A 全選（「編輯 ▸ 全選」）、Esc 取消、點書之間的空白取消；Return 打開選的書，Delete（「編輯 ▸ 刪除」）刪除選的書，先問一次（一本照舊說書名，多本用 iOS 的「確定要刪除 %d 本書嗎？」），再一本一本照原本的路刪（關閱讀視窗、關視窗、刪書）。選的書不在目前這一項了（刪掉、換了側欄）就從選取拿掉。這段在共用的 `BookshelfSelection`，`BookshelfSelectionTests` 測。
  - 每本書底下一顆 •••，和右鍵選單同一份（iOS 書卡選單裡 Mac 用得到的）：開始閱讀、置頂／取消置頂、加入分組 ▸（現有分組、新增分組…）、移出分組（有分組的書才有）、刪除書籍。按在選取裡的書就作用在整個選取，按在別的書只作用在那一本。VoiceOver 從書的右鍵選單用同樣的項目，••• 不另外唸。
  - 「檔案 ▸ 新增分組…」⌘N：替選取的書取名開新分組（Apple 的「新增選集」），沒選書時停用；打一個已經有的分組名就併進去（和 iOS 一樣）。
  - 把書拖到側欄的分組上就加進去（拖選取裡的書會帶整個選取）。分組按右鍵：重命名分組（改名後側欄仍選著它）、解散分組（照 iOS 先問，書留在書架）。
  - 從 Finder 把 EPUB 拖到書架上就匯入，和「匯入書籍…」同一個函式；拖別的檔案或資料夾會在匯入失敗的提示裡寫「此格式暫不支援匯入」。挑檔視窗給的檔案要先取得存取權，拖進來的檔案隨拖曳就讀得到；讀不到的照樣在提示裡列出。
  - `BookshelfPinLabel` 從 `HomeView.swift` 搬到自己的檔，Mac 才用得到。
  - `-mac-import-book` 改走同一個匯入函式。
  - 審查（1 輪）：沒有擋上線的。5 條建議修了 4 條：書卡只留一個點擊手勢，修飾鍵和第二下點擊都從這次點擊的事件讀（單擊和雙擊兩個手勢並存時，單擊要等雙擊時間過去，那時按著的鍵不一定是點的時候按的）；選取的書每次只算一次，所有書的選單共用；匯入前確認是一般檔案（叫做 .epub 的資料夾會被整個複製進來才發現不是書）；VoiceOver 每本書多一個「選取／取消選取」動作（等於 ⌘-點選）。沒修的：一次刪很多本時每本各寫一次書架檔（`BookStore.delete` 一次一本，iOS 的批次刪除也一樣），要在共用的書架加批次刪除，之後一起做。
  - 實測（Mac，App 在背景開）：選著分組「中文」時匯入一本 EPUB，匯入成功、視窗回到全部類型、新書的視窗打開；匯入一個 .txt，提示列出「notes.txt：此格式暫不支援匯入」；匯入一個叫 Box.epub 的資料夾，提示列出「Box.epub：此格式暫不支援匯入」、書架沒有多書；每本書底下都有 •••，「檔案」選單有「新增分組… ⌘N」（沒選書時停用）。**還沒實際點過**（要螢幕操作權限）：點選、⌘-點選、⇧-點選、雙擊開書、⌘A、Esc、Delete、Return 開多本、VoiceOver 的選取動作、••• 和右鍵選單的每一項、新增分組的輸入框、拖書到分組、分組改名和解散、從 Finder 拖檔案進來、拖曳時的框線。
- 2026-12-25：外殼第 2 批，閱讀視窗（`Technotes/MacLayout-2026-12-16.md` §8）：
  - 頁面畫到視窗最上緣，工具列疊在頁面的上邊距裡，所以藏起來和出現都不會重新排版。剛打開書時工具列在，翻第一頁後和視窗按鈕一起淡出；指標移到頂端、打開目錄或外觀面板、開著 VoiceOver 時會在。全螢幕交給系統（`windowToolbarFullScreenVisibility(.onHover)`，macOS 15 起）。macOS 14 沒有這兩個 API：書名留在視窗標題的位置，全螢幕時工具列一直都在。
  - 標題列沒有公開的取得方式，`MacReaderToolbar` 從關閉按鈕往上找；找到的 view 如果也包著頁面就不動它，並記一筆錯誤。
  - 雙頁：iPad 的同一條規則（`ReaderSpreadPolicy`、`ReaderSpreadPairing`），一次翻一對；一章的第一頁一定是一對的開頭。Mac 預設開（iOS 預設單頁），新的書視窗預設 1100×760，放得下兩頁。
  - 外觀面板：字體大小、閱讀背景（iOS 的四種，黑色就是深色模式，跟著 Mac 的深淺色走的規則也一樣）、雙頁。每個開著的書視窗一起變。⌘+、⌘=、⌘-、⌘0。
  - 書自己指定整頁底色時（例如 Gutenberg 的 EPUB 寫死白底黑字），照 iOS 保留書的底色；頁面四周、頁碼和工具列跟著書的底色，不跟閱讀背景，不然黑色背景下頁碼會看不見。
  - Mac 的內文字級從 19 改成和 iOS 一樣的 18，⌘0 才有唯一的「實際大小」。
  - 搬到兩邊共用（iOS 行為不變）：`ReaderTheme` 和 `ReaderMode`、`ReaderFontSizeSetting`、`ReaderSpreadPolicy`、翻一對頁的規則、`ReaderBarModelResolver`、`ReaderBarStyleResolver`、`ReaderOverlayContent`、`ReaderOverlayPresentation`、`ReaderCustomBackground`。Mac 沒有測試 target，共用規則的測試在 iOS 的 `ReaderSharedRulesTests`。
  - Debug 參數 `-mac-check-steps "<步驟>,…"`：開著的書照步驟翻頁、換背景、改字級、改視窗大小、開面板、記錄和截圖（步驟列在 `MacReaderChecks.swift`）。
  - 審查（1 輪）：沒有擋上線的，5 條建議都修了。頁面還沒排完時往後翻，先把還沒看到的那一頁顯示出來，不跳過（單頁和雙頁都是；剛跳到的章節、剛打開的書也算還沒看到）；排版途中換閱讀背景，文字會跟著換色（在共用的引擎修，iOS 同樣受惠，測試是 `themeChangeDuringLayoutRecoloursTheChapter`）；選閱讀背景時一併存下深淺色和跟隨裝置的設定；指標移到另一本書的視窗時，原本那個視窗的工具列會收起來；頁尾測試不再受地區設定影響。
  - 實測（Mac，App 在背景開，橫排和直排的書）：雙頁和單頁來回切、跨章往前往後翻、四種閱讀背景、改字級後再縮放視窗、窄視窗回到單頁、工具列藏起來和出現、兩個彈出框、⌘=、VoiceOver 的下一頁動作。
  - 補測（同一天，螢幕解鎖後，用真的滑鼠）：⌘+、⌘=、⌘-、⌘0、⌘T；點頁面翻頁（直排書左右相反）；工具列按鈕、外觀面板（放大、護眼綠和黑色、雙頁開關）、目錄選章節；拖動視窗；兩本書並排時工具列各自收起；全螢幕進出、翻頁、工具列和面板，離開後位置不變。找到並修好 4 個：
    - 在標題列的範圍按下時，AppKit 把按下拿去移動視窗，只把放開交給頁面，所以拖一下視窗就翻一頁。現在按下和放開都在頁面上才翻，頂端工具列那一條不翻頁。
    - 點頁面關掉面板時，同一下點擊也翻了頁。用事件的時間認出是同一下。
    - 綠色按鈕的選單是系統另一個程式畫的，指標移上去時工具列先收了起來。改成看蓋在上面的視窗的層級。
    - 目錄面板的清單是白底，在白色頁面上看不出邊界。拿掉清單的底，露出面板自己的材質。
  - 方向鍵也按過：→ 往後翻、← 往前翻（橫排書）。
  - 沒處理：
    - 綠色按鈕的選單開著時點頁面，選單會關，也會翻一頁。
    - 從綠色按鈕的選單直接移到別的視窗，選單關了以後工具列還留著，指標再回到頁面才會重新判斷（審查指出，沒有實測）。
    - 別的程式的置頂視窗（例如子母畫面）蓋在工具列上時，指標移進去，工具列也會留著（同上）。
- 2026-12-25：外殼第 3 批，書籤、筆記、書內搜尋（`Technotes/MacLayout-2026-12-16.md` §8）。在雲端做，建置和實測都在 GitHub 的雲端 Mac 上：
  - 工具列左邊三個彈出框：目錄、書籤、筆記（畫線和筆記在同一份清單），右邊外觀、書內搜尋，和這一頁的書籤開關。同一時間只開一個（`MacReaderSession.openPanel`）。
  - 書籤：⌘D 或工具列。雙頁時整個畫面算一頁，兩頁任何一邊有書籤都算有，再按一次兩邊的都移除。頁面右上角掛 iOS 的緞帶，工具列收起來才出現：工具列在的時候會壓到書名或按鈕，那時看工具列上填滿的書籤按鈕。
  - 選字：在字上拖曳，⇧-點選延伸，點一下取消。點一下在 Mac 是翻頁（字上也是），所以沒有點兩下選詞；按右鍵選指標下的詞。選取可以跨雙頁的兩頁，不能跨章。
  - 右鍵選單：重點 ▸（五色、底線）、筆記、複製、查字典（系統字典，20 字以內）、搜尋書籍、刪除標註。點一下畫過線的字也會選起來並打開選單。複製時每段一行，圖片的佔位字元拿掉。
  - 筆記：在字旁邊的彈出框裡寫，關掉就存，沒有「完成」。還沒畫線的字先畫黃色（和 iOS 一樣）。刪除有筆記的標註先問 iOS 那句。
  - 書內搜尋：iOS 的 `ReaderBookSearchSession`，直接從書檔讀每一章。⌘F、⌘G、⇧⌘G；選了結果後右下角有 ‹ n／m › ✕，Esc 結束。最近搜尋每本書各記各的，和 iOS 同一個鍵。
  - 返回：從目錄、書籤、筆記、搜尋跳走後，左下角出現「返回」，翻三次頁後收起，⌘[ 仍然能用。連續按會一路往回走。同一次搜尋裡換結果只記一次。
  - 選單列：書視窗把能用的項目算成一個值（`MacReaderMenuState`）用 `focusedSceneValue` 交出去。SwiftUI 只在選單打開、或收到真的鍵盤按鍵時才更新選單項目，程式自己造的按鍵事件不算；一開始用假按鍵測，誤以為 ⌘D 壞了。之後測快捷鍵一律用 `type:` 步驟（由 `scripts/mac_check.sh` 按真的鍵盤）。
  - 搬到兩邊共用（iOS 行為不變）：畫線、底線、筆記圓圈的規則和畫法收進 `AnnotationRenderer`，iOS 的兩個 overlay 和 Mac 的 `MacReaderMarksView` 都用它；`NoteMarkerGeometry`、`ReaderMarkColor.searchHit`、書內搜尋的錯誤文字；`ChapterTextSource`、`AISourceSnapshot`、`ReaderAISourceIdentity` 拆檔，Mac 不用的部分留在 iOS。
  - 寫筆記要 Pro，見下一則（這批剛完成時是開放給所有人）。
  - 雲端 Mac：`.github/workflows/mac.yml` 在推到 `claude/**` 時建置 Mac 版，再用 `scripts/mac_check.sh` 開真的 App 照步驟操作、截圖（`MacReaderChecks.swift` 多了滑鼠、選單、快捷鍵、搜尋、筆記的步驟）。`.github/workflows/ios-tests.yml` 在 `Modules/` 或 iOS 測試有改時跑 14 組相關的 iOS 測試。
  - 實測（雲端 Mac，macOS 27，真的 App，橫排 Gutenberg 和直排書各一本；快捷鍵用真的鍵盤，滑鼠事件是 App 自己送的，沒有用真的指標）：拖曳選字、右鍵選詞、⌘C、五色中的黃和綠、底線、寫筆記、改完重開還在、刪除筆記的兩個答案、點畫過線的字開選單、書籤（⌘D、工具列、清單點選、⇧⌘D）、目錄（⌘T）、⌘F 開關、⌘G／⇧⌘G（搜尋框開著時也行）、‹ › ✕、Esc、「返回」按鈕和 ⌘[、沒有結果、切到別的 App 再回來。
  - 沒有實測：查字典、⇧-點選延伸、跨兩頁拖曳、正則搜尋、VoiceOver、全螢幕、macOS 14–26、大本的書。
  - iOS：共用的部分跑了 14 組共 151 個測試，全部通過；沒有跑整套，也沒有開 iPhone 畫面看。
- 2026-12-25：Mac 筆記和 iPhone 用同一套 Pro 規則（維護者：「全端統一」）。
  - 規則是 iOS 的 `ReaderPremiumVisibilityPolicy.allowsParagraphNoteEditing`：沒有 Pro 時，寫過的筆記照樣能打開來讀，不能新增或修改；畫線、書籤、搜尋不鎖，刪除標註和筆記也不鎖。右鍵選單的「筆記」加鎖頭，按了出現 `MacProSheet`（到哪裡買、怎麼解鎖、最近一次檢查的結果）。
  - DMG（Developer ID）發行沒有 App 內購買，也沒有「使用 Apple 登入」（[Apple 的對照表](https://developer.apple.com/help/account/reference/supported-capabilities-macos/)），所以 Mac 不賣 Pro，改讀 iOS 版寫在使用者 iCloud 裡的 Pro 紀錄（`SubscriptionICloudMirror`，只讀不寫）。`MacProStatus` 在打開 App、切回 App、換 iCloud 帳號、按「重新檢查」時讀；讀不到就沿用上次的結果到到期為止，沒登入 iCloud 或那個 iCloud 沒有紀錄就算沒有 Pro。
  - 認不出來的人：Mac 和 iPhone 用不同 iCloud 的人，和只有閱讀帳號有 Pro 的人。月訂閱續訂後，要先開一次 iOS 版，iCloud 裡的到期日才會更新。要補就做閱讀帳號登入（Gateway 的 email 登入不需要 Firebase SDK）。
  - 簽章：發行用 `Targets/YueduMac/YueduMac-DeveloperID.entitlements`（`YUEDU_MAC_ENTITLEMENTS`），要有含 iCloud 容器的 Developer ID 描述檔。平常的 ad-hoc 建置不能帶 iCloud 權限（帶了打不開），所以**那種版本裡沒有人有 Pro**；Debug 用 `-mac-check-pro YES` 代替。
  - macOS 27 的選單預設不顯示符號圖示，鎖頭和「重點」裡的顏色圓點要設 `preferredImageVisibility`。
  - 實測（雲端 Mac，macOS 27）：沒有 Pro 時新增筆記會出現說明、不會先畫線；有 Pro 後說明自己關掉、可以寫；再變成沒有 Pro 時筆記只能讀、改不了。
  - **沒有實測**：真的從 iCloud 讀到 Pro。要用發行的簽章，在登入 iCloud、有 Pro 的 Mac 上試過才能發行。
- 2026-12-25：App 圖示。`Targets/YueduMac/AppIcon.icon`，Icon Composer 的分層檔，用 Icon Composer 打得開、改得動；`xcconfig/YueduMac.xcconfig` 指定它。
  - 照 iPhone 圖示描成向量，分三層：書封、書頁、書籤。原圖畫死的厚度、陰影和亮邊交給系統的 Liquid Glass 畫；書頁和書封下緣的深色邊、書脊的線留在圖裡，因為 macOS 26 和更早的系統畫出來的邊比較淡，沒有這些線，淺色的書會糊進白底。
  - 淺色是白底、深色是黑底，和 iPhone 一樣。透明和染色樣式由系統從同一個檔產生。
  - macOS 14、15 不認得分層檔，Xcode 建置時自動產生 `AppIcon.icns`。`ASSETCATALOG_COMPILER_STANDALONE_ICON_BEHAVIOR = all` 讓它帶到 1024 px，不然最大只有 256 px。
  - 雲端 Mac 上看過 macOS 15、26、27 的系統實際畫出來的圖示。macOS 14 沒看過（GitHub 已經沒有那個系統的機器）。
- 2026-12-26：第二到第五階段一次做完（維護者試了 3.0.4 的 DMG，說太簡陋，做完全部再發版）。全部在雲端做。
  - 做法改了：Mac target 不再逐檔加入共用程式，改成編 `Modules/` 和 `Targets/Yuedu/` 的全部，只排除 `xcconfig/YueduMac.xcconfig` 列的 UIKit 專用檔。被排除、但共用程式還要用的型別，在 `Targets/YueduMac/Counterparts/` 放同名的替身。所以新加的共用畫面預設就在 Mac 版裡。
  - 主視窗：側欄最上面是搜尋，下面是探索、書架（各類型和分組）、資源庫、RSS 訂閱；左下角是帳號，播放時是播放控制。書架有格狀和表格兩種。RSS 是三欄（訂閱、文章清單、文章）。
  - 設定在自己的視窗（⌘,），和 iOS 用同一份頁面。
  - 閱讀：EPUB、TXT、MOBI、Markdown、固定版面、漫畫、線上書，翻頁和捲動。朗讀、整章翻譯、AI 助手、作品詳情、換源、下載都在書籍選單和工具列。有聲書是另一個視窗。
  - 共用的 `List`、`Form` 在 Mac 有同名的函式（`ListsAndForms+Mac.swift`），讓整列按鈕不會畫成灰色方塊、開關不會畫成勾選框。`List(data) { … }` 會和 SwiftUI 的撞名，要寫成 `List { ForEach(data) { … } }`。橫向捲動的列用 `.sidewaysScroll()`：Mac 用滑鼠沒辦法橫捲，所以指標移上去時兩端出現箭頭。
  - 表單打開時 App 沒辦法結束（`preventsApplicationTerminationWhenModal`），已修。
  - 分頁根畫面設在 `NavigationStack` 外面的環境值，Mac 上推進去的頁面讀不到（側欄分割畫面自己畫那些頁面），探索清單裡的書因此點了沒反應。登記頁面的 modifier 用 `StackPageEnvironment` 讀出來，再用 `.stackPage(_:)` 交給頁面；新加這種環境值要一起加進去。
  - GitHub 的雲端 Mac 畫不出網頁（Safari 也是空白），網頁要用 `web:<檔名>` 讓網頁自己出圖來檢查。
  - 檢查（`mac.yml`）：`checks` 選要跑哪幾組，`app_run` 用某次執行建好的 App，不重新建置。`mac_check_source.py` 在本機開一個假的書源網站（小說、漫畫、有聲書，其中一章故意缺）。`press:<名稱>` 用真的滑鼠點有那個名稱的東西，`labels:<檔名>` 寫下 VoiceOver 會讀到的內容，沒有名稱的按鈕標 `??`。
  - 沒有實測：真的從 iCloud 讀到 Pro、觸控板的慣性捲動、macOS 14 到 26。發行版沒有 `GoogleService-Info.plist` 時，帳號和回饋中心不顯示。

## 新引擎頁面層怎麼進 Mac（2026-12-14 定案）

我和 Gemini 各自出了一份方案，合併如下。

- 兩份一致的：只留一條排版路徑，Mac 不另外直接呼叫 YueduCoreText；閱讀位置一律是 (spineIndex, charOffset)；值型別（章節狀態、`BrowserChapterLayout`、排版設定、圖片快取）先拆成獨立檔；四個沒有 UIKit 的小檔直接進 Mac；`FootnoteStore` 讀舊排版樹的那段留在 iOS。
- 採納 Gemini 的：全書進度其實由舊引擎算（`totalProgress`、`contentMetrics`、`position(forProgress:)` 都轉給它，靠每章位元組大小和 YueduCoreText 的 `ReaderContentUnitMap`）。所以進度計算要從 `CoreTextPageEngine` 抽出來兩邊共用；只給 Mac 一個什麼都不做的舊引擎，進度會壞。
- 不採納的：
  - Gemini 推薦把每章排版的狀態機搬進一個新類別、iOS 引擎改成委派給它。這是重新接線，不是搬檔，沒辦法像書架拆檔那樣逐行核對，所以先做兩邊都需要的步驟，再用 Mac 編譯器重量。剩下的錯誤如果能在原地少量處理，就維持一個類別。
  - Gemini 替 Mac 另寫的翻頁函式（`positionAfter`／`positionBefore`）。那會是第二套翻頁邏輯。翻頁走既有的 `PagePositionWalking`；它指出的「往回翻進還沒排好的上一章會落在第 1 頁」如果屬實，iOS 也有，就在共用路徑修。
- Mac 上新引擎不收的章節，不用 forced 模式：forced 會硬排不支援的章節。Mac 的做法是 admission 判定要交給舊引擎時，發出一頁終端佔位頁，用自己的原因和五種語言的文案（不是現在的「章節載入失敗」）。
- 步驟（每一步 iOS 都照常建置、跑引擎測試）：拆值型別 → 小檔進 Mac → `FootnoteStore` 拆檔 → 抽出全書進度 → 舊引擎改成協定，牽涉舊型別的成員（`layouts`、`pageViewController`）放 iOS 專屬部分 → 頁面控制器和連續捲動移到 iOS 專屬檔 → 重量。
- 第一張 Mac 頁面畫出來之前，先修 NSImage 依 DPI 縮小插圖的問題，不然插圖大小會讓分頁跑掉。
