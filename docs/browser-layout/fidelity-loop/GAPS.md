---
title: 渲染相似度的已知差距
updated: 2026-12-18
tags: [yuedu, browser-layout, fidelity-loop]
---

# 已知差距

[首頁](README.md) · [目標](GOAL.md) · [量法](ORACLE.md)

相似度量測找到、還沒修的差距。分數都來自基線 `baseline-2026-09-30`（[報告](reports/baseline-2026-09-30.md)），記分板在[首頁](README.md)。除了 S001，每一項的「假設的根因」都還沒在程式碼裡確認過，動手前先確認；症狀從 2026-10-25 起都已經用測試書重現（見下一段）。編號是 loop 時期的切片編號，留著方便對照 git 紀錄。

**每一項都有一本只重現它的測試書**（`scripts/fidelity/fixtures/gaps/`，2026-10-25）：修的時候先量測試書，分數升到接近 100、回退原因消失，再回頭量真書，不用再去找書。`bash scripts/fidelity/measure.sh --corpus corpus-gaps.json --books <id>`（要和第一次的結果比，照 [README](README.md) 用同一台模擬器）；怎麼加新的測試書見 [ORACLE.md](ORACLE.md)「測試書語料」。第一次量（run `gaps-2026-10-25`：iPhone 18 Pro Max／iOS 27.0、main `f05898d4` 加未提交改動、YueduCoreText 0.10.0）11 本都重現了對應的差距，分數寫在每一項底下；4 本過 80 不代表沒問題，它們的差距在畫面分或少數字上。

## 卡住沒過的五本

### S001 — 深色模式的 `@media` 被當成版面相關，整章回退（ai-glossary 75.2）
- 測試書：[`s001a-dark-media-query`](../../../scripts/fidelity/fixtures/gaps/S001a-dark-media-query/)（`gaps-2026-10-25`：84.7，回退 media-queries）
- 測試書：[`s001b-ordered-list-markers`](../../../scripts/fidelity/fixtures/gaps/S001b-ordered-list-markers/)（`gaps-2026-10-25`：88.4，走新引擎但 1–6 編號全部沒畫，畫面分 66.1；另外扣的 font-size 是 `<h2>`，屬於 S011）
- 依據：回退原因 media-queries 共 16 章，全部是 ai-glossary，沒有任何一章走新引擎
- 代表章節：ai-glossary:1、ai-glossary:3、ai-glossary:8
- 根因：`BrowserLayoutCapabilityScanner.cssContainsMediaQuery` 看到任何 `@media` 就拒絕。這本書的樣式表只有一個 `@media (prefers-color-scheme: dark)`，裡面只改顏色；`CSSParser` 已經把這種區塊分流成 `isDarkMedia` 規則，不影響版面
- 有一份做到一半的修正：loop 第 3 次的候選（8 個檔：只放行獨立的配色查詢，加上通用的 letter-spacing 修正——依最終字級解析 em／rem／px／pt、繼承絕對長度、行尾不多算字距），收在 `refs/archive/fidelity-S001-attempt3`。它讓 ai-glossary 75.2 → 97.7、16 章全走新引擎，其他書不變；**但走新引擎後 ai-glossary:15 的有序清單 1–6 編號不見了**（WebView 和基線都看得到）。要先讓新引擎畫出通用的有序清單 marker，再用這份候選
- 這本書還用了 `max-width: 42em`、`min-height: 100vh`、`linear-gradient`；走新引擎後要再看一次

### S002 — 行內盒的左右 margin 沒有佔位（mahabharata 78.5）
- 測試書：[`s002-inline-margin`](../../../scripts/fidelity/fixtures/gaps/S002-inline-margin/)（`gaps-2026-10-25`：61.7，左右 margin 完全沒佔位；line-break、indent、inline-size、line-count 都扣分）
- 依據：inline-start 5.8、line-count 5.3、inline-size 4.9、line-break 4.5（每本書的分數點數）；mahabharata 16 章全走新引擎
- 代表章節：mahabharata:1118、mahabharata:447
- 假設的根因：`span.lin { margin-left: 5em }`、`span.num { margin-left: 2em; margin-right: 1em }`。WebKit 把行內盒的水平 margin 算進行內排版，詩行因此縮排並多折一行（對照組 341 行，我們 192 行）；我們沒有把它算進去。章節的結構是 `<body>` 底下直接放 `<span>…</span><br/>`。padding、border 是同一條規則，一起確認
- 完成的樣子：mahabharata ≥ 80，行數和對照組一致
- **2026-12-16：YueduCoreText 0.34.0 修好。** 行內盒的左右 margin 在行上佔位、不畫東西；padding、border 在縮成內容寬（浮動、inline-block、首字下沉）和 flex 最小寬裡照佔的寬算（原本量成 U+FFFC 的字形）；盒子邊緣在字中間、或在不換行的文字裡，不開斷行點。Mahabharata 78.8 → 99.0（dev 80.6 → 99.2，holdout 75.8 → 98.7），其他 35 本分數不變（只有 game-designer:58 降 0.1：有 margin 的行內盒現在佔位，46 段字右移 1.9–3.8 點；對照 WebKit，有一段更接近（43 → 45.5，WebKit 48）、有一段更遠（63.1 → 65.0，WebKit 64），其他的本來就差約 28 點，原因沒查）。測試書 61.4 → 81.9：margin 的位置和 WebKit 一樣（第一行 x 42、續行 93），剩下的是斷行——見下一條
- 還沒做：負的 margin 當 0；沒有內容的行內盒，它的 margin 不佔位；寬度 0 的文字片段可能和旁邊比它高的圖分在兩頁
- 量法的問題（2026-12-18 已解決，見下一條）：ORACLE.md 的 WebKit 樣式把根元素設成 `font-family: "PingFang SC"`，但引擎從 2026-10-06（套件 `818552c`）起，沒有作者字型的西文用系統字型（SF）。所以沒指定字型的英文，WebKit 用 PingFang 的西文、我們用 SF，寬度不同。測試書的 "The river kept its counsel" 在 WebKit 是 200.14 點、可用寬 197，所以折行；SF 放得下。Mahabharata 的 CSS 也沒有字型，但它的行很短，不受影響

### S003 — 根元素 `html` 的背景沒有鋪到整個畫面（kusamakura 65.3）
- 測試書：[`s003-root-background`](../../../scripts/fidelity/fixtures/gaps/S003-root-background/)（`gaps-2026-10-25`：85.1，`html` 的背景整頁都沒畫，畫面分 71.7；另外扣的 font-size 是 `<h2>`，屬於 S011）
- 依據：paint:other 14.7；kusamakura 走新引擎的 13 章平均不到 70
- 代表章節：kusamakura:3、kusamakura:8
- 假設的根因：`html { background-color: #fff4e7 }`。CSS 規定根元素的背景畫在整個 canvas 上；整頁背景目前看起來只從 `body` 取
- 完成的樣子：這 13 章的 paint:other 降到 3 以下
- 狀態：2026-11-22 完成（套件 0.29.0）：`html` 的背景是整頁背景，`body` 的只在 `html` 沒有時才取代它。測試書 85.9 → 98.8。草枕內文在 scorer 2 下 98–99（視覺分只剩不到 0.1% 的格子在比，不再有權重）

### S004 — 根元素 `html` 自己的盒子沒有生效（margin、padding、max-height／max-width）
- 測試書：[`s004-root-box-vertical`](../../../scripts/fidelity/fixtures/gaps/S004-root-box-vertical/)（`gaps-2026-10-25`：61.0，欄長沒有被 `max-height: 28em` 限制、也沒有上下置中；line-break 13.8、inline-start 11.5）
- 依據：line-break 5.2、inline-start 5.0、inline-size 3.1；kusamakura
- 代表章節：kusamakura:3、kusamakura:8
- 假設的根因：`html { margin: auto 1em; padding: 1em 0; max-height: 28em; font-size: 14pt }`。直排時 `max-height` 把每一行限制在 28em，上下的 auto margin 讓它置中；我們把字排滿整個高度。橫排版本的樣式表用的是 `max-width: 28em`，同一條規則
- 完成的樣子：每行字數和對照組一致；kusamakura 走新引擎的章節 ≥ 80
- 狀態：2026-11-22 完成（套件 0.28.0）。測試書 61.0 → 82.6（排版 99.5）；kusamakura 走新引擎的 14 章 81–84。測試書剩下的扣分在視覺（背景），和 S003、S014 是同一類，不是盒子

### S005 — 直排章節只要有圖就整章回退（redchamber-vertical 76.6、kusamakura）
- 測試書：[`s005-vertical-images`](../../../scripts/fidelity/fixtures/gaps/S005-vertical-images/)（`gaps-2026-10-25`：66.1，行內記號（第 1 章）和區塊圖／行內區塊裡的圖（第 2 章）都讓整章回退 vertical-writing-mode）
- 依據：回退原因 vertical-writing-mode 共 16 章（redchamber-vertical 14 章、kusamakura 2 章），平均 71.5
- 代表章節：redchamber-vertical:51、redchamber-vertical:8、kusamakura:0
- 假設的根因：`VerticalTextSupport.accepts` 遇到 `img` 就拒絕。redchamber-vertical 的圖是一個字大小的行內標記（17×17 的 gif，一章幾十到幾百個）；kusamakura:0 是區塊圖和 `inline-block` 裡的圖
- 做法：這是新的排版能力，先寫設計（行內圖在欄裡怎麼定位和佔行長、區塊圖、哪些情況繼續回退），再分步做。先做行內圖
- 完成的樣子：redchamber-vertical 的章節走新引擎，這本書 ≥ 80

### S006 — 表格排版（georgia 58.3）
- 測試書：[`s006-table`](../../../scripts/fidelity/fixtures/gaps/S006-table/)（`gaps-2026-10-25`：37.0，回退 table；舊引擎畫成圖，missing-text 76.5）
- 依據：回退原因 table 共 12 章（georgia 全書、hongwu 2 章、orv 9 章）
- 代表章節：georgia:0、hongwu:43、orv:13
- 假設的根因：新引擎沒有表格排版，`table`／`tr`／`td` 一出現就回退；舊引擎把整張表畫成一張圖
- 做法：先寫設計（支援的子集：固定與自動欄寬、`colspan`／`rowspan`、邊框模型；不支援時照舊回退），再分步做。orv 的章節同時還有 flex／grid，表格做完它們仍會回退
- 注意：舊引擎畫成圖的表格，量法看不到裡面的字（見下面「雜訊」），所以這些章節現在的分數偏低。走新引擎之後才量得到真正的差距
- 完成的樣子：georgia 走新引擎而且 ≥ 80
- **2026-12-17：YueduCoreText 0.35.0 起測試書走新引擎**，36.6 → 85.9（run `tables-final` 對 `tables-before3`）。剩下的差距在欄寬，不是字型：`table-layout: fixed` 沒做（WebKit 三欄各 116，引擎 71／67／212）；欄寬不夠分時，WebKit 先給每欄最小寬，剩下的照各欄最大寬的比例分（WebKit 100／148，引擎 117／131）

## 已過關的書裡看得見的缺陷

### S007 — 帶 `:link` 的選擇器整條被丟掉
- 測試書：[`s007-link-pseudo-class`](../../../scripts/fidelity/fixtures/gaps/S007-link-pseudo-class/)（`gaps-2026-10-25`：88.9，根因確認：連結字級 WebKit 20.4、我們 19.13，註腳裡 17.34 對 16.26，正好是 1.2em 對 1.125em；所在的行跟著移，line-break 9.7）
- 依據：font-size 5.1 與邊框位移；hail-mary:40（85.7，全書其他章節接近 100）
- 假設的根因：`.pcalibre4:link { font-size: 1.2em }`。`CSSParser.parseComponent` 遇到 `:first-child`、`:first-of-type` 以外的偽類就放棄整條規則，所以連結拿到的是另一條規則的 1.125em。未造訪的連結（`a[href]`）符合 `:link`；`:visited`、`:hover`、`:active`、`:focus` 在靜態排版裡不成立
- 完成的樣子：hail-mary:40 的 font-size 扣分歸零

### S008 — HTML 的 `dir` 屬性沒有決定區塊的方向
- 測試書：[`s008-dir-attribute`](../../../scripts/fidelity/fixtures/gaps/S008-dir-attribute/)（`gaps-2026-10-25`：67.1，整塊照由左至右排：行從左邊開始、短行和行內圖靠左，畫面分 27.8）
- 依據：image-position、inline-start、indent 與畫面分；israelsailing:1（44.8）
- 假設的根因：`<div dir="rtl">`。行應該從右邊開始、行內圖靠右；我們當成由左至右。這本書其他章節同樣寫了 `dir="rtl"`，但段落另外有 `text-align: right`，所以分數是 94–100；這一頁只靠 `dir`
- 完成的樣子：israelsailing:1 ≥ 85
- 修法（套件 0.38.0）：`direction` 與 HTML `dir` 屬性（`rtl`、`ltr`；`auto` 沿用繼承的方向）讓橫排區塊的行由右至左：文字照段落方向排（以英文或數字開頭的行也從右邊讀起），行內各段從右邊接下去；`start`、兩端對齊段落的最後一行和沒寫 `text-align` 的行靠右，`text-indent` 在右邊，行尾空白不佔位。元素的方向在套用它自己的宣告之前就決定，所以邏輯方向的邊（UA 的清單縮排與 `dd` 邊距、作者的 `margin-inline-*`／`padding-inline-*`／`border-inline-*`、行內盒的起訖邊）都跟著方向走；清單編號在右側、由右讀起（`1.` 的句點朝向內文）；比容器窄的區塊靠右；絕對定位的盒子保留自己的位置。直排章節不理會 `direction` 與 `dir`
- 量測才抓到的：段落是 RTL 時，英文字旁邊的行內盒左側邊距會讓那段字量成 0 寬（引擎綁邊距用的 U+2060 在英文那個 run 裡，CoreText 的游標取到另一側）。只在 RTL 段落改成取 run 的邊緣；第一版不分段落方向，語料 11 章（sherlock 等，收掉的空白旁邊）因此往遠離 WebKit 的方向動了最多 0.17，已收回
- 結果：測試書第 1 章 67.5 → 92.2、第 2 章 80.8 → 96.4（run `gaps-0380b` 對 `gaps-0370d`）；israelsailing 第 1 章（版權頁）38.2 → 99.5，同書其他 10 章（原本靠 `text-align: right` 已有 93–99）各升 0.2–1.2；語料其他 556 章分數不變、567 章全走新引擎，平均 95.480 → 95.598（run `release-0380b` 對 `release-0370d`）。分頁普查 41,523 個版面：israelsailing 33 個幾何變動（頁數不變），另外只有 guimi 第 502 章第 0 頁（S029 的強制換行）
- 沒修、記下來的：混合方向的片語不跨段重排（每段的字由 Core Text 排序；israelsailing 版權頁的「-CC 2.5」WebKit 排成「CC– 2.5」）；表格的欄序不跟著方向反過來；行內盒自己寫了 `dir` 不開新的雙向嵌入，起訖邊跟段落方向；`dir="auto"` 沿用繼承的方向
- 狀態：**已修好**（套件 0.38.0，2026-12-18 發佈，App 釘這版）

