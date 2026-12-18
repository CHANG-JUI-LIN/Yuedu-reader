# 1-9b／1-9c：公式、向量 SVG 與嵌入元素

PLAN 1-9b（MathML、有向量內容的 SVG）與 1-9c（`iframe`、`object`、`embed`、`canvas`、有 `controls` 的 `audio`）的做法。2026-12-18 定稿：我和 Gemini 各出一份方案（Gemini 只拿到 PLAN 原文與必要背景），由我合併。

## 結論

- 套件不畫公式、不開 WebView。評估章節時，套件把要外部畫的元素列成清單；App 在主執行緒先畫成圖，放進排版用的圖片庫；之後在背景排版，用合成的圖片鍵同步取圖。這和背景圖、`<video>` 占位圖走同一條路徑。
- 每個被換成圖的元素在原文裡都佔 1 個 U+FFFC。畫成功、畫失敗、或者沒畫（`pictureOffsets` 用空的圖片庫）都一樣，閱讀位置不會因此移動。
- 1-9c 照舊引擎的規則一條一條搬：`audio[controls]` 和 `<video>` 一樣用播放器；`iframe` 直接指向影片時是影片，可嵌入的網頁用網頁嵌入，其他顯示後備內容；`type` 不是圖片的 `object` 顯示「不支援的互動內容」占位；`embed`、`canvas` 顯示裡面的後備內容。

## 套件（YueduCoreText）

1. `BrowserLayoutConfig.supportedExternalEmbeds: Set<BrowserExternalEmbedKind>`，可選 `.mathML`、`.vectorSVG`，預設空集合。空集合時准入照舊拒收，其他使用套件的 App 行為不變。Yuedu 兩種都打開。准入結果和需求清單都看它，所以它算在 `CascadeInputs` 裡：`accepts`／`rebound(to:)` 遇到不同的值就不沿用舊的評估。
2. `SwiftSoupHTMLSemanticAdapter.snapshot` 對 `math` 和向量 `svg`（`svgRenderability == .unsupportedVector`）多存一份序列化標記。只有這兩種元素存，DOM 快照本來就在這一處建立。`HTMLDOMElementSnapshot` 的屬性名是轉成小寫的，所以標記一定要從 SwiftSoup 的 `Element` 序列化，不能從快照拼。動手前先寫套件測試，確認 `viewBox`、`linearGradient`、`m:math` 前綴、自閉合標籤序列化後不變形。舊引擎從自己的語法樹序列化，用 `localName` 去掉 `m:` 前綴（`MathMLRendering.swift` 的 `MathMLSerializer`），新的轉換器照這個做法。快照加欄位會撐大樣式結構：先單獨推一次 CI 跑 `NestingStackTests`，過了才疊其他改動。
3. `BrowserChapterEvaluation.externalRenderRequests: [BrowserExternalRenderRequest]`，和 `backgroundImageSources` 並列，跳過隱藏的元素。每筆需求包含：
   - `sourceKey`：合成鍵，由種類、標記、字級和文字顏色的雜湊組成，例如 `browser-embed:math:<雜湊>`。App 的圖片庫每章一份（`BrowserLayoutImageStore` 在 `layoutBrowserChapter`／`prepareScrollChapter` 各建一個），本來就不會跨章相撞；用內容雜湊是為了同一章相同的公式只畫一次，而且換主題色時鍵跟著變，不會拿到舊顏色的圖；
   - `kind`、`markup`；
   - 層疊後的 `fontSize` 與文字顏色；
   - `usesThemeTextColor`：文字顏色是否就是版面的主題文字色；
   - 行內或區塊（`<math display="block">` 或 `display: block`）；
   - 替代文字：MathML 取 `alttext`、`aria-label`；SVG 取 `aria-label`、`<title>`，`aria-hidden` 時不設；
   - 作者寫的寬高提示。

   `rebound(to:)` 原樣帶過去。