### S009 — float 容器裡的圖片，百分比寬度算成一半
- 測試書：[`s009-float-percentage-image`](../../../scripts/fidelity/fixtures/gaps/S009-float-percentage-image/)（`gaps-2026-10-25`：65.5，根因的前半確認：圖寬 74.4pt，WebKit 148.8pt，剛好一半。另外看到：圖說 `<p class="caption">` 被排到圖的右邊，WebKit 在圖下方，還沒查）
- 依據：image-size 與 paint:image 33.7；quanzhi:418（79.4）
- 假設的根因：`<div class="ctleft">`（float，寬度是 body 的一半）裡的 `<img width="85%">`。WebKit 的圖寬 152.4（容器 179.3 的 85%）；我們是 76.2，剛好一半，像是容器的百分比被多套了一次
- 完成的樣子：兩張圖的寬度和對照組相差 2pt 以內
- **2026-10-31：YueduCoreText PR #3–#15 一起合併後修好。** 測試書 65.5 → 99.7（run `prcheck2-after-gaps`，整合分支；套件 0.10.1 加這些 PR）

### S010 — 首字放大這類非圖片的 float 需要 shrink-to-fit 寬度
- 測試書：[`s010-drop-cap-float`](../../../scripts/fidelity/fixtures/gaps/S010-drop-cap-float/)（`gaps-2026-10-25`：75.6，回退 float）
- 依據：回退原因 float 共 26 章（the-deal 13、harry-potter 12、orv 1），平均 85.4
- 代表章節：the-deal:12、harry-potter:100
- 假設的根因：`float: left; font-size: 3em; line-height: 100%` 的 `<span>`，寬度是 auto。`validateFloats` 對非 replaced、`width: auto` 的 float 一律拒絕，因為還沒有 shrink-to-fit（CSS 2.1 §10.3.5）。只含行內文字的 float，寬度就是它的 max-content 寬度
- 完成的樣子：這 26 章走新引擎，而且 the-deal、harry-potter 的分數不下降
- **2026-10-31：YueduCoreText PR #7（float 的 shrink-to-fit）修好。** 測試書改走新引擎，75.6 → 91.3；基線裡 the-deal 走新引擎的章節 3 → 16、harry-potter 4 → 16（run `prcheck2-after-base`）。the-deal 的聊天章節因此改走新引擎，接著暴露出 S012

### S011 — UA 預設的標題字級用 16 算，沒有跟著根字級
- 測試書：沒有單獨的一本；`s001b-ordered-list-markers`、`s003-root-background` 的 `<h2>` 都重現了（`gaps-2026-10-25`：這兩本各自扣的 font-size 就是它）
- 依據：`<h2>` 在 WebKit 是 25.5（1.5 × 17），我們是 24（1.5 × 16）；sherlock:21 的標題 34 對 32 是同一個比例（2em）
- 假設的根因：標題的 UA 字級（h1 2em、h2 1.5em…）是對 16 的預設字級解析，而不是對根元素的字級（閱讀設定給的 17）。如果成立，App 裡讀者調大字級時，標題不會跟著等比例變大；沒有在 App 裡確認過
- 完成的樣子：上面兩本測試書的 font-size 扣分歸零；sherlock:21 標題 34

### S012 — 行內盒裡的區塊整塊消失；聊天泡泡（inline-block）畫不出外形
- 測試書：[`s012-block-in-inline`](../../../scripts/fidelity/fixtures/gaps/S012-block-in-inline/)（`fix-before-gaps`，套件 0.10.1：48.2，470 字只對上 297；`fix-after-gaps`，整合分支 `5fb62a4`：66.9，470 字全部對上，剩下的扣分是泡泡背景沒畫，background 57.4）
- 依據：the-deal 的聊天章節（第 7、11、12、22、23、32、35、38 章，共 65 個泡泡）、orv:5（16 個）。S010 修好後這些章節改走新引擎：the-deal:12 少 456 字、the-deal:23 少 154 字
- 根因（已確認）：`BoxTreeBuilder.collectInline` 遇到行內盒裡的區塊子元素就跳過，區塊和裡面的字全部丟掉，從套件 0.3.0 就是這樣。`5fb62a4` 照 CSS 2.1 §9.2.1.1 把行內盒拆開；同一條規則也修了「容器最後一個區塊後面的行內文字，從容器頂端開始排、壓在第一個區塊上」。hongwu:11 的章標題因此對齊 WebKit（首圖 y：295.9 → 340.1，WebKit 340.0）
- 還沒做：inline-block 是不可拆的原子盒（CSS 2.1 §9.2.2），引擎還沒有這種排版，泡泡被當成行內盒拆開，所以背景、圓角、內距都沒畫。the-deal:12 因此是 74.0（版面 99.5、畫面 48.5），低於 0.10.1 走舊引擎時的 82.1（版面 87.2、畫面 76.9）；the-deal:23 是 91.6，高於舊引擎的 85.2；orv:5 是 91.6，舊引擎 74.2。the-deal 另外 6 章聊天章節不在抽樣裡，沒有量過
- 完成的樣子：測試書的 background 扣分歸零；the-deal:12 ≥ 82.1
- **2026-11-01：整合分支 `2910434` 修好（還沒發佈成套件版本）。** inline-block 照 §9.2.2 做成原子盒：自己排版、寬度 auto 時 shrink-to-fit、坐在最後一行的基線上；放得進一頁就整個換頁，比一頁高才在它自己的行之間分頁；捲動模式只在它那一行要排字時才排它。測試書 66.9 → 97.4、the-deal:12 74.0 → 99.3、the-deal:23 91.6 → 99.4（run `ib-after-gaps`、`ib-after-base`，對 `fix-after-*`）；orv:5 的泡泡同時是 float，走 float 的路，沒變。其他新引擎章節變動都在 0.3 以內
- 還沒做：`vertical-align` 只支援相對基線的位移，`middle`／`top`／`bottom` 還沒有（語料裡沒有 inline-block 用到）；shrink-to-fit 沒有 min-content 下限（CSS 會讓放不進一行、又不能斷開的內容把泡泡撐得比容器寬；我們的泡泡最寬就是行寬）；直排章節裡有非圖片的 inline-block 時整章交給舊引擎

### S014 — 整頁背景圖一律被當成 `cover`
- 測試書：[`s014-root-background-image`](../../../scripts/fidelity/fixtures/gaps/S014-root-background-image/)（還沒量；量法自己畫整頁背景時只畫一格，見下面）
- 依據：使用者回報（2026-11-21，三國演義注評版「版本說明」頁）：整頁被幾條又粗又糊的黑條蓋住
- 根因（已確認）：`#b { background-image: url(back2.png); background-repeat: repeat-y; background-position: left; background-size: contain }`，圖是 1024×57 的花邊。套件裡畫整頁背景的四個地方（分頁 `injectBodyBackground`、整批分頁、整章文件、捲動宿主用的 `BrowserPageBackground.imageRect`）都呼叫 `coverRect` 而沒帶模式，等於一律 `cover`；`background-repeat` 解析了但沒有任何地方讀。57 點高的圖被放大約 15 倍去蓋滿頁高。另外兩個同源的錯：`cover` 溢出的那一軸一律貼齊起點（寫 `center` 也不置中）；`background-size` 等屬性寫在 `background-image` 前面時整個被丟掉
- 修法：套件分支 `background-geometry`。新增 `BackgroundImageGeometry`，照 CSS Backgrounds 3 §3 算第一格的大小與位置、兩軸各自是否重複；四個地方都改走它。`background-size` 支援 `auto`／`cover`／`contain`／長度與百分比，`background-position` 支援一到四個值，`background-repeat` 支援 `repeat-x`／`repeat-y` 與兩值寫法，`background` 簡寫會重設沒寫到的屬性。捲動宿主把會重複的圖先合成一頁再貼
- 還沒做：量法（`RenderFidelityOracleTests`，鎖定）畫整頁背景時用的是 `imageRect`，只會畫第一格，所以這本測試書的第 1、2 章現在量不準；要照「改量法」的程序改。直排整章路徑的定位範圍仍是整章而不是一頁（原本就是這樣，沒動）

### S015 — 樣式表裡有 `@media` 就整章回退（S001 的通用解法）
- 測試書：[`s015-media-types-and-width`](../../../scripts/fidelity/fixtures/gaps/S015-media-types-and-width/)（還沒量）；配色查詢見 `s001a-dark-media-query`
- 依據：基線 `phaseout-baseline-ios27-2026-11-21` 回退原因 media-queries 48 章（AI 術語詞典、Yesteryear、Thinking, Fast and Slow）。三本書用到的查詢：`(prefers-color-scheme: dark)`、Kindle 的媒體類型（`amzn-kf8`、`amzn-mobi`、`amzn-et`、`not amzn-kf8`）、`screen and (max-width: 512px)`、`(hover: hover)`
- 根因（已確認）：掃描器看到 `@media` 就拒絕；解析器只留深色區塊，其他區塊整個丟掉，所以光是放行會漏掉手機寬度下該生效的規則
- **2026-11-21：YueduCoreText 0.21.0 修好。** `CSSMediaQuery` 照實際頁面求值；規則解析時保留條件、排版時才過濾（一次解析仍供各種頁面尺寸共用）。AI 術語詞典 81.7 → 97.8、Thinking, Fast and Slow 75.2 → 89.3、Yesteryear 85.6 → 91.2，48 章全部走新引擎，沒有章節下降（run `phaseout-1-1-1-2-after`）
- 還沒做：範圍語法（`width <= 512px`）、`aspect-ratio`、`or` 一律當不符合；`<link media>` 屬性仍只接受空值與 `all`；`@supports` 區塊仍整個丟掉

### S016 — 直排章節因為被覆蓋掉的橫排宣告、`em` 寬度、SVG 封面而回退
- 依據：基線回退原因 vertical-writing-mode 29 章。逐章查的結果：紅樓夢脂評 93 章有 83 章只因為行內小圖 `img { width: 1em }`；ナミヤ雑貨店の奇蹟每一章都因為範本的 `html { writing-mode: horizontal-tb }`（同一個 `<html class="vrtl">` 上被 `.vrtl` 覆蓋），封面頁另外因為 `<svg><image/></svg>`；有 4 章因為 `-webkit-text-combine-upright: all`
- 根因（已確認）：直排准入看的是「有沒有出現過」非 `vertical-rl` 的宣告，不看層疊後誰贏；寬度只收 `auto` 與 px；`svg` 一律拒絕；`-webkit-text-combine-upright` 沒被當成 `text-combine-upright` 的別名
- **2026-11-21：YueduCoreText 0.21.0 修好。** 紅樓夢脂評直排 75.4 → 78.9（16 章全走新引擎）、ナミヤ 36.6 → 57.5（量測時別名還沒修，14 章裡 8 章走新引擎）
- 還沒做：ナミヤ的封面、版權頁在 WebView 是橫排（那幾個檔沒有宣告書寫方向），App 依書的方向排成直排，26–53 分；草枕封面的 `min-width`、float 圖、非圖片的 inline-block 仍回退

### S017 — 有 `<script>` 的章節一律回退
- 依據：全書普查（2026-11-21，12,984 章）回退 679 章，其中 590 章是波西傑克森系列與迷霧之子系列：每章 `<head>` 都掛 `<script src="../Misc/main.js">`，檔案只有 3 個位元組
- 根因（已確認）：准入把 `script` 和 `iframe`、`canvas` 等放在同一條。腳本兩個引擎都不執行，舊引擎直接略過這個元素，回退沒有換到任何東西
- **2026-11-21：YueduCoreText 0.21.0 修好。** `iframe`、`object`、`embed`、`canvas`、`audio` 仍回退。這兩本書不在當時的量測語料裡，還沒量過分數

### S018 — 合併邊框的表格與另外三種表格寫法（S006 的後續）
- 測試書：[`s018-table-collapse-and-shapes`](../../../scripts/fidelity/fixtures/gaps/S018-table-collapse-and-shapes/)（還沒量）
- 依據：全書普查（2026-11-21）回退原因 table 共 64 章：`border-collapse: collapse` 36 章（洪武大帝、Thinking, Fast and Slow、哈利波特、全知讀者視角、全能遊戲設計師、Atomic Habits）、`display: inline-table` 19 章（全能遊戲設計師的聊天氣泡）、沒有表格包著的 `display: table-cell` 10 章（三國演義注評版的 `div.tupian`）、`<colgroup>` 2 章
- 根因（已確認）：表格子集只收分離邊框模型，其餘在准入就拒絕
- **2026-11-21：YueduCoreText 0.22.0 修好。** 合併邊框照 CSS 2.1 §17.6.2：每條格線選一個贏家，置中畫在格線上、每條只畫一次，儲存格各佔一半寬度。匿名表格盒（§17.2.1）、包著一般內容的 inline-table 當行內區塊、`colgroup`／`col` 略過。六本書有表格的 35 章全部改走新引擎、沒有章節下降（run `tables-after` 對 `tables-before`）：洪武大帝 48.8 → 85.6、全能遊戲設計師 60.4 → 94.3、Thinking, Fast and Slow 64.7 → 88.3、哈利波特 66.3 → 89.6、三國演義注評版 67.0 → 89.7、Atomic Habits 65.1 → 87.2。「改之前」偏低有一部分是量法看不到舊引擎畫成圖的表格（見「雜訊」）
- 一併修的既有問題：寫了 `width` 的欄位（年表的 `width: 25%`）在表格寬度不夠時被和其他欄位一起等比例壓縮，日期欄剩一個字寬；儲存格自己的百分比寬度在欄位裡又被套一次
- 還沒做：虛線邊框跨多格時每格各自起算虛線；走新引擎後仍偏低的章節：哈利波特 251（61.8）、洪武大帝 41（70.8），原因還沒查（洪武大帝 43 在 0.35.0 從 67.2 到 88.4，run `tables-final-full`）。`rowspan`、`<caption>`、`<col>` 的寬度與底色 0.35.0 已做，巢狀表格和有列的 inline-table 在 0.36.0（見 S025）
- **0.35.0 測試書第 1 章**（合併邊框）85.9 → 94.1，第 2 章 97.6 不變（run `tables-final` 對 `tables-before3`）

### S019 — 只包著文字的 flex 容器
- 測試書：沒有單獨的一本
- 依據：全書普查回退原因 flex 18 章。全知讀者視角 10 章是 `h3 { display: flex; align-items: flex-start; justify-content: center }`，裡面只有標題文字；全能遊戲設計師 8 章的 flex 也只包文字，但同一批章節還用了 `position: absolute`
- **2026-11-21：YueduCoreText 0.23.0 修好文字這一種。** 容器裡只有文字時是一個 flex 項目（Flexbox §4），等於一個行內區塊照 `justify-content` 擺在行上。全知讀者視角 88.0 → 97.1，16 章全走新引擎（run `flex-after` 對 `flex-before`）
- 還沒做：容器裡有元素（多個項目）仍回退；固定高度容器的交叉軸對齊沒套用；`grid` 不排版

### S022 — 元素自己的背景圖
- 測試書：[`S022-element-backgrounds`](../../../scripts/fidelity/fixtures/gaps/S022-element-backgrounds/)（`s022-before`：72.2）
- 依據：讀程式時發現新引擎只畫整頁（`html`／`body`）的 `background-image`，其他元素的背景圖整個丟掉。語料裡看得到的：Yesteryear 的 `hr.transition`（分隔線只靠一張置中的圖）
- **2026-12-16：YueduCoreText 0.33.0 修好。** 區塊和行內盒的背景圖照 CSS 的大小、位置、重複畫在 padding 盒裡，裁到邊框盒與圓角，畫在背景色之上、邊框之下；跨頁的區塊在分頁處切開，換行的行內盒每一行重新起算。測試書 72.2 → 95.7（run `s022-after`）；全語料 567 章沒有一章下降超過 0.05，27 章上升（run `elem-bg-after` 對 `simcheck-0301`）
- 同一版也改了分頁處的 margin，見「分頁模式」（量測工具只量捲動版面，證據是普查）
- 還沒做：連續（捲動）版面的 `fixed` 背景照元素自己的盒子放；行內盒跨行時圖片每一行重新起算（WebKit 預設是整段接續）；切開的區塊背景高度用近似值；`border-image`

### S023 — 表格儲存格的 `valign` 屬性沒有作用
- 看到的事：book-4c6b296c 的清單表格 `<td valign="top">✓</td>`，打勾那一格照預設垂直置中，比旁邊兩行字的格子往下 11.4 點；WebKit 放在頂端。0.33.0 以前就有，捲動版面也一樣
- 原因（讀程式確認）：HTML 的呈現屬性只有一部分會轉成樣式（`HTMLPresentationalHintExtractor`：`width`、`height`、`align`、`font` 的屬性、`hr`、清單 `type`），`valign` 不在裡面。HTML 規格的〈Rendering〉把 `td`／`th`／`tr`／`tbody` 等的 `valign` 對應到 `vertical-align`
- 狀態：未修

### S024 — 行尾、行首貼著行內盒邊緣的空白
- 測試書：[`S024-inline-edge-spaces`](../../../scripts/fidelity/fixtures/gaps/S024-inline-edge-spaces/)（`edge-before`：97.5）
- 看到的事：S002 的第一版修正讓 harry-potter 的章名圖跑到下一頁：`<br/> <span class="img0"> <img/> </span><br/>`，`.img0` 有 margin。圖前面的空白自己排成一行，留在前一頁，圖去了下一頁。WebKit 把貼著盒子邊緣、在行首或行尾的空白一起拿掉（CSS Text 3 §4.1.2）
- **2026-12-16：YueduCoreText 0.34.0 修好。** 開頭的盒子後面的空白、行尾盒子結束前的空白都拿掉，盒子的 margin、padding、border 跟著文字走；置中、靠右的行照拿掉後的寬度對齊。測試書 97.5 → 98.2；普查裡 harry-potter 橫拿 12 章各少一頁，0.33.0 畫到頁外的 35 段字回到頁內
- 還沒做（codex 審查的建議，記下不擋）：flex 最小寬在 CJK、圖片或 inline-block 旁邊的 margin 照斷行點算（`FlexLayout.swift` 570–574）
- **2026-12-18：量法第 5 版**（使用者選定：參考頁的中日韓字元用蘋方、其他用系統字型，見 [`reports/scorer5-baseline-2026-12-18.md`](reports/scorer5-baseline-2026-12-18.md)）。同一份 0.38.0 程式碼，測試書 81.9 → 98.7（run `s5-gaps`）：WebKit 的西文也用 SF，"The river kept its counsel" 不再折行。剩下的扣分在行首位置與行內盒的邊緣

### S025 — 表格的標題、欄元素、跨列、巢狀表格、有列的 inline-table
- 測試書：[`S025-table-structures`](../../../scripts/fidelity/fixtures/gaps/S025-table-structures/)（`tables-before3`，0.34.0）。一章一種寫法，因為准入是整章判斷：第 1 章欄元素（百分比、長度、`span=2`）71.3；第 2 章表格下方的標題、比表格寬的標題 24.7（舊引擎）；第 3 章跨三列而且比三列高的格子、跨出列群組的 rowspan 35.1（舊引擎）；第 4 章格子裡的表格 26.8（舊引擎）；第 5 章文字行裡有兩列的 inline-table 48.9（舊引擎）；第 6 章合併邊框裡的跨列、條紋列旁的跨列格子、只有一個跨列格子的列 36.1（舊引擎）
- 依據：准入表上的拒收原因（PLAN 1-9a）。語料 567 章沒有用到：掃過語料，沒有書有 `<caption>`、寫在表身前面的 `<tfoot>` 或 `caption-side: bottom`
- **2026-12-17：YueduCoreText 0.35.0 修好標題、欄元素、跨列。** 第 1 章 100.0、第 2 章 99.9、第 3 章 99.9、第 6 章 94.5（run `tables-final`，前後都用 scorer 4、同一份參考頁）。照 WebKit：多出的高度全給跨列範圍的最後一列（webkit.org/b/52185）；跨列到列群組結尾為止，`rowspan=0` 當 1；表格至少和標題裡最長的字一樣寬；列與列群組的底色由每一格畫在自己下面。表格的字照畫的順序寫（上方標題、表頭、表身、表尾、下方標題），頁的起點才會照順序
- 量法：同日量測工具改成 scorer 4，字的順序和對照組不同也配得到（見 [`reports/scorer4-baseline-2026-12-17.md`](reports/scorer4-baseline-2026-12-17.md)）。scorer 3 把畫在列後面的下方標題算成缺字，第 2 章同一份擷取 83.5 → 99.9
- **2026-12-18：YueduCoreText 0.36.0 修好巢狀表格與有列的 inline-table。** 第 4 章 26.8 → 100.0、第 5 章 48.9 → 98.2，兩章都從舊引擎改走新引擎（run `gaps-0360`）；其餘四章不變。格子裡有自己的區塊流，裡面的表格（或單獨一個格子）自成一張表格；inline-table 有列時照表格排版，放在行上當一個盒子，基線取第一列。全語料 567 章平均 95.1930 → 95.1932，只有一章動（book-4c6b296c 第 12 章 78.15 → 78.28），全部仍走新引擎（run `release-0360` 對 `release-0350`）
- 直排的表格見 S026（套件 0.43.0）
- 已知限制（codex 審查的建議與自己發現的，記下不擋）：欄寬的 `table-layout: fixed` 與 WebKit 的自動分配（見 S006）；列的背景圖照每一格各自定位（WebKit 照整列）；合併邊框裡跨列格子的左右邊框整條只取一個贏家（WebKit 逐段決定）；合併邊框在裝置像素上的對齊；格子互相重疊的錯誤表格，被蓋住的格子也算進鄰居；跨列格子靠下對齊、字落在後一頁時，那段字的閱讀位置查回前一頁；建樹時的容器寬度沒有扣掉父層的內距（0.35.0 帶標題的百分比表格在有內距的父層裡寬度算錯；0.36.0 分支改成在排版時照實際容器決定）
- 0.36.0 分支第二輪 codex 審查的建議（記下不擋）：跨列格子對齊基線往下移時，最後一列補高度用的是移動前的高度（第一輪也提過；照 WebKit 的程式順序，它也是先定列高、再加基線位移，沒有用測試書比過）；flex 容器裡帶標題的百分比寬表格，百分比被套用兩次（flex 已定 200、表格再取一半）；捲動模式裡對齊基線的格子整格排完，排出來的行留在第一份快照裡、丟棄繪製資源時也不放；inline-table 第一列對齊基線的格子裡沒有文字行時，表格的基線改用所有格子內容的最低點（應該用那一列算好的共同基線）；比一頁高、格子左右並排的 inline-table 跨頁時右邊格子的字跑到頁面外（見分頁模式「比一頁高、內容左右並排的行內區塊」）

### S026 — 直排的表格
- 測試書：[`S026-vertical-table`](../../../scripts/fidelity/fixtures/gaps/S026-vertical-table/)：第 1 章表頭列加兩列含 colspan、分離邊框加間距、合併邊框加表頭底色；第 2 章跨列與跨欄加標題、標題在下且 thead／tfoot／tbody 亂序、格子的 `vertical-align`（橫跨頁面）與 `text-align`（沿頁面向下）、兩種顏色同寬同樣式的合併罫線；第 3 章比一頁長、格子會折行的表
- 原因：表格子集只收橫排（`TableSupport`）。直排時表格的列是由右到左的欄，一列的格子由上往下
- 改前（run `s6-0420-s026`，scorer 6，套件 0.42.0）：28.0（36.9／27.5／19.6），舊引擎
- 修法（PLAN 1-9d 第三批，套件 0.43.0）：直排准入和表格准入都不再擋直排表格；表格排版把書寫方向傳給格子（以前寫死橫排）。表格在轉置的座標軸上照橫排的排法：列由右到左、格子由上往下、格子裡的字直排；`border-spacing` 第一個值沿頁面向下、第二個值橫跨頁面（WebKit 實測）；標題在右，`caption-side: bottom` 在左；表頭組在前、表尾組在後；跨頁時整列移到下一頁。一起修：`border-spacing` 的視口單位（橫排也是）、直排收縮寬度的盒子裡區塊圖片量高度、`body` 當表格／圖片給表格角色／標題有不支援的 `text-indent` 時准入拒收（以前排成空的）
- 改後（run `s6-0430-gaps`，scorer 6）：79.3（89.3／57.4／91.2），走新引擎；其他測試書分數不變
- 量的時候注意：WebKit 在直排裡回報的表格部件位置不可靠（有標題的表格把格子報在標題上、tbody 報到畫面外），以截圖為準
- 第 2 章 57.4 是量法的限制：畫面和 WebKit 一樣，但 WebKit 的文字順序是 DOM 順序（標題、thead、tfoot、tbody），引擎是畫的順序（thead、tbody、tfoot、標題）；計分器配「搬移的文字」要連續 6 字（`fidelity.py` 的 `pair_moved`），格子只有 3–5 字，所以算成缺字和多字，罫線也跟著失去錨點。要改得改鎖定的量法，先問使用者
- 還差的：跨兩欄格子的間距（S036：引擎每欄 122，WebKit 118.3）；WebKit 直排日文的一行比 CoreText 短（「一八六二年から一九二二年まで」233.6 對 238；CoreText 裡蘋方和冬青黑體直排都是每字 17），原因待查
- 狀態：**已改走新引擎**（套件 0.43.0）

### S027 — XHTML 表格的列、`:nth-child` 選擇器
- 測試書：[`S027-xhtml-table-rows`](../../../scripts/fidelity/fixtures/gaps/S027-xhtml-table-rows/)（`s027-before`，0.35.0）：第 1 章沒寫 tbody 的表格 99.7；第 2 章同樣的表格寫了 tbody 92.5（畫面分 85.1）
- 看到的事：WebKit 用 XML 解析 EPUB 章節，直接寫在 table 裡的列沒有 tbody（`table > tr` 的規則套得上、`tbody tr` 套不上），格子仍然置中：WebKit 的 html.css 為這種表格另有一條 `table > tr { vertical-align: middle }`。引擎遇到 XML 開頭或 XHTML 命名空間的章節也不補 tbody，第 1 章兩邊一樣
- 第 2 章的扣分是選擇器：`tbody tr:nth-child(even) td` 的條紋 WebKit 有、引擎沒有。`CSSParser.parseComponent` 遇到 `:first-child`、`:first-of-type` 以外的偽類就丟掉整條規則（同 S007）
- 0.36.0 分支（`retire/nested`）讓 `tr`、`td`、`th` 繼承 `vertical-align` 時，這條 `table > tr` 一起照做，第 1 章不會退步（套件測試 `cellsOfARowStraightInAnXHTMLTableAreCentred`）
- 狀態：`:nth-child` 等偽類未做

### S028 — 封面頁：圖片的百分比高度與 `object-fit`
- 看到的事（`tables-final-full`，0.35.0）：企鵝藍燈書屋（PRH）樣式的封面頁 4 章分數偏低，扣分都在圖片大小：book-ce879db4 第 0 章 58.9（畫面分 32.7）、book-8b70d206 第 0 章 64.1、book-d3cb8cb5 第 0 章 72.3、book-f0f1d275 第 0 章 77.1。語料裡同樣寫法共 6 本書 14 章（封面頁與書名頁）
- 寫法：`<div class="height_100"><img class="fill_height"/></div>`，`.height_100 { height: 98vh; max-height: 100% }`、`img { max-width: 100%; max-height: 100%; object-fit: contain }`、`img.fill_height { height: 100% }`
- WebKit（book-ce879db4，366×800）：圖的 `height: 100%` 照 div 的 98vh 算成 784，寬度由比例得 504，`max-width` 壓到 350；高度是指定的，所以不跟著縮（CSS 2.1 §10.4 的比例表只用在寬高都是 auto 時），框是 350×784，`object-fit: contain` 讓圖在框裡保持比例、垂直置中（畫在 y ≈ 128）。引擎：350×545，畫在 y = 8
- 原因：`BlockLayout.resolveReplacedSize` 在一般排版裡沒有外層的確定高度，百分比高度一律當 auto；`max-width` 壓寬度時高度一起按比例縮；`object-fit` 完全沒有解析，只做前兩件會把圖畫成拉長變形
- 修法（分支 `retire/replaced`）：外層的 `height` 是長度（不是百分比、不是 auto）時，圖片的百分比高度與 `max-height` 照它的內容高度算；`max-width`／`max-height` 壓住一邊時，另一邊有指定就不跟著縮（CSS 2.1 §10.4）；`object-fit` 五個值把圖畫在框的正中、裁在框裡（沒做 `object-position`）；分頁時比一頁高的非 `fill` 框只壓超出的那一邊。引擎自己的「圖寬不超過版心」在非 `fill` 時保留指定高度，`fill` 照舊等比縮，免得把圖壓扁
- 看到的另一件事：量測的引擎 `contentHeight` 只算畫出來的東西（`BrowserScrollDocument.make` 取顯示清單最底端），沒畫東西的 div 撐不到；WebKit 用 `scrollHeight`。量法不計這個欄位，捲動模式章末的空白盒子也因此不佔捲動長度
- 量測時才發現的：捲動模式（`BrowserViewportSession`，App 橫排捲動用的就是它）排版時沒有傳視窗尺寸，`vh`／`vw` 寫的高度一律當 auto。分頁模式有傳，所以套件測試會過、App 量測（走捲動）的封面卻沒變。一起修：捲動模式的 `vh`／`vw`、區塊 `min-height` 的 `vh`／`vw`（分頁和捲動都沒解析，彈性盒有），以及捲動模式把還沒排的行內圖片估成一行高、視窗從高框的中段開始時圖片畫不出來
- 結果（套件 0.37.0）：測試書 S028 第 1 章（封面）70.5 → 100.0、第 2 章（書名頁）70.5 → 100.0、第 3 章（五種 `object-fit`）79.8 → 96.7、第 4 章 91.9 → 97.3（run `gaps-0370d` 對 `gaps-0360`）。語料：封面頁 5 章 book-ce879db4 58.9 → 99.7、book-8b70d206 64.1 → 99.9、book-6fd6695e 64.4 → 100.0、book-d3cb8cb5 72.3 → 99.9、book-f0f1d275 77.1 → 100.0，其他 562 章分數不變，567 章全在新引擎，平均 95.193 → 95.480（run `release-0370d` 對 `release-0360`）
- 使用者看得到的另一個變化：CSS 寫了高度、寬度又被 `max-width` 或版心壓窄的圖，現在照 WebKit 保留高度、把圖拉長（測試書第 4 章的參考頁就是 WKWebView 的畫法）。book-6fd6695e 的插圖寫 `style="width:1080px; height:608px"`，在 366 寬的版心裡會是 366×608 的變形圖，分頁普查有 12 章因此多 1–7 頁。原書在 WebKit 裡也是這樣
- 沒修、記下來的：圖片自己的 `box-sizing: border-box` 沒有從百分比高度扣掉內距與邊框；浮動的圖先照頁面縮小才套 `object-fit`，非 `fill` 的浮動圖框照比例；圖比固定高度的外層高時，頁面縮圖照縮小量把後面的內容往上拉（本來就有）；彈性盒子項與絕對定位的圖沒有百分比高度的基準；行內區塊的收縮寬度先用圖的原始寬度量；區塊圖片的 `min-height` 只撐高框、不撐高畫出來的圖（任何單位都一樣）；高度 auto、`min-height` 不為 0 的盒子，最後一個子元素的下外距仍會穿出去（CSS 2.1 §8.3.1 要求 `min-height` 為 0，任何單位都一樣）；直排的 `min-width` 用視窗單位時不解析；`margin`／`padding` 用 `vh`／`vw` 時不照視窗算（語料 0 本）；捲動模式圖片估高的三個細節（行尾零長度的補入圖片重算、首行縮排沒扣、每個圖片行只算一行文字的高度）
- 狀態：**已修好**（套件 0.37.0，2026-12-18 發佈，App 釘這版）