4. `BrowserLayoutSemanticContent.prepareMedia` 把這些元素換成 `img`，`src` 設成合成鍵、`alt` 設成替代文字、子節點清空，做法和 `<video>` 相同。圖片庫裡沒有這張圖時，畫同大小的占位圖，原文照樣佔 1 個字元。
5. 行內公式的基線：`HTMLLayoutDocument` 加一個 `imageBaseline: (String) -> CGFloat?`，傳回「基線以下佔圖高的比例」。行內圖照這個比例分配 ascent 和 descent；縮小後比例不變。傳回 nil 時照一般圖片坐在基線上。
6. VoiceOver：`DisplayList.spokenText` 在圖片字元的位置念替代文字，不改原文。聽書照舊用原文。
7. `audio[controls]`：沿用 `<video>` 那段，登記 `EPUBMediaAttachment(kind: .audio)`，畫播放器條。准入拿掉 `audio[controls]`。動手前先確認 App 的頁面視圖點 `.audio` 附件真的會開播放器。`iframe`／`object`／`embed`／`canvas` 照上面的規則處理後，從准入拒收清單拿掉。

**分兩步發：** 套件先發一版（旗標預設空，用假圖測，其他使用者行為完全不變），App 接線另外一個提交。1-9c 的 `audio[controls]` 再另外一步。

## App（Yuedu-reader）

1. `BrowserExternalEmbedPreparer`（`ReaderCore/BrowserLayout/`）：`layoutBrowserChapter` 和 `prepareScrollChapter` 在 `loadBackgroundImages` 之後呼叫同一個 `prepare(requests:…)`，所以分頁和捲動結果一致。畫好的圖和基線比例一起放進 `BrowserLayoutImageStore`：同一筆資料，兩個 closure 從同一處讀。
2. MathML 照舊引擎：MathML 轉 LaTeX，再用 iosMath 畫。舊轉換器綁在舊引擎的 AST 上，要改成吃標記字串。JS 轉換器現在是 `queue.sync`，改成在它自己的佇列上非同步呼叫，不在主執行緒等。
3. 向量 SVG 用一個重複使用的離屏 `WKWebView`，排隊一張一張畫：不執行網頁 JS、不連網、背景透明，`currentColor` 用元素的文字顏色。舊引擎的 `ReviewCardRaster.image(svg:)` 已經是這套，整理成可重複使用的元件。
4. 去重與快取：快取鍵是種類、標記雜湊、字級、顏色、寬度與螢幕倍率。同一章 20 個相同公式只畫一次。
5. 失敗：記 `AppLogger`（章節、節點、階段、截短的內容），畫 `[替代文字]` 或 `[公式]` 的占位圖，原文仍佔 1 個字元。整章不會因此變成錯誤頁。不另做第二條渲染路徑：iosMath 失敗時不改用 WebView，先看實際失敗率再決定。
6. 每一步都檢查 `Task.isCancelled` 和 `isCurrentWork(generation)`。
7. 深色模式：分頁模式切主題時不重排，只換文字色；點陣化的公式和 SVG 不會跟著換，會變成深底黑字。章節排版時記下有沒有用主題文字色的外部圖；切主題時只重排這些章。
8. Mac：iosMath 只支援 UIKit。原本打算 Mac 版用失敗占位圖；實作時 Mac 版不宣告支援（`supportedExternalEmbeds` 只在 iOS 設定），所以有公式或向量 SVG 的章節在 Mac 上照准入規則顯示「目前無法在 Mac 上顯示這一章」（`Reader.ChapterNotOnMac`）。Mac 版要畫這兩種圖是另一步（PLAN 1-9b 的後續）。

## 和 Gemini 方案的比較

**兩份一致：**
- 套件不碰 iosMath 和 WebView，評估時列需求、App 先畫；
- 合成 `img` 鍵、1 個 U+FFFC 的不變量；
- 分頁和捲動共用同一個準備入口；
- 失敗只影響單一元素，記 log，不做兜底的第二條路徑；
- `audio[controls]` 沿用 `<video>`。

**採納 Gemini 的：**
- 准入由宿主宣告支援（`supportedExternalEmbeds`，預設空），公開套件的其他使用者行為不變；
- 分頁模式深色切換的黑字問題，以及只重排有主題色外部圖的章；
- 替代文字的優先順序（SVG 的 `aria-hidden`、`role="presentation"` 不念）；
- JS 轉換器改成非同步；
- 單一 WebView 排隊使用。