### S029 — 有語言的文件裡，圖片前面的 `<br/>` 擠成一行
- 看到的事（`release-0350`，0.35.0）：israelsailing 第 1 章（版權頁）開頭 `<br /><br /><img/>`，WebKit 是兩行空行、圖在第 3 行（y = 59）；引擎兩個換行和後面的空格排在同一行，圖在 y = 33.5，後面每一行都上移 25.5（版權頁 38.2 的扣分裡，行距、區塊間距和圖片位置有一部分是這個）
- 原因：CoreText 的 `CTTypesetterSuggestLineBreak` 在「有語言屬性的文字後面接一段沒有語言屬性的文字」時，建議的行會一路排到語言區段的結尾，跳過中間的強制換行。圖片的 U+FFFC 不帶語言，所以只要文件有 `lang`（大多數 EPUB 都有），換行後面接圖片就會中。換成 `en` 也一樣；先沒有語言、後有語言時正常
- 修法（套件 0.38.0）：斷行器拿到 CoreText 的建議後，截在第一個強制換行之後（CR LF 算一個）。CSS Text 3 §5.1：強制換行一定結束一行。這是全域的修正、不限 RTL：引擎會替中日韓文字標語言（`CJKFonts.applyFonts` 加 `kCTLanguageAttributeName`），所以沒寫 `lang` 的中文書也會中（guimi 第 502 章的章名 `第181章<br/> <b>…`，換行後的空白原本排在第一行）
- 樣本：S029（英文書，`lang="en"`）
- 結果：測試書 86.2 → 95.1（run `gaps-0380b`）
- 狀態：**已修好**（套件 0.38.0）


### S030 — MathML 公式
- 測試書：[`S030-formulas`](../../../scripts/fidelity/fixtures/gaps/S030-formulas/)：行內公式（分數、上標、根號）、區塊公式、`mtable` 對齊的兩條式子、有替代文字的公式、紅字段落裡的公式、帶命名空間前綴的 `m:math`
- 改前（run `s5-embeds-before`，scorer 5，套件 0.39.0 不宣告支援）：53.7，舊引擎（准入拒收 mathml）
- 修法（PLAN 1-9b，套件 0.39.0、App `6e11c915`）：引擎把公式當成一張外部圖片排版，佔 1 個 U+FFFC；App 宣告支援後，把 MathML 轉成 LaTeX、用 iosMath 照段落的字級與文字顏色畫成圖，VoiceOver 讀 `alttext` 或公式的文字。換主題時重畫顏色。畫失敗的公式畫成它的文字，log 記 `[MathEmbed]`
- 改後（run `s5-gaps`）：66.6，走新引擎；9 個公式都畫成圖（log 沒有 `[MathEmbed]`）
- 還差的（看參考頁對照）：
  - `display="block"` 的公式 WebKit 置中，引擎靠左（套件：區塊公式的圖要在行內置中）
  - `mtable` 的兩條式子 WebKit 照欄對齊等號，iosMath 畫成各自靠左
  - 字型：iosMath 用 Latin Modern，WebKit 用 STIX Two Math，字形較細、較小；這是畫面分（47.6）的主要扣分
- 已知限制（0.39.0 第二輪 codex 審查，記下不擋）：行內盒裡的區塊圖片（`<p>甲<span><math display="block"/></span>乙</p>`、或 span 裡 `display: block` 的 `img`）仍排在行上。`collectInline` 先把每個 `img` 送進 `appendImageRun`，才檢查要不要拆開行內盒；`img` 在 0.39.0 之前就是這樣
- Mac：Mac 版不宣告支援（iosMath 只有 UIKit），有公式的章節顯示「目前無法在 Mac 上顯示這一章」（`Reader.ChapterNotOnMac`），不是設計文件原本寫的失敗占位圖
- 狀態：**已改走新引擎**（套件 0.39.0）；上面三項未做

### S031 — 有向量內容的 SVG
- 測試書：[`S031-vector-svg`](../../../scripts/fidelity/fixtures/gaps/S031-vector-svg/)：有寬高的多色圖、只有 `viewBox` 的橫幅、行內的小圖、用 `currentColor` 的藍字段落、有 `<text>` 的圖
- 改前（run `s5-embeds-before`）：61.4，舊引擎（准入拒收 unsupported-svg）
- 修法（PLAN 1-9b，同 S030）：只有向量內容的 `<svg>` 當成外部圖片；App 在根元素的 `style` 前面插入段落的文字顏色（`currentColor` 才會照段落），用 WebKit 畫成圖。畫失敗時 log 記 `[SVGEmbed]`。只包一張點陣圖的 `<svg>`（封面）和空的 `<svg>` 照舊由引擎自己處理
- 改後（run `s5-gaps`）：91.1，走新引擎；5 張都畫成圖（log 沒有 `[SVGEmbed]`）
- 還差的：
  - 只有 `viewBox`、沒有 `width` 的 `<svg>`，WebKit 寬度是容器的 100%，引擎用 `viewBox` 的寬（300）當原始寬度（套件）
  - `<text>` 沒寫字型時 WebKit 繼承段落的字型，App 單獨畫 SVG，用 WebKit 的預設襯線字（App：插入顏色時一起插入段落的 `font-family`）
- 狀態：**已改走新引擎**（套件 0.39.0）；上面兩項未做

### S032 — 嵌入內容：`audio`、`iframe`、`object`、`embed`、`canvas`
- 測試書：[`S032-embedded-content`](../../../scripts/fidelity/fixtures/gaps/S032-embedded-content/)：第 1 章有 `controls` 的 `audio`；第 2 章直接指向影片檔的 `iframe`；第 3 章指向網頁的 `iframe` 與 1×1 的追蹤框；第 4 章圖片類型的 `object`／`embed`、PDF 的 `embed`、後備內容；第 5 章 `canvas`
- 改前（run `s6-0390-gaps2`，scorer 6，套件 0.39.0）：46.2（各章 19.1–65.4），舊引擎（准入拒收 iframe／object／embed／canvas／audio）
- 修法（PLAN 1-9c，套件 0.40.0）：照 WKWebView iOS 27.2 關掉內容腳本時的排法：`audio controls` 是 250×31 的控制列（灰底圓角、播放鍵、00:00、軌道與圓鈕，照截圖量的位置與顏色畫）；`iframe` 是 2px inset 邊框的框，內容 300×150 或照 `width`／`height`／CSS；圖片類型的 `object`／`embed` 是那張圖；其他 `object` 顯示後備內容，沒有就是空框；`canvas` 是空框。App 宣告 `supportedMediaKinds = [.video, .audio, .webPage]`：有來源的 `audio`、指向影片的 `iframe` 畫成播放卡，指向網頁的 `iframe` 畫成網頁卡，點了才載入（`InlineLiveViewHost`）。太暗的 inset／outset 邊框照 WebKit 亮一次、亮兩次（黑色是 84／168），這條是全域的
- 改後（run `s6-0400-gaps`，scorer 6）：99.9（各章 99.8–100.0）；發佈後 run `release-0400`：語料 567 章和候選版每章分數相同，走新引擎
- 量法（擷取第 4 版、評分第 6 版，維護者 2026-12-18 同意）：參考頁的 `object` 檔名讀 `data`、顯示後備內容的 `object` 照文字量；引擎畫的卡片沒有檔名、照順序配；`iframe` 框裡和碰到框裡的格子不比顏色（參考頁載不到框裡的網頁，引擎畫卡片）
- 還差的：
  - `object type="application/pdf"`（有 `data`）：WebKit 畫 300×120 的框、不顯示後備內容；引擎顯示後備內容
  - `iframe` 指向書裡的相對路徑 xhtml：引擎畫空框，WebKit 會載入那一頁（測試書沒有這種寫法）
- 狀態：**已改走新引擎**（套件 0.40.0）；上面兩項未做

### 中文裡的英文與相鄰標點：引擎比 WebKit 寬或窄一點（orv:9）
- 看到的事：參考頁的西文改用系統字型（評分第 5 版）、中文旁的引號改用蘋方（擷取第 4、5 版）之後，orv:9 的參考頁和引擎在兩處斷行不同，後面整章錯開一行，背景框對不上（run `x5-zh`：排版分 99.9、畫面分 91.1；評分第 4 版時 97.5）。引擎在 0.38.0 和 0.39.0 排出的位置完全相同，分數下降是參考頁換字型造成的，不是退步
- 原因一：CoreText 在蘋方的漢字中間夾一段系統字型的英文時，自動多加 1/8 em（17px 時「五百Coin购买」多 2.13），文字沒標語言或標中文都加，標英文才不加；WebKit 不加。「我之前给了鬼怪五百Coin购买“艾拉树林的」引擎 317.86、WebKit 放進 316 的行裡（前半句引擎 223.73、WebKit 221.8）
- 原因二：`CJKTypography.applySpacing` 照 CLREQ 把括號類標點和相鄰標點的 2 em 縮成 1.5 em（「。”」少 0.63）；WebKit 不擠。「吃完。”我反复强调着，“不然一定会后悔的。”」WebKit 350.4、可用寬 350，折成兩行；引擎 348.5、放得下
- 引擎的字型選擇和 WebKit 一樣（暫時探針：`applyFonts` 之後「“对，还有剩。”」120.26，WebKit 120.3）
- 要決定的事：兩個都是排版習慣（中英之間留空、標點擠壓）和 WebKit 不同，不是錯字或錯位。照 WebKit 就要關掉 CoreText 的自動間距、拿掉 CLREQ 擠壓；0.39.0 以前就是這樣，不是 1-9c 造成的
- 狀態：未做

### 上標裡的註腳圖示沒有撐高那一行（orv:15）
- 看到的事：orv:15 第 55 段「……受到“概然性<sup><a class="duokan-footnote"><img src="note.webp"/></a></sup>”的制約了吗？」，WebKit 把有上標圖示的那一行撐高，行距 27.8（其他行 22.1）；引擎照一般行距排，之後每行比參考頁高 3.3–4.1。擷取第 4 版的斷行和引擎一致後，這個不到一行的差照文字對齊補不掉，背景框上下緣各錯一列格子（`scorer6-baseline-2026-12-18.md`）
- 原因：`vertical-align: super` 抬高的行內圖片應該照 CSS 2.1 §10.8 加高行框，引擎沒有算進去（待查是上標的抬高量還是圖片的高度沒算）
- 狀態：未做

### S033 — 直排的字向、縱中橫與影音
- 測試書：[`S033-vertical-declarations`](../../../scripts/fidelity/fixtures/gaps/S033-vertical-declarations/)：第 1 章 `text-orientation` 的 upright、sideways、`-webkit-` 寫法、舊草案的 `sideways-right`；第 2 章 `text-combine-upright` 在讀得懂的值後面寫 WebKit 丟掉的值、`-moz-` 寫法；第 3 章 `audio` 控制列與 `video`（沒有附影音檔：測試書格式不打包影音）
- 改前（run `s6-0400-gaps`，scorer 6，套件 0.40.0）：62.1（各章 79.0／74.7／32.5），舊引擎（准入拒收直排的這些宣告）
- 修法（PLAN 1-9d 第一批，套件 0.41.0）：`text-orientation` 照 WebKit：upright 直立、sideways 橫躺、mixed 照字元決定；`-webkit-` 寫法和標準寫法一樣讀，`sideways-right` 只在前綴寫法讀成 sideways；讀不懂的 `text-combine-upright` 值丟掉、前面讀得懂的照用；`audio` 控制列、`video` 播放卡照自己的寬高、置中在欄裡；組合記號跟著前一個字轉向
- 改後（run `s6-0410-gaps`，scorer 6）：88.5（各章 99.4／99.6／66.3），走新引擎
- 還差的：`ruby` 在 mixed 下整段直立（WebKit 照字元）；影片卡是區塊、最小 200×120（WebKit 是行內、照影片大小）；沒有來源的 `video` 排出它的子元素（WebKit 什麼都不畫）
- 狀態：**已改走新引擎**（套件 0.41.0）

### S034 — 直排的區塊軸尺寸
- 測試書：[`S034-vertical-block-axis-sizes`](../../../scripts/fidelity/fixtures/gaps/S034-vertical-block-axis-sizes/)：第 1 章區塊的 `width`／`min-width`／`margin` 用 vw、`max-width` 用 vw 和 px（文字超出後繼續排）、讀不懂的值接在讀得懂的後面、百分比與含百分比的 `calc()`、`height` 用 vh；第 2 章圖片的 `max-width: 100%`、`width: 50%` 直接放在 200px 寬的區塊裡和放在段落裡，以及 vw、vh、含百分比的 `calc()` 寬度
- 改前（run `s6-0400-gaps`，scorer 6，套件 0.40.0）：64.2（各章 60.1／68.3），舊引擎（准入拒收直排的寬度百分比、vw、calc、max-width）
- 修法（PLAN 1-9d 第二批，套件 0.42.0）：直排時橫跨頁面的方向是區塊軸：`width`、`min-width`、`max-width` 照 WebKit 收下；max-width 把區塊限住、文字超出後在下一個區塊底下繼續；百分比對寬度確定的區塊算（圖片），否則當 auto；vw／vh 跟著軸對調
- 改後（run `s6-0420-gaps`，scorer 6）：96.6（各章 94.2／98.9），走新引擎。同一版讓 S001f（直排的 UA 規則）也改走新引擎：它的 `<hr width="50%">` 以前把整章送回舊引擎，49.4 → 99.1
- 還差的：區塊的百分比區塊軸尺寸對確定尺寸的容器仍當 auto（WebKit：200px 寬的區塊裡 `width: 50%` 是 100）
- 狀態：**已改走新引擎**（套件 0.42.0）

### S035 — 區塊的上下限與視口單位（橫排）
- 測試書：[`S035-block-limits-and-viewport-units`](../../../scripts/fidelity/fixtures/gaps/S035-block-limits-and-viewport-units/)：寬度與左右 margin 用 vw、區塊的 `max-height`（文字超出後在下一個區塊底下繼續）、`max-width: none`、讀不懂的 `max-height`／`min-height`
- 改前（run `s6-0400-gaps`，scorer 6，套件 0.40.0）：90.8
- 修法（套件 0.42.0）：vw／vh 在建盒樹與排版時都帶視口；區塊的 `max-height` 照 WebKit 限住盒子；`max-width: none` 解除前面的上限；讀不懂的值丟掉、前面的照用
- 改後（run `s6-0420-gaps`，scorer 6）：99.8
- 還差的：區塊的 `height: 50%` 對確定高度的容器仍當 auto（WebKit：200px 高的容器裡是 100）
- 狀態：**已修**（套件 0.42.0）

### S036 — 表格的表現屬性與預設值（橫排、直排共用）
- 看到的事（直排表格量 WebKit 時發現，排法和橫排共用同一段程式）：
  - `cellpadding`、`cellspacing`、`border`，`table`／`td`／`th` 的 `width`、`height`，`table` 的 `align` 都沒有讀（`HTMLPresentationalHintExtractor` 只收 img、hr、font、清單）。WebKit：`align="center"` 讓表格在行內方向置中（直排是上下置中），`width`／`height` 屬性照實體方向
  - `<table>` 裡的格子沒有預設 1px padding（WebKit `HTMLTableElement` 的 cellpadding 預設 1；`display: table` 的 div 沒有）
  - `th` 在父元素的 `text-align` 是初始值時置中（HTML 呈現規則）：引擎的 UA 有設，但 `applyingUA` 沒有複製 `textAlign`，所以從沒生效。閱讀器預設兩端對齊時 WebKit 也不置中，所以目前語料看不到差
  - 跨欄的格子分寬度時沒有扣掉中間的 `border-spacing`（間距 3px 時引擎 122＋122、WebKit 120.5＋120.5）
  - 表格比內容的 max-content 窄時，引擎照 max-content 比例縮欄，會縮到比 min-content 還窄（一欄長文字旁的「短い」被縮到 14.14，一個字都放不下）；WebKit 每欄至少給 min-content
  - 表格的區塊方向尺寸比列大時，WebKit 把列撐滿，引擎不撐
- 狀態：未做

### S037 — ruby 裡的外字圖片、rtc（橫排；直排 S037a）
- 測試書：[`S037-ruby-pictures`](../../../scripts/fidelity/fixtures/gaps/S037-ruby-pictures/)（橫排）、[`S037a-vertical-ruby-pictures`](../../../scripts/fidelity/fixtures/gaps/S037a-vertical-ruby-pictures/)（直排，加上親文字與讀音裡的縱中橫）。外字當整個親文字、文字加外字、團體 ruby 的第二個親文字是外字、讀音裡的外字、`rtc`、ruby 外的外字
- 原因：ruby 只收文字。親文字或讀音裡有 `img`、有 `rtc`、直排 ruby 裡有縱中橫，整章回退
- 改前（run `s6-0430-s037`，scorer 6，套件 0.43.0 的內容）：S037 75.9、S037a 74.2，舊引擎
- 看到的事（WebKit iOS 27.2）：親文字的外字照行內圖片排在親文字的行上；讀音裡的外字照讀音的字級（`1em` 是讀音的 8.5px）；`rtc` 不排成第二層讀音，它的字照本文大小排在 ruby 後面（WebKit 把 `rtc` 當普通行內元素）；親文字和讀音裡的縱中橫各自合成一格
- 修法（PLAN 1-9d 第四批，套件 0.44.0）：親文字與讀音都收外字圖片（親文字的圖片佔一個原文字元，載不到時 ruby 的範圍照樣含它；讀音裡的圖片沒有原文字元，含圖片或圖片沒載到的讀音不當朗讀提示）；親文字與讀音裡的縱中橫各畫成一格，親文字的格子帶一個著重號；最後一個 `rt` 之後的內容（含 `rtc`）當本文排在 ruby 後面，那裡的全形空白、不換行空白是原文字元。`rt` 前面的 `rtc`、讀音後還有字的內層 ruby、合成整個 ruby 元素的縱中橫、只有空白的親文字或讀音仍拒收；宿主代畫的 MathML／SVG 圖片不收進 ruby
- 改後（run `s6-ruby-d`，scorer 6）：S037 96.4、S037a 97.5，走新引擎
- 還差的（既有、不是這批造成的）：
  - ruby 行比 WebKit 矮：每個 ruby 行 WebKit 長高 8.12，引擎 4.12（親文字的外字行 6.12）；看起來是親文字字型的上緣差約 2、讀音盒子的高度差約 2。S001o 的 ruby 行也矮 4–10。原因待查
  - 讀音比親文字短時，WebKit 把讀音分散在親文字上（`ruby-align` 初始值 `space-around`），引擎置中
- 狀態：**已改走新引擎**（套件 0.44.0）

### S038 — 直排的 flex 與定位
- 測試書：[`S038-vertical-flex-and-positions`](../../../scripts/fidelity/fixtures/gaps/S038-vertical-flex-and-positions/)：第 1 章是 S019 轉成直排；第 2 章定位面板裡用右上、右下、右上加高度、左上釘住的框
- 原因：`FlexSupport` 和 `PositionSupport` 只收橫排；定位也只收用 `top` 釘住的框
- 改前（run `s6-0430-s037`）：60.6（44.5／76.8），舊引擎
- 修法（PLAN 1-9d 第四批，套件 0.44.0）：直排的 flex 用和橫排相同的項目規則，在轉置的軸上排（橫列沿欄往下、直欄由右到左）；直排定位照轉置的軸判斷（`right`／`left` 橫跨頁面、`top`／`bottom` 沿欄）；用 `bottom`（直排是 `left`）釘住的框在包含塊高度定案後再放，限它是塊裡最後一個顯示的框；`top` 加 `bottom` 沒有高度的框撐在兩邊之間，裡面用 `bottom` 釘住的框照撐開的高度放；只釘一邊的框縮到內容，可用寬度扣掉它釘的那一側。橫排也一起得到：直欄裡 `flex-basis` 當項目高度、上述的 `bottom` 規則與縮寬；准入改拒收定高（直排是定寬）的換行直欄、`top`／`bottom` 任一邊的百分比（含 `calc()` 裡的）
- 改後（run `s6-ruby-d`）：83.6（第 1 章 44.5 → 71.2、第 2 章 76.8 → 95.9），走新引擎
- 還差的：第 1 章拉伸的圖片 WebKit 是 1164×776、超出頁寬，引擎照一頁的範圍縮（`pictureBlockLimit`，刻意不讓圖片切成兩半），這是刻意的差；flex 項目排完後被拉伸時，裡面用 `bottom` 釘住的框不跟著重放（審查記下、沒修）
- 狀態：**已改走新引擎**（套件 0.44.0）

### S039 — 正交區塊：直排裡的橫排、橫排裡的直排（S039、S039a、S039b）
- 測試書：[`S039-horizontal-blocks-in-vertical`](../../../scripts/fidelity/fixtures/gaps/S039-horizontal-blocks-in-vertical/)（直排章節裡的橫排區塊：自動大小、定寬、百分比高、左右 auto margin、百分比 padding 與四邊框；橫排的表格、清單、圖片與連結；比一欄長的橫排表格、比頁面寬的區塊）、[`S039a-vertical-blocks-in-horizontal`](../../../scripts/fidelity/fixtures/gaps/S039a-vertical-blocks-in-horizontal/)（橫排章節裡的直排區塊，含縱中橫與 ruby）、[`S039b-orthogonal-available-length`](../../../scripts/fidelity/fixtures/gaps/S039b-orthogonal-available-length/)（橫排裡自動高度的直排區塊一欄能排多長）
- 原因：直排章節裡有元素設成 `horizontal-tb`（`PrincipalWritingMode.hasHorizontalElement`）、橫排章節裡有元素設成 `vertical-rl`（`.verticalWritingMode`），整章回退
- 改前（run `gaps-0440`，scorer 6，套件 0.44.0）：S039 38.1（47.4／32.9／33.9）、S039a 53.6（54.7／52.5）、S039b 47.8（50.2／46.5／45.8／48.5），舊引擎
- 修法（PLAN 1-9e，套件 0.45.0）：不再回退。另一種書寫方向的區塊照章節本身的方向排（字都在、順序不變），還沒照 WebKit 轉成正交排版
- 改後（run `gaps-degrade4`，scorer 6）：S039 48.4（53.7／49.9／41.4）、S039a 59.1（58.7／59.5）、S039b 51.9（51.3／51.8／51.8／52.6），走新引擎
- 還差的：正交排版本身（1-9d 第五批）：區塊轉成另一種方向排、可用長度照 WebKit（S039b 量的是這個）
- 狀態：**已改走新引擎（降級）**（套件 0.45.0）；正交排版待做

### S040 — 定位
- 測試書：[`S040-positioned-boxes`](../../../scripts/fidelity/fixtures/gaps/S040-positioned-boxes/)：`position: fixed` 釘在右上、`sticky` 的標題、父元素沒有定位的絕對定位框、用百分比 `top` 釘住的框、只用 `bottom` 釘住又不是塊裡最後一個的框、段落行間的絕對定位框
- 原因：`PositionSupport` 只放得了已定位區塊裡用 `top`（或塊裡最後一個用 `bottom`）釘住的框，其他整章回退
- 改前（run `gaps-0440`）：87.0（74.7／96.3／79.4／89.9／90.0／91.8），舊引擎
- 修法（PLAN 1-9e，套件 0.45.0）：放不了的定位框照靜態排在它在流裡的位置；它裡面再釘住的框也一起進流
- 改後（run `gaps-degrade4`）：88.2（73.2／99.7／82.0／92.8／92.9／88.7），走新引擎
- 還差的：`fixed` 釘在視口角落、行間的絕對定位框壓在行上，引擎都排進流裡；這兩章比舊引擎低 1.5、3.1
- 狀態：**已改走新引擎（降級）**（套件 0.45.0）

### S041 — Grid 與反向 flex
- 測試書：[`S041-grid-and-reversed-flex`](../../../scripts/fidelity/fixtures/gaps/S041-grid-and-reversed-flex/)：兩欄六格的 grid 加間距、`grid-template-areas` 跨兩欄的標頭、`row-reverse`、`column-reverse`、`order`、`wrap-reverse`
- 原因：准入回報 `grid` 與反向、重排的 flex，整章回退
- 改前（run `gaps-0440`）：74.2（74.6／82.2／77.8／71.2／76.7／62.8），舊引擎
- 修法（PLAN 1-9e，套件 0.45.0）：grid 照區塊、照原文順序排；反向與 `order` 照原文順序排
- 改後（run `gaps-degrade4`）：81.9（76.0／83.7／97.8／78.3／83.5／72.3），走新引擎
- 還差的：grid 的欄與格、flex 的反向與 `order`
- 狀態：**已改走新引擎（降級）**（套件 0.45.0）

### S042 — calc 與比較函式
- 測試書：[`S042-math-functions`](../../../scripts/fidelity/fixtures/gaps/S042-math-functions/)：寬度 `calc(100% - 4em)` 與 margin 簡寫裡的 `calc()`、`min()`、`max()`、標題字級與段落行高的 `clamp()`
- 原因：准入回報 `calcOrModernFunctions`，整章回退
- 改前（run `gaps-0440`）：76.4（58.7／77.0／79.5／90.4），舊引擎
- 修法（PLAN 1-9e，套件 0.45.0）：`margin`／`padding` 簡寫的左右兩邊收 `calc()`（和分寫一樣）；簡寫把函式的參數當一個值，不在空白處切開；其他讀不懂的值丟掉、前面的照用
- 改後（run `gaps-degrade4`）：84.7（93.0／77.0／80.5／88.5），走新引擎
- 還差的：`min()`／`max()`／`clamp()` 不計算，宣告被丟掉（第 4 章標題用預設字級，比舊引擎低 1.9）
- 狀態：**已改走新引擎（降級）**（套件 0.45.0）

### S043 — 浮動裡的浮動、縮排關鍵字、內側記號
- 測試書：[`S043-floats-indent-and-markers`](../../../scripts/fidelity/fixtures/gaps/S043-floats-indent-and-markers/)：左浮動裡的右浮動、`text-indent: 2em hanging`、`each-line`、`list-style-position: inside`
- 原因：准入回報這四種寫法，整章回退
- 改前（run `gaps-0440`）：78.5（52.8／85.0／90.3／86.0），舊引擎
- 修法（PLAN 1-9e，套件 0.45.0）：浮動裡的浮動照常排；子集外的 `text-indent` 當沒有縮排；內側記號畫成清單項目第一行開頭的生成文字（編號加後綴、或項目符號加空白），不佔原文字元，VoiceOver 照外側編號一樣在項目開頭讀編號
- 改後（run `gaps-degrade4`）：93.6（100.0／85.1／91.9／97.6），走新引擎
- 還差的：`hanging`、`each-line` 的縮排
- 狀態：**已改走新引擎**（套件 0.45.0）

### S044 — 範圍外的 ruby
- 測試書：[`S044-ruby-outside-the-subset`](../../../scripts/fidelity/fixtures/gaps/S044-ruby-outside-the-subset/)：`rt` 前的 `rtc`、讀音後還有親文字的內層 ruby、三層 ruby、`display: block` 的 ruby、沒有 `rt` 與空 `rt` 的 ruby、`rp` 加 `rtc`
- 原因：`HorizontalRubySupport` 排不了的 ruby，整章回退
- 改前（run `gaps-0440`）：71.7（73.4／70.0／71.7／64.9／78.0／72.1），舊引擎
- 修法（PLAN 1-9e，套件 0.45.0）：排不了的 ruby 當行內元素排：親文字是原文、`rp` 不顯示、讀音用自己的小字排在親文字後面，不佔原文字元（不管讀音的 `display` 是什麼），VoiceOver 不讀
- 改後（run `gaps-degrade4`）：87.7（88.4／75.1／88.4／92.8／92.0／89.3），走新引擎
- 還差的：讀音排在親文字上方
- 狀態：**已改走新引擎（降級）**（套件 0.45.0）

### S045 — 直排其餘
- 測試書：[`S045-vertical-remainder`](../../../scripts/fidelity/fixtures/gaps/S045-vertical-remainder/)：含文字的行內向量 SVG、沒有來源只有後備內容的 `video`、`writing-mode: vertical-lr` 的區塊
- 原因：`VerticalTextSupport` 拒收，整章回退（第 1 章 0.44.0 已由宿主畫成圖片）
- 改前（run `gaps-0440`）：67.1（87.6 新引擎／60.6／53.0），第 2、3 章舊引擎
- 看到的事（WebKit iOS 27.2）：`video` 的子元素一個都不排；沒有東西可播的 `video` 是一個 300×150（或它的 `width`／`height`）的空框
- 修法（PLAN 1-9e，套件 0.45.0）：沒有東西可播的 `video`（沒有來源，或宿主不播影片）是一個空框，橫排直排都一樣，佔一個原文字元（和圖片一樣）；以前橫排會排出它的後備內容。`vertical-lr` 的區塊照 `vertical-rl` 排
- 改後（run `gaps-degrade4`）：85.7（87.6／93.3／76.3），走新引擎；第 2 章 60.6 → 93.3
- 還差的：`vertical-lr` 的欄由左到右
- 狀態：**已改走新引擎**（套件 0.45.0）