**不採納的：**
- **另開 `renderedEmbeds: [Int: BrowserRenderedEmbed]` 傳給排版。** 理由：App 已經有「排版前放進圖片庫、排版時同步取」的路徑（背景圖），圖再走一條就是同一件事兩條路。改成圖照舊走 `imageLoader`，只多一個讀同一份圖片庫的 `imageBaseline`。Gemini 擔心兩份快取不同步：基線比例和圖存在同一筆資料裡，不會分開。
- **失敗占位圖由套件內建。** 理由：套件已經有 `MediaPlaceholderRenderer`；失敗占位的文字（替代文字、本地化的「公式」）屬於 App，由 App 畫好放進圖片庫。套件只在完全沒拿到圖時畫無字的同尺寸占位。

## 動手前已核實

- 舊引擎規則：`HTMLStyledASTRenderableNodeConverter` 的 `math`、`audio`／`video`、`iframe`、`object` 分支，見上面的 1-9c 規則；`embed`、`canvas` 沒有分支，畫子節點。
- DOM 快照建立處：`SwiftSoupHTMLSemanticAdapter.snapshot`；`svgRenderability` 也在那裡算。
- App 的圖片預載：`BrowserLayoutPageEngine.loadBackgroundImages`，分頁在 `layoutBrowserChapter`、捲動在 `prepareScrollChapter`，都在建排版 owner 之前。
- 主題切換：`applyThemeChange` 在分頁模式只呼叫 `evictAllDisplayLists()`。
- 點圖片：分頁（`BrowserLayoutPageView.routeTap`）和捲動（`BrowserScrollTileCell.onImageTap`）點到任何圖片項目都開圖片預覽。公式和 SVG 畫成圖後一樣能點開放大，保留，不另外排除。
- 行內圖片已有 `AtomicInline.descent`（直排時用來置中），基線比例在建 `AtomicInline` 時換算成 `descent` 即可；`DisplayImageItem` 已有 `alt`。

## 還要查的

- `BrowserPageGeometry.rects` 和複製跨過 U+FFFC 的行為。
- `object data="…svg"` 的實際語料用法。

## 驗收

- 套件測試：
  - `supportedExternalEmbeds` 開和關時的准入；
  - 需求清單內容，以及 `rebound` 後保留；
  - 有圖、占位、空圖片庫三種情況下，原文與 `pictureOffsets` 完全相同；
  - 基線比例 0、0.25、0.5，縮小後比例仍成立；
  - `spokenText`；
  - `audio[controls]` 的附件。
- App 測試：
  - 轉換器（命名空間前綴、`mtable`、壞掉的 MathML 會記 log）；
  - 去重；
  - 取消；
  - 分頁與捲動一致；
  - 分頁模式切深色後公式換色。
- 量測：語料（36 本）和使用者的 EPUB 資料夾都沒有公式、向量 SVG、`iframe`／`object`／`embed`／`canvas` 或有 `controls` 的 `audio`（2026-12-18 掃過；語料裡的 `<svg>` 只有鬼吹燈（book-c0e3d541）的 10 個空 `<svg>`：沒有可畫的內容也沒有圖，引擎照舊自己處理，不送給 App 畫），所以語料分數不會動，證據只能來自測試書：行內與區塊公式、多色與 `currentColor` 的 SVG、`audio controls`、四種 `iframe`／`object`。先在舊引擎量「改前」分數，門檻是不低於舊引擎。這一步排在 Q2（參考頁改系統字型並重定基準）之後，測試書才不用量兩次。

## 結果（1-9b，2026-12-18）

- 套件 0.39.0（發佈）：公式與向量 SVG 當成外部圖片排版；`supportedExternalEmbeds` 預設空時，App 測試語料 13,841 章在三種頁面尺寸（41,523 個版面）和 0.38.0 每頁相同。
- App `6e11c915`：iOS 宣告支援兩種；公式 MathML → LaTeX → iosMath，SVG 插入文字顏色後用 WebKit 畫；分頁與捲動共用同一份圖；換主題時只重排用到主題文字色的章。
- 測試書（scorer 5）：S030 公式 53.7（舊引擎）→ 66.6（新引擎），S031 向量 SVG 61.4（舊引擎）→ 91.1（新引擎），log 沒有 `[MathEmbed]`／`[SVGEmbed]`（run `s5-embeds-before` → `s5-gaps`）。還差的見 GAPS S030、S031。
- 沒做的驗證：在 App 裡切淺色／深色看公式換色（模擬器面板的使用權沒有人回應），只有單元測試 `themeChangeRedrawsAFormula` 比對淺色與深色的像素。