### S046 — 表格的上限與匿名盒
- 測試書：[`S046-table-limits-and-anonymous-boxes`](../../../scripts/fidelity/fixtures/gaps/S046-table-limits-and-anonymous-boxes/)：三層巢狀表格（超過 `TableSupport.maximumTableNesting`）、`display: table` 的 div 在列之前的文字與列在格之前的文字、格子內容裡的列與表格外的標題、`colspan="0"`
- 原因：准入拒收超過上限的表格與需要匿名盒的寫法，整章回退
- 改前（run `gaps-0440`）：58.6（65.8／65.5／53.3／50.1），舊引擎
- 修法（PLAN 1-9e，套件 0.45.0）：超過巢狀上限或格數預算的表格當一個區塊，格子與標題照原文順序排成區塊；表格、列組、列裡不屬於它的內容照 CSS 2.1 §17.2.1 包進匿名的格與列，表格外的列、列組、標題、欄包進匿名表格（以前這些內容會不見）；`colspan="0"` 當 1；設成表格角色的圖片仍是圖片
- 改後（run `gaps-degrade4`）：87.1（93.6／98.1／63.5／93.4），走新引擎
- 還差的：第 3 章格子裡的列與表格外的標題，原因待查
- 狀態：**已改走新引擎**（套件 0.45.0）

還沒細查的：flex／grid 與 `position`（orv 10 章、game-designer:10）；整頁背景圖的大小與位置（guimi:64、redchamber:305）；行內小圖相對容器左移沒有生效（game-designer:58）；版面相關的 `@media`（寬度查詢）求值。

## 第二階段的功能

### 對話氣泡（2-2，套件 0.46.0）
- 已修（套件 0.48.0）：段落裡有 ruby 或行內圖片（含外字、附加的段評圖）就不拆、整段沒有氣泡。現在這些段落也交給 App 拆：圖片和 ruby 整個留在一片裡（圖片跟著它的字、附加圖片跟著前一個字），片的邊界切進 ruby 的親文字就整段不拆並回報；交出去的範圍從第一個字到最後一個字，圖片載不載得到，App 拿到的段落都一樣。氣泡探針（語料 774 章，氣泡開、圖全載）：沒交出去但分段器會拆的段落 1,660 → 353（含圖片的 588 → 3），拆開的段落 29,132 → 30,439；剩下的是紅樓夢的注釋、英文書清單與引文裡的對話（刻意不拆的容器）。
- 開對話氣泡時，0.48.0 起新拆開的 ruby／圖片段落一片一個翻譯鍵，整章翻譯的這些段落要重翻一次（2-3）。
- 氣泡用了字級倍數時，`1em` 大小的外字圖片仍照正文的字級：圖片的大小在建盒子時就算好，片的文字宣告只改字的樣式。
- codex 審查 0.48.0 第 2 輪的建議，沒有擋上線，語料裡沒有：圖片外面包著有邊框的 `span`、ruby 的親文字是圖片加一個空白時，圖片載不到會讓這一段改成交出去（或不交）。
- 只跳過 `h1`–`h6`：舊引擎跳過帶章節標題設計的段落。用 `<p>` 寫標題、標題又有引號的書，新引擎會把標題畫成氣泡。
- 氣泡之間的距離：新引擎上下 margin 合併成「間距」；舊引擎是前一段的段後距加這一段的段前距，大約兩倍間距再加名字的高度，所以新引擎的氣泡排得比較密。
- 度量用使用者的字級（排版的根字級），不看段落自己的 `font-size`：書把正文設成別的字級時，內距、尾巴和皮膚的比例會跟正文差一點。
- 跨頁的氣泡：第一行放不下時整個氣泡連名字移到下一頁（套件 0.46.0 起任何盒子的頂端都和第一行同頁，同 WebKit）；比一頁剩下的空間高、從中間切開的氣泡，名字和頭像只畫在第一片、尾巴只畫在最後一片；舊引擎每一頁都畫成完整的氣泡。
- 文字規則（正則高亮）在一段拆成的片段之間會多一個換行：套件照區塊插換行再比對（`BrowserReaderTextStyling.prepare`），所以跨過旁白和引號的規則（例如配「說：「」）配不到；只在一個片段裡面的規則不受影響。可能的做法：同一段的片段共用原段落當比對單位（codex 審查 0.46.0 第 2 輪的建議，沒有擋上線）。
- 已修（App，搭配套件 0.46.1）：直引號（`"`）的書新引擎找不到對話。`DialogueHighlighter` 只認彎引號，舊引擎在規劃氣泡之前先把整章的直引號轉成彎引號（`CJKTypographyProcessor.apply`），新引擎的分段器拿到的是書的原文。改成偵測前先轉（UTF-16 位置不變），書的原文不變。語料 israelsailing、georgia 原本 0 個氣泡；照拆出的片算翻譯鍵，這兩本從 28% 變成 99.7%／100%
- Mac App 還沒有對話氣泡：排版設定不拆段落、繪製回呼只在 iOS 編譯（`BrowserLayoutConfigInputs.makeConfiguration`、`ReaderDisplayListDrawer`）。

### 段評的行尾（3-3b，套件 0.49.0）
- 已修（套件 0.49.0）：段評圖在新引擎可以單獨掉到下一行的開頭（0.48.0：五本網文 6,211 段、1em 的段評有 253 個）。現在附加的行內圖片跟前一個字同一行；橫排行放不下、段評是段落最後的內容時擠這一行標點旁的空白，擠不下就把那個字帶下去，留下的短行不兩端對齊。剩 8 個單獨開行，都在空段落的 `<br>` 後面，前面沒有字可跟。
- 擠不下就帶字下去：1em 的段評 288 段要空間，簡體 12、繁體 25 段帶字下去；1.6em 的 547 段裡 213／232 段。舊引擎同樣只擠全形標點旁的空白（`ReviewBubbleLineFit`），擠不下也是帶字下去。
- 直排只帶字下去、不擠標點：舊引擎的 `ReviewBubbleLineFit` 也跳過直排。
- 段評後面還有字（不在段落最後）時只帶字下去、不擠：擠完的行停在圖片，下一行可能以不能放行首的標點開頭。App 只在段尾放段評。
- 帶軟連字號的英文單字後面接段評：單字整個移到下一行，不在上一行的行尾斷字（比一行還長的單字照沒有段評時斷）。codex 審查 0.49.0 第 2 輪的建議，只修到比一行還長的單字。

### 整章翻譯（2-3，套件 0.47.0）
- 開對話氣泡時，被拆開的段落一片一個翻譯鍵，和舊引擎一樣（舊引擎開氣泡時一句話一段）。切換氣泡後，被拆開的段落要重翻一次；兩種都存過以後不再重翻。氣泡預設關閉。
- 舊引擎存下的翻譯：段落鍵照新引擎的翻譯單位算，命中率見計畫 2-3（98.0%；開氣泡 93.4%）。找不回的是清單項目、表格、脂評本的夾批等，切換後重翻一次。
- 捲動模式從譯文中間存下的位置，回來時落在那一段（`.after` 是原文最後一行、只顯示譯文是譯文第一行），不會跳到下一段；分頁模式用頁內的附加內容計數（`translationOffset`）。
- codex 審查 0.47.0 第 2 輪的建議，沒有擋上線，App 碰不到或少見：
  - 同一個盒子裡前一行「排在後面」、後一行「取代」時，後一行的譯文排到前一行的譯文前面。App 一次只用一種放法，碰不到。
  - 表格左欄短原文加好幾頁的譯文、右欄好幾頁的原文時，連續幾頁的頁首位置相同，照位置翻頁可能跳頁。
  - 拆開的段落一片裡有幾個以 `<br>` 分開的單元、各自排在後面時，譯文併成一塊、只用第一份回答的語言與樣式，位置記在最後一個單元。App 給每個單元同樣的語言與樣式。
- codex 審查 0.47.0 第 1 輪的建議（沒修）：一頁從譯文的尾巴接到下一段原文時，這一頁的位置照下一段原文算；重排後回到這個位置會早一頁。

### 線上章節（3-4、3-6，App）
- 線上章節交給新引擎前先經過 App 的文字階段（`OnlineChapterHTML`）：放標題、去段首空白、繁簡、取代規則（照 3-0 的順序，一次解析）、段評換附加圖片。引擎不再轉繁簡（`preparesChapterText`），否則會把規則寫進去的字轉回去。
- 標題一律照讀者的章節標題樣式畫，不看「套用書本間距」（舊引擎的線上章節從來不看這個開關）。字型照舊引擎：標題字型或閱讀字型、字重照標題設定（不跟正文字重移動），行高用字型本身的、不加行距，不縮排。引擎在每個區塊後面都加段距，標題的下邊距先扣掉它，所以標題和正文之間就是下距，拆分標題的數字和名稱之間就是字級 × 0.1，同舊引擎。
- 拆分標題：數字和名稱之間的字（空白、全形空白、冒號）不顯示，也不算章節的字，所以切換拆分會讓標題後面的位置差那幾個字；舊引擎切換時同樣改了標題的字。不拆時標題照原樣一行。
- 進階標題（3-4d，`ChapterTitleArt`），兩種照舊引擎：
  - 樣板（六個內建、剛打開進階還沒做設計、Reeden 匯入）：文字階段把填好章節數和章節名的樣板直接寫進章節當標題（`yd-chapter-title-template`），1em＝標題大小，上距、下距同一般標題，樣板裡的區塊之間只有樣板自己的邊距、沒有段距；淺色或深色樣板照頁面底色選，換主題時重排。樣板的字就是章節的字，切換樣板或開關進階會讓標題後面的位置差幾個字，舊引擎同樣。
  - 和舊引擎不同：標題編輯器的解析器讀不懂的樣板（不認得的元素或屬性、網路上的圖片）改用一般標題並記 log；舊引擎什麼樣板都畫。樣板會寫進章節，網路圖片會帶著來源的 headers 去抓。
  - 圖層設計稿（標題編輯器、Qi／Lottie 匯入）：畫在標題開頭的一張附加圖片裡（`BrowserAddedPicture.chapterTitle`、`ChapterTitleArtImage`），App 畫圖層、不點陣化；標題的字留在章節裡，字級 1px、行高 0、透明，不佔位置也看不到，搜尋、選取、朗讀照原標題。畫布照舊引擎：寬是欄寬、高是設計的高度，直排對調。設計稿畫不出來（素材不見、版本不認得）時用一般標題並記 log，同舊引擎。
  - Mac 版照舊只有一般標題（設計稿的繪製在 iOS 才編譯）。
  - 沒查：樣板裡的字不在 `h1`–`h6` 裡，開對話氣泡時有引號的樣板標題可能被拆成氣泡。
  - 沒查：樣板裡用素材庫圖片（`yuedu-asset://`，標題編輯器的解析器接受）時，線上轉接器不認得這種網址、圖片不會出現；內建六個和 Reeden 匯入的樣板沒有圖片。
- 讀者的預設樣式是 CSS 的使用者層（套件 0.50.0 的 `userStylesheet`），來源的任何規則都贏過它，連 `*` 規則也是（「所有样式都要遵守书源」）：根元素的段首縮排、`p` 沒有上下邊距（只有讀者的段距）、`body` 沒有 8px 邊距，同舊引擎線上章節的預設。來源自己寫的縮排或邊距照來源。
- 還不一樣的預設：標題以外的 `h1`–`h6`、`blockquote` 等用 WebKit 的預設邊距，舊引擎的線上預設沒有邊距（`HTMLAttributedStringBuilder.defaultStyles`）。網文正文少見。
- `<br>` 後面的行沒有段首縮排：舊引擎每個換行都是新段落、各自縮排；套件不支援 `text-indent: each-line`。抓章節時已經把以 `<br>` 分段的文字改成 `<p>`（`ChapterFetcher`），剩下的是區塊裡留下的 `<br>`。
- 段評：數字氣泡用模組段評的同一套（0.55 透明度的文字色、氣泡大小、左邊 0.15em 間距；舊引擎的來源數字氣泡沒有間距）；來源的 `style:"text"` 圖認得是氣泡就照讀者的氣泡樣式、氣泡大小畫，認不得就照原圖、一個字寬（`TEXT` 1.5556 倍），都置中在文字中間；FULL 卡片自己一塊、置中，圖片照舊引擎由圖片載入器畫成卡片。來源沒解析成連結的 `style:"text"` 圖算章節的字，照同樣的大小畫。
- 取代規則把段評圖當一個字（同舊引擎的 U+FFFC）；章節自己的圖片不算，配 U+FFFC 的規則在新引擎碰不到圖片。
- 全書搜尋、AI 用的線上章節文字（`OnlineChapterTextSource`）還是整章純文字套規則，沒有去段首空白和繁簡，和新引擎排出的字不一樣：3-5 位置搬移時一起對齊。
- 評論模組在來源本身有段評的章節不加（同舊引擎的 `hasSourceComments`，看套過規則以後的章節）。
- EPUB 也看得到的改變：新引擎的評論模組數字氣泡從正文顏色改成 0.55 透明度，和舊引擎的數字氣泡（`renderCommentBadge`）一樣。
- 分頁模式點段評：以前不跑來源的腳本就打開（同人小說網這類在 jsLib 組網址的來源打不開），現在和捲動模式、舊引擎一樣先跑。
- 圖片照舊引擎的順序載：離線下載的副本（經來源的 `imageDecode`），再用來源的 headers 從網路抓（`OnlineImageLoader`）。舊引擎網路抓不到時，再經書本資源（`UniversalBookResourceAdapter`）抓同一個網址一次，不帶來源的 headers；新的轉接器不抓第二次。
- 相對網址的圖片、影片、封面圖照章節網址轉成絕對網址（同 Legado 的 `HtmlFormatter.formatKeepImg`）。舊引擎把章節網址當成書裡的路徑來接（`resolveImageHref`），接出來的網址是壞的，抓不到。
- 影片、音訊：帶來源的 headers，媒體自己宣告的優先（同 Legado 的 `AnalyzeUrl`）。舊引擎實際只帶媒體自己宣告的：合併來源 headers 的那條路（`mediaSourceCarryingHeaders`）在有書本資源時走不到，而閱讀器一定有。
- 嵌入頁（`<iframe>`）：沒宣告 `Referer` 時用章節網址，同舊引擎的 `webEmbedReferer`；寫進網址的 headers 片段（`OnlineImageRequestOptions`），閱讀器端不用改。
- 已修（App）：段評氣泡和評論卡片是照主題顏色畫的圖，分頁模式換主題時不重排，EPUB 的評論模組氣泡換到夜間後還是白天的顏色（捲動模式本來就會重畫）。現在有這種圖的章在換主題時重排（`drawsInThemeColors`），線上章節同一套。
- 獨立圖片置中（3-4c）：一個區塊（段落、`div`、章節元素、標題、`blockquote`）只有一張圖，旁邊只有空白、換行，或圖只隔一層連結、行內元素時，文字階段給這個區塊加 `yd-standalone-image`；`body` 下直接一張圖時給圖本身加。讀者的使用者層讓它置中、不縮排，同舊引擎的 `centerStandaloneImages`。段評圖、加進來的圖、`style:"text"` 的圖、列表項和表格裡的圖不算。和舊引擎不一樣的兩處：祖先指定了對齊（例如 `#content { text-align: left }`）時，舊引擎的圖不置中，新的照樣置中，因為讀者的規則寫在區塊本身，贏過繼承來的值；來源給段落縮排（`p { text-indent: 2em }`）時，舊引擎的圖不縮排，新的照來源縮排，圖會偏右。
- 正文裡（`<body>` 內）的 `<style>` 新舊引擎都不讀，只讀 `<head>` 的；線上章節的 `<head>` 是閱讀器自己寫的，所以來源的樣式實際上只有行內 `style` 屬性。WebKit 會讀正文裡的 `<style>`。
- 取代規則改了（3-6 確認）：閱讀器重新抓本章（`refreshCurrentChapter`），新引擎收到內容換了就重排，轉接器看規則內容變了就重做文字階段（`OnlineBrowserLayoutResourceAdapterTests`），同舊引擎。
- 章內連結（3-6）：章節本身是網址時，相對連結照章節網址補成絕對網址（同瀏覽器），和書裡某一章的網址相同（不看 `#` 之後、協定和網域大小寫、`http`／`https`、結尾的 `/`）就跳到那一章的錨點，其他開瀏覽器（`LinkResolver`）。舊引擎的線上章節只對得到同頁錨點：絕對網址一律開瀏覽器，相對網址被當成書裡的路徑接成壞的網址。
- 全書進度（3-6）：線上書照章算（章序加章內比例），章內比例用新引擎排出的字數。以前讀舊引擎自己的版面，新引擎排的章那裡沒有，章內比例一直是 0、拖進度條只落在章首；EPUB 拖進度條時章內的位置把位元組數當字數算（中文約多三倍）。`BrowserFallbackEngine` 的兩個進度函式現在帶新引擎排出的章節字數，排好的章兩種書都對了；還沒排的章線上書落在章首、EPUB 照舊用位元組（舊引擎也是）。橫向捲動時 delegate 沒有 start，EPUB 的全書單位表是空的，進度照章算；線上書本來就照章算。
- 沒改的（3-2 留下的）：直排捲動每章先排一次分頁版面（只為了准入）再排捲動版面；捲動模式看過的章不會放掉。新舊引擎一樣。

### 線上書的位置遷移（3-5，App）
- 舊字串的重建（`LegacyOnlineText`）和真建構器不同的地方：使用者改過的預設規則（不重跑，例如改過的「清除行末空白」讓對話氣泡斷行前多留空白）；使用者自己的規則讀到只有舊字串才有的行首行尾；改引號的規則（舊建構器先拆氣泡再跑規則，重建是反過來）；來源寫在 CSS 裡、走訪不讀的版面。這些地方之後的位置會差那幾個字。
- 書籤和劃線（`LegacyOnlineBookmarks`）：
  - 合併過的劃線，摘錄是最後選的那段，在劃線裡的哪裡不知道：在別的設定下做的、位移又剛好讓摘錄還落在劃線範圍裡時，認成沒有位移，差那幾個字。暫時測試的合併劃線最後選的部分都在後面，所以讓文字往前移的兩組幾乎都不對（氣泡→預設 94%、預設→隱藏標題 100%），往後移的（隱藏標題→預設、上距 0→預設）全對；最後選的部分在前面時方向反過來。超過 80 字、摘錄被截掉的劃線同理；暫時測試沒有這麼長的劃線，沒量。
  - 其他劃線在別的設定下做的，暫時測試裡行內 0.1%、跨行 0.8% 不對（多是隱藏標題時標題那幾行本來就沒有）。
  - 舊的頁書籤摘錄剛好在新引擎原位讀得到（重複的字）時不搬。
  - 舊版重寫紀錄丟掉標記後：新位置後面只有空白的書籤（章末、新引擎沒有字的段評卡片）會再搬；新引擎上做的合併劃線（摘錄不在起點）也會再搬。3-5c 的同步合併規則（只少了標記就留本機的）擋住有本機紀錄的裝置。
  - 搬過的書籤摘錄換成新引擎在新位置的字；章節改過、讀不到舊摘錄時，原本的摘錄就不見了（書籤清單顯示的是新位置的字）。
- 閱讀位置（`LegacyOnlinePosition`）沒有摘錄，只靠對照：重建用的是現在的設定，存的時候設定不一樣（對話氣泡、標題隱藏或拆分、上距）時，位置差那之前舊字串多出或少了的字數（開對話氣泡時每句對話一個）。
- 開書時存的位置在還沒下載的章、這次又抓不到（失敗、取消、抓到一半關書）：照原樣讀，落在原位附近幾個字，之後存的位置是新引擎的；章節在手上的下次開書再換。等章節的時候閱讀器停在載入中；這時關掉閱讀器，抓取被取消，等待結束後閱讀器照樣建好引擎、再要一次那章（多抓一章，位置不寫）。被蓋住（推進下一頁、全螢幕蓋過）也會取消抓取，那次照原樣讀。
- 書籤在章節排好時搬（分頁、捲動、預載都一樣）；捲動模式跳到還沒搬的書籤時，另開一個引擎把那章排一次、搬完才跳。位置沒變的舊書籤也寫上標記，同一章的舊字串只重建一次。
- 三台裝置、其中一台是舊版時，第三台可能多搬一次（舊版重新上傳去掉標記，第三台沒有本機紀錄可以補回）；PLAN 接受。舊版用合併寫入 Firestore 時留下的 `value.translationOffset` 新版改不到。

### 直排的劃線與筆記（3-1）
- 已修（套件 0.48.0）：縱中橫（`text-combine-upright`）的字上，底線斷成小段、畫進字裡，選取的反白也只有字那麼寬。格子是一個橫排的文字項，框只有字那麼寬、在欄的正中間。現在格子帶著它那一欄的框（`CombinedUprightColumn`），範圍框、點選和插入點都照欄寬算，`DisplayTextItem.isCombinedUpright` 說出它是格子；捲動模式的分塊照欄框收進格子。看得到的書：kusamakura 封面頁的作者簡介（「慶応3年1月5日」）。
- 已修（App）：頁上第一個文字項是縱中橫格子時（一欄從日期開始），整頁的劃線和筆記圓標會照橫排畫。改成頁上只要有直排的字或縱中橫格子就是直排頁（`BrowserTextInteractionController.refreshAnnotations`），只有一個格子的頁也算。
- 試過、退回（e0204934）：每個框照它那段文字的方向畫。縱中橫格子是橫排的文字項，從格子開始的筆記圓標就照橫排放到格子上方。現在直排頁上的橫排文字項只有縱中橫格子（正交區塊照章節本身的方向排，S039），所以照頁判斷是對的；正交排版做了以後一頁才會有兩種方向，那時再逐框判斷、格子算它那一欄的方向（`isCombinedUpright`）。

## 分頁模式

量測工具只量捲動版面，這裡的問題是 2026-11-23 為 1-7 做的分頁普查看到的（全書 12,984 章 × 直拿 330×760／橫拿 760×300，字級 17；有浮動的 739 章另外加跑字級 30；套件 0.30.0；普查程式沒有進版本庫）。除了標明 0.30.0 的那一條，其餘的成因都在 0.30.0 之前就有：0.30.0 以前就排得出來的章節裡看得到同樣的問題，而 0.30.0 只改了有浮動的章節的排版。

### 橫拿時整頁空白的第一頁，以及它讓下一頁的起點查到空白頁
- 看到的事：橫拿時 157 章的第 1 頁什麼都沒有：book-d53a7692 120 章、redchamber 22 章、book-772d4bf7 11 章、book-0be89331 2 章、book-8fbb4b7b 和 orv 各 1 章。book-d53a7692 是書自己的 CSS 造成的：章名 `h1.chapter { margin-top: 50% }`，百分比照寬度算，橫拿時是 380 點，比一頁（300）還高，標題整個落到第 2 頁；直拿時 165 點，不會空白
- 引擎的問題：沒有內容的頁面，範圍記成「章末、長度 0」（`BrowserPageGeometry.sourceRange(of:)`），頁首因此不再照順序遞增。其中 155 章用第 2 頁的起點查頁會查到這張空白頁。App 是照位置翻頁的（FB-140），從空白頁往後翻可能翻不過去。新舊查頁寫法在這裡結果相同，所以不是 0.30.0 造成的
- 原因：六本書都是第一個內容前面的 margin 比一頁高（百分比 margin 照寬度算，橫拿時變大；redchamber、book-772d4bf7 是標題外框的 margin，orv 是外框的 margin 只留得下框的上緣、放不下第一行）。分頁的規則是章節開頭的 margin 要保留（CSS Fragmentation：只有非強制分頁後的 margin 才丟），所以內容整個被推到第 2 頁，第 1 頁只剩背景。book-8fbb4b7b 是書末頁：書裡缺 `penguinLogo_small.gif`，圖沒有排出來，剩下的 margin 加上標題的 margin 比一頁高
- **2026-11-23：YueduCoreText 0.30.1 修好。** 這是閱讀器自己的做法，不是規格：第一頁排完時上面沒有任何字或圖，就把第一頁重排一次，內容前面的 margin 照非強制分頁後的頁面丟掉；重排後的第一頁有東西才採用。也就是說 margin 只在內容也放得進第一頁時保留。分頁後的頁面也改成先丟 margin、再決定內容落在哪一頁（以前是先選頁，margin 比剩下的空間高時內容會先被推到下一頁）
- 普查（全書 12,984 章，字級 17，0.30.1 對 0.30.0）：橫拿那 157 章每章剛好少一頁、第 1 頁都有內容，第 2 頁起點查到空白頁 155 → 0；其他章的頁數和檢查結果完全不變。直拿完全不變，直排章節在兩種版面頁數也都沒變，所以語料裡沒有直排章遇到（直排的直拿頁面理論上一樣會發生，套件加了測試）。有浮動的 739 章字級 30：修正開關兩次的結果完全相同
- App：iPhone 17 Pro Max 模擬器（iOS 27.2）橫拿，從目錄跳到 book-d53a7692（三國演義注評版）第一回，第 1 頁就是章名頁。量測（run `s3-0301`，只量捲動版面）和 `s3-0300` 比沒有一章分數變動超過 0.05，36 本書分數相同
- 沒改的：第一頁因為 margin 以外的原因空白時（例如比一頁高、只有背景色的盒子）保持原樣；沒有內容的頁面範圍仍記成章末，語料的橫排章節裡已經沒有這種頁面（普查只在橫排章節檢查空白頁；直排章節只檢查了查頁，沒有查錯）
- WebKit 的做法（2026-12-16 讀原始碼，`RenderBlockFlow` 折疊 margin 時）：margin 跨過頁界時截到下一頁頁首，所以內容從下一頁開始、第一頁留白。0.30.1 讓第一頁丟掉 margin 是閱讀器自己的選擇，和 WebKit 不同
- 狀態：已修（套件 0.30.1）

### 分頁處的 margin：只丟跨過分頁線的那一段（0.33.0）
- 以前：非強制分頁後只丟下一個盒子的上 margin，前一個盒子的下 margin 留著，所以分頁後的頁面常以前一個盒子底下的空隙開頭（例如 `p { margin: 0 0 1em }`）
- 現在：丟的是頁首到「第一個伸進這一頁的邊框、padding、盒子或內容」之間的 margin，前一個盒子的下 margin 和下一個盒子的上 margin 都算；閱讀器的段距也當成 margin。前一頁切過來的東西（盒子的下 padding 或背景、一行的行內 margin、切開的圖）伸進這一頁時，它後面的 margin 照留。WebKit 也是這樣：margin 只在跨過頁界時截斷
- 普查（全書 13,841 章 × 直拿 366×700／橫拿 760×300／App 366×700 行高 1.65、段距 13.6，字級 17，共 41,523 種版面；0.33.0 對 0.32.0）：32,362 完全不變；8,965 頁數不變、內容位置變了（其中 2,609 有頁面起點改變）；179 少一頁；16 多一頁；沒有任何版面多出排到頁面外的字或圖，6 個少了（見下一條）
- 往下移的位置逐一用追蹤查過（432 章抽樣，記錄每次分頁走過的 margin 與盒子）：都是上面這條規則，或背景圖現在畫出來讓盒子看得見。多一頁的 16 個也都是：前一頁的盒子切過來一截（底色、下 padding、切開的圖），它後面的 margin 照留，累積起來多一頁
- 查到的錯誤已在同一版修好：盒子以段落結尾時（引言框包著信的最後一行），閱讀器的段距被當成盒子的內容，下一個盒子的 margin 沒丟（book-8b70d206 第 16 章 App 版面第 1 頁 0 → 38.87）
- 頁尾只剩一截盒子：orv 第 6 章、book-d53a7692 第 152 章的 App 版面，最後一頁只有上一頁那個有底色盒子的下 padding（5 點、11 點）。WebKit 同樣把 padding 切到下一頁（`box-decoration-break: slice`），所以保留
- 狀態：已修（套件 0.33.0）

### 浮動移到下一頁時，圖片縮成一個點、旁邊的字跑到頁面上緣之外
- 看到的事：book-d53a7692（三國演義注評版）第 83、91、115、258 章直拿，右浮動的圖變成 1×1，旁邊的字畫在頁面上緣之外（第 83 章 11 行，y = −240 到 −11）；book-c0e3d541 第 13、193 章 App 版面同樣（圖 1×1，4 行字在 y = −106 到 −31）。0.32.0 就有
- 原因：浮動放不進目前這頁，整個移到下一頁；圖片的位置算出來是那一頁頁首減掉一點浮點誤差（700 點一頁時是 2099.99999），被算成前一頁，前一頁沒有空間，圖縮成一個點，省下的高度把旁邊的字往上拉
- **修法：** 每一步落在哪一頁統一用 `landingPage(at:)`，離頁首 0.001 點以內算那一頁。普查裡這 6 個版面都不再有頁面外的字；book-d53a7692 第 258 章直拿因為圖回來了多一頁
- 狀態：已修（套件 0.33.0）

### 比一頁高、內容左右並排的行內區塊：旁邊那欄的字跑到頁面上緣之外
- 看到的事（2026-12-17，暫時測試，頁高 400）：文字行裡一個 inline-block，裡面用 flex 並排兩欄，左欄 40 行、右欄一個字，右欄的字畫在第 3 頁 y = −655；0.36.0 分支裡有兩格的 inline-table 一樣。上下排的兩個區塊、一般的表格（`display: table`）都沒事
- 原因：行內區塊的內容當成那一行的一部分走訪，裡面每一行共用外面那一行的行序號（`PageWalker` 的 `sharedLineSerial`），並排的內容照行序號排序時全部被當成同一行，左欄排到後面幾頁，右欄的字跟著算到最後一頁的位置
- 修法方向（codex 審查的建議）：整個放得進一頁時維持現在的做法；跨頁時讓裡面的行各用自己的行序號。0.36.0 分支的普查和 0.35.0 比，語料裡沒有版面因此改變
- 2026-12-20 又看到一種：兩個 `display: inline-block` 的欄並排在同一行、各 15 行（頁高 200），第二欄的字從 −200 開始，沒有邊距也一樣（codex 審 0.46.1 時提出、在 0.46.0 對照確認）
- 狀態：未修（0.35.0 以前的 inline-block 就有；0.36.0 讓有列的 inline-table 也走到這裡）

### 盒子的上緣和第一行同一頁（0.46.0）
- 以前：有底色或邊框的盒子，第一行放不下時，盒子的上緣（底色、上 padding、上框線）留在這一頁、字到下一頁。對話氣泡在頁底只剩說話人的名字和一截底色（2026-12-19 模擬器看到）
- 現在：上緣加第一行放得進一頁時，整個盒子移到下一頁（CSS Fragmentation §4.1；WebKit 給這一行分頁的 strut，`RenderBlockFlow::adjustLinePositionForPagination`）
- 不搬、照舊逐行分頁的：這一頁還沒有字或圖（搬走會留下空白頁，行內圖片照舊縮進剩下的空間）；表格儲存格、浮動或定位的盒子和它們裡面的盒子、行內區塊的內容、並排的盒子；蓋過固定高度盒子的溢出內容（照位置排序、不照順序走）；第一行被浮動擠到內容邊緣下方（那段空間屬於浮動，浮動留在這一頁）
- 搬走後留下的那一頁不做底部對齊的拉伸：剩下的空間是盒子自己的上緣，不是行距。和以前上緣留在頁底時一樣
- 還沒做：自己沒有行、要到第一個子盒子才有行的外層盒子（例如 div 包 p）不跟著搬，仍留一截上緣。WebKit 會把 strut 往上傳給外層
- 普查（全書 13,841 章 × 直拿 366×700／橫拿 760×300／App 366×700 行高 1.65、段距 13.6，共 41,523 種版面；0.46.0 對 0.45.0）：95 個不同。紅樓夢一章的 2 個是圖片讀取失敗時先報哪一張（本來就不固定）；其餘 93 個都是盒子的上緣不再留在前一頁，以及它帶動的後續位移：91 個少了一截切開的盒子；quanzhi 一章直拿時，前面的框搬下來讓後面的內容往下移 31 點，最後一張圖從倒數第二頁移到最後一頁，和原本單獨在最後一頁的署名排在一起，頁數不變。只有 ai-glossary 兩章的 App 版面多一頁：`h2 + p` 的底色框搬到下一頁後，章末的 `<hr/>` 被擠到新的一頁，那一頁只有這條分隔線（照同樣的分頁規則推論 WebKit 也會這樣，沒有量過；保留）。沒有字或圖排到頁外，查頁沒有新的錯誤
- 已修（套件 0.46.1）：App 的段距讓搬走的盒子底色伸進下一頁時，那一頁沒有字或圖，下一個盒子不搬，它的上緣留在那一頁、第一行到再下一頁，於是多出一頁沒有字的頁（只有上一個盒子的一截底色和下一個盒子的上緣）。例：頁高 200、段距 30、一行前文後接兩個上內距 170 的底色段落，0.45.0 排三頁、每頁都有字；0.46.0 排四頁，第三頁沒有字（codex 只審這個改動的那一輪提出；當時寫成「以前就有」是錯的）。根本原因是另一個從新引擎一開始就有的問題：App 的段距排在段落盒子裡面（底色蓋得到），自然分頁落在段距裡時，剩下的段距被帶到下一頁，下一頁第一行就往下空那麼多（段距 25 時第二頁第一行在 25pt；舊引擎 CoreText 每頁都從頂端開始）。量法的段距是 0，所以量不到；普查的 app 版面（段距 13.6）有。0.46.1 讓段距和它接著的邊距一樣處理：分頁落在段距裡就丟掉剩下的（CSS Fragmentation §5.2），下一頁從頂端開始，盒子的底色結束在它的文字所在的那一頁。只算緊接在最後一行下面的段距（`min-height` 撐出來的不算），浮動、定位框、並排的盒子、浮動旁邊和溢出後按位置排的部分照舊。驗收：`p { margin: 0 }` 加段距 25，和段距 0 加 `margin-bottom: 25px`，九種版面（純段落、引文、底色、清單、flex、浮動、表格、內距、巢狀）× 三種頁高的文字位置逐一相同（0.46.0 幾乎每種都不同）；唯一不同的浮動版面在第一頁、分頁之前就不同，0.46.0 也一樣，是圖片所在的匿名盒子也有段距、`margin` 只加在 `p` 上。同一版也修了兩個邊距本來就有的問題（段距現在和邊距一樣常碰到）：整塊放的盒子（flex 一行、表格一列、inline-block 那一行）移到下一頁時，上面的邊距在它的頂端就結清；以前留到第一行才丟，對齊在底部的 flex 行把較高那一項的字推到頁面上緣以外（−25）。絕對定位的盒子不再丟掉或忘掉流裡的邊距；以前標籤被往上拉 25，或跨頁的邊距沒被丟掉、下一頁從 25 開始。整塊結清只用在流裡的盒子：第一版也用在浮動上，浮動的外框頂端被當成邊距的終點，移到下一頁的浮動把自己的上邊距留在頁首（诡秘之主右浮動的插圖和旁邊的字往下 17 點、多一頁），改成浮動照舊把邊距留給後面的內容。普查（41,523 種版面，對 0.46.0）：2,702 個不同。App 版面（段距 13.6）2,698 個：分頁落在段距裡的下一頁從頂端開始、後面跟著往上，78 章少一頁、沒有一章多一頁；直拿、橫拿 4 個，都是全能遊戲設計師的「系统任务」框（inline-block 那一行）整塊移到下一頁時，行框頂端（含行距）對齊頁首，框往下 4.18 點（以前把行距切在頁面上方；WebKit 推行時也是行框含行距的頂端對齊頁首，`adjustLinePositionForPagination`）。用變體確認：兩項邊距修正都關掉時，直拿、橫拿 328 筆和 0.46.0 逐頁相同；定位框那一項在這兩種版面沒有改變任何一章。直排 App 版面的頁外數 5 章變多、6 章變少，都是第一欄的 ruby 讀音（見下面「直排頁面第一欄的 ruby 讀音超出頁面右緣」）。另 1 個是紅樓夢一章先報哪張圖讀取失敗（本來就不固定）。量測（scorer 6，捲動模式，量不到分頁）567 章全部 +0.0
- codex 審查（只看這個改動的一輪）提到、這次沒改、以前就有的：
  - 底部對齊遇到表格列：拉伸時把頁面上最後走訪的那一行當成最後一行。雙欄表格的右欄只有一行時拉伸量會算錯，左欄最後幾行可能被推出頁外。以前表格列後面接著一般段落、段落的一行放不下時就會這樣
- 狀態：已修（套件 0.46.0）

### 字排到頁面上緣之外
- 看到的事：直拿、橫拿都有：哈利波特 7 章（各卷的書名頁，y = 5，也就是上方留白裡 15 點的位置），book-772d4bf7 第 2 章（直拿 −84、橫拿 −291）
- 狀態：未查

### 只裝一張整頁高圖片的那一行，比一頁高 5–8 點
- 看到的事：橫拿時 book-c0e3d541 8 章（其中 4 章是 0.30.0 才排得出來的浮動章節，另外 4 章以前就排得出來）、哈利波特 35 章（字級 30 時 39 章，各章第 2 頁）、guimi 1 章，行框底部超出頁面下緣 2–8 點。超出的是行框，不是圖：圖縮到剛好一頁高（`BlockLayout.resolveInlineReplacedSizes` 把行內圖限制在一頁內），但圖坐在基線上，基線下面還有這一行的字體下伸部（book-c0e3d541 的浮動 `line-height: 1`，多 5 點）。多出的部分落在頁面下方 20 點的留白裡，沒有內容被切掉
- 還不知道的事：WebKit 分頁時同樣的行會怎麼處理（推到下一頁、或讓行框超出）；要不要把縮放的上限扣掉這一行的下伸部
- 狀態：未處理

### 比一頁高的浮動：圖放不進目前這頁時，浮動的外框從哪一頁開始
- 做法回顧（0.30.0）：浮動的第一塊（圖或第一行）放得進一頁、但放不進目前這頁剩下的空間時，整個浮動和旁邊的文字從下一頁開始。第一塊本身比一頁高時（圖縮到剛好一頁高、下面還有同一行的下伸部），浮動不整個推過去，由圖自己移到下一頁；旁邊的文字排在圖之後，跟著過去（`PageWalker.gatherBesideFloat` 讓浮動到第一塊為止都照浮動的上緣排序）
- 還不知道的事：後一種情況下，浮動的盒子本身還從前一頁開始。浮動有背景或邊框時，前一頁底部可能會畫出一截空的框。沒有測試書，語料裡也還沒看到
- 狀態：未查

### 被 height／max-height 限住、內容超出好幾頁的盒子
- 看到的事：盒子的內容超出盒子、跨過好幾頁時，盒子後面的內容在 WebKit 從盒子底端開始、壓在超出的文字上；引擎照順序走，走到後面的內容時已經在超出文字的最後一頁，被放到那頁上緣之外，看不到（`div { height: 40px }` 包三頁文字，下一段在最後一頁的 y = -2660）
- 修法（套件 0.42.0）：分頁時把超出的文字和它壓到的內容一起收集，照位置由上往下放，和比一頁高的浮動同一套；收集中遇到比一頁高的浮動、flex 列、表格列整組一起收。普查：哈利波特全集兩頁目錄（閱讀器的段距）有浮動在 `height: 1.2em` 的框裡，浮動裡的字和旁邊的書名改成照上下順序，位置不變
- 還差的：收集時先走到的內容會先改動分頁處的 margin 狀態，超出區後面緊接很大的 `margin-top` 可能多出一頁空白（浮動的收集也是這樣）
- 狀態：**已修**（套件 0.42.0）；margin 一項未做

### 直排頁面第一欄的 ruby 讀音超出頁面右緣
- 看到的事：直排的頁面，第一欄（最右邊那欄）有 ruby 時，讀音畫在頁面右緣之外。kusamakura（讀音 11 點寬，x = 359.68，頁寬 366）超出 4.68 點，book-770f5d9a 超出 4.12 點；直拿（段距 0）在 0.46.0 就有（kusamakura 第 3 章 14 處）。App 的版面以前比較少，因為帶到下一頁的段距讓第一欄往內縮；0.46.1 在分頁處丟掉段距後第一欄貼齊右緣，App 版面的這類多了（kusamakura 第 3 章 18 → 23、第 5 章 54 → 62，book-770f5d9a 第 7 章 13 → 16，套件 0.46.1 普查）
- 原因（推測，沒有對照 WebKit 的分頁）：分頁只看行框，讀音伸到行框外面的部分不算。WebKit 把一行推到下一頁時用行框頂端和行的視覺溢出兩者較高的那個對齊頁面頂端（`RenderBlockFlow::adjustLinePositionForPagination`），讀音會落在頁內
- 狀態：未修

### 圖片上壓著字
- 看到的事：直拿時全能遊戲設計師 1,181 章（幾乎整本，都在第 1 頁的同一個位置 y = 28），另有 redchamber 4 章、quanzhi、book-d53a7692、哈利波特各 1 章，有文字和圖片重疊。全能遊戲設計師可能是書本來就把標題疊在圖上（這本書用了 `position: absolute`）
- 還不知道的事：是不是刻意的設計；捲動模式是否一樣
- 狀態：未查

### 書裡寫的強制換頁（`page-break-before`／`page-break-after`）
- 看到的事：舊引擎照書的 `page-break-before` 與 `page-break-after` 換頁，新引擎從 EPUB 改走它起就不認這兩個屬性，一章裡標了換頁的地方接著排在同一頁
- 修法（套件 0.53.0、0.55.0）：`BrowserLayoutConfig.honorsPageBreaks` 打開時照 `break-before`、`break-after` 和 CSS 2.1 的 `page-break-*` 換頁。換頁不會留下沒有內容的頁；換頁後的上邊距放得下才留。App 對 EPUB（MOBI、AZW3 轉成的也是）和 TXT 的［＃改ページ］開；線上章節（來源的網頁是給瀏覽器視窗看的）和 Markdown 不開。捲動模式不換頁
- 普查：36 本裡寫了換頁的章節 16,011 種版面，281 種、95 章會變（sherlock 71 章、harry-potter 16 章、book-ce879db4 5 章，另有 3 本各 1 章），換頁沒有留下空白頁，沒有內容跑出頁面（book-ce879db4 一章的最後多一頁只有底色：盒子 10% 的下內距溢到下一頁，沒有換頁的版面也有 43 處這樣）。多數換頁寫在章首，本來就在新的一頁
- 還沒做：寫在行內元素、浮動、表格、flex、inline-block 裡面的換頁不換（語料的行內樣式只寫在 `p` 和 `div`；寫在行內元素上的舊引擎會換）；`page-break-inside: avoid` 不認
- 刻意不做：舊引擎在 Sigil 目錄小節標題（`id` 以 `sigil_toc_id` 開頭）前面換頁，那是閱讀器自己的規則、書沒有寫；使用者 2026-12-22 決定維持不換頁
- 模組的評論卡接在段落後面（`BrowserChapterAdditions.inject`），書在那一段寫了「段後換頁」時，卡片會到下一頁；那一段是章末時，卡片自己一頁。整章翻譯在段落的盒子裡面，不受影響（12-22 暫時測試確認）
- 已知但語料裡沒遇到（Codex 第二輪的建議，沒修）：換頁後的上邊距接近一整頁高，第一塊內容又藏在內層時，會多出一頁空白（內層第一個是浮動；邊距寫在有內距的盒子裡面的段落上；換頁後同一個父盒只剩空盒，內容在父盒外面）；章末 `break-after` 之後只剩一個空的浮動盒，而外層有底色和內距時，會多一頁只有底色
- 狀態：**已修**（套件 0.55.0）

## 舊引擎

### 捲動模式漏畫「獨佔一塊的圖」
- 看到的事：量測用的設定（段距 0、行距 1.5）下，舊引擎把一張圖單獨切成一塊時，那一塊的 CoreText frame 是 0 行，什麼都沒畫。ai-glossary 的封面（spine 0）和 the-deal 最後一章的章末圖（spine 50）都是這樣
- 還不知道的事：一般的設定（段距不是 0）會不會遇到。沒有在 App 裡實際開書確認過
- 狀態：2026-10-01 在 Claude Code 開過一個獨立工作「Fix legacy scroll chunks that paint a lone image as nothing」，還沒做

## 雜訊

量法看不準、不該拿來當修改依據的扣分。完整的限制清單在 [ORACLE.md](ORACLE.md)「它看不到的東西」。

- **舊引擎的表格是一張圖。** 裡面的字量不到位置，算成缺字：georgia:0（missing-text 14.5）、hongwu:43（21.7 分）、orv 有表格的 9 章。實際看起來沒有分數說的那麼差。
- **舊引擎漏畫獨佔一塊的圖。** ai-glossary:0（4.0）、the-deal:50（50.3）的 image-missing 來自這裡，見上面「舊引擎」。
- **harry-potter 有 8 章指定了載不到的字型。** 對照組等了 8 秒後照替代字型量；這是 WebView 實際會顯示的樣子，不是誤差，只是列出來備查。
- **舊引擎的章節每次量會小幅漂移。** 在同一台模擬器上把整份基線重量一次（`repeat-2026-10-01`）：走新引擎的 177 章每一章分數都完全相同；走舊引擎的 72 章最多差 2.8（hongwu:43）。kusamakura:0 在更早的幾次量測裡，舊引擎排出的整塊寬度在 559–580pt 之間跳。`compare` 已經把兩次都走舊引擎的章節排除在外；看報告裡的書分數時，差 0.3 以內不要當真。
- **redchamber:305 這類整頁只有一條裝飾背景的章節。** 沒有文字可比，整章分數只看那條裝飾；一章的 81 分不代表版面有問題。
