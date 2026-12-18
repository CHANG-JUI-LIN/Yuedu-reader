# Render fidelity — s6-0400

> **量法改版（擷取 extractor 3 → 5、評分 scorer 5 → 6，2026-12-18，維護者同意「一次改齊」與「保留播放卡，框內不比」）。**
>
> - **擷取第 4 版：** 參考頁的 `object` 檔名改讀 `data`（之前讀不到，圖片類型的 `object` 量成沒有圖）；顯示後備內容的 `object` 照它的文字量。中文旁的標點（彎引號、省略號、破折號這類兩邊共用的字）在參考頁也用蘋方，和引擎一樣（之前用系統字型，寬度不同，量到的是字型差）。
> - **擷取第 5 版：** `iframe` 記下框裡的範圍（`inner`）。
> - **評分第 6 版：** 引擎畫的播放卡、網頁卡沒有檔名，照出現順序和參考頁的框配對；`iframe` 框裡和碰到框裡的格子不比顏色（參考頁載不到框裡的網頁，引擎畫卡片），框的位置和大小照圖片比。框的邊框顏色因此也不比。
>
> 這份是第 6 版量法的基線（run `s6-0400`：套件 0.40.0 候選 `35a3bb6`、參考頁 `ios27.2-1ff0ef55f2246422`）；對照的是 run `release-0390`（套件 0.39.0、scorer 5、extractor 3、參考頁 `ios27.2-656c72e9479a5c6e`）。兩次之間同時有套件 0.40.0 和量法改版；語料 36 本書沒有用到 0.40.0 改的元素（`audio`、`iframe`、`object`、`embed`、`canvas`），567 章的引擎截圖在 0.39.0（run `release-0390`）和 0.40.0（run `s6-0400`）逐格相同（逐檔比對位元組），所以每一章的分數變動都來自參考頁和評分。
>
> - 567 章平均 96.96 → 97.02；36 本書都 ≥ 80（最低 book-4c6b296c 81.17，兩次相同）；沒有章節低於 60（最低 redchamber-vertical:0 71.79，兩次相同）。
> - 上升最多：sherlock:47 92.3 → 94.8、guimi:398 97.3 → 99.0、guimi:1062 92.1 → 93.8、guimi:664 97.4 → 99.0（參考頁中文旁的引號、省略號改用蘋方後，斷行和引擎一致）。
> - 下降：sherlock:63 98.3 → 96.3、orv:15 98.5 → 97.4、sherlock:105 99.5 → 98.5、orv:14 97.0 → 96.5。變的只有參考頁；排版分都上升或持平（sherlock:63 98.7 → 99.1），降的是畫面分。
>   - sherlock:63：舊參考頁的省略號用系統字型，斷行和引擎不同，整章在第 1 張圖前錯開一行；新參考頁到第 1 張圖都和引擎對齊（Image00173 兩邊都在 3072.75），但在第 1、2 張圖之間，引擎因 CLREQ 標點擠壓（「》，」縮成 1.5 em）在「《红发会》，到了四月二十七日第四篇《博斯科」一行多放一個字，後面錯開一行。錯開的位置從大段文字之間移到第 2、3 張相鄰的圖旁邊，圖的格子對不上，畫面分 98.0 → 93.6。這是 GAPS.md 記的引擎既有差異（CLREQ 擠壓、CoreText 在中文裡的英文旁多加 1/8 em），不是量法錯。
>   - sherlock:105：降的是圖片的格子（image 0.0 → 1.85），排版分 99.8 → 99.7；圖旁哪一行錯開沒有逐行查。
>   - orv:15、orv:14：降的是背景框的格子（orv:15 background 1.79 → 3.53）。逐行比對文字位置：新參考頁的斷行和引擎一致（斷行扣分 0.16 → 0.02），到第 55 段「直觉告诉我有一个可能性……受到“概然性”的制约了吗？」之前每行都和引擎差 0.8 以內；這一段第 2 行有 `<sup>` 包著的註腳圖示（`duokan-footnote`），WebKit 把這一行撐高，行距 27.8（其他行 22.1），引擎沒有撐高，之後每行都比引擎低 3.3–4.1，第 3 個背景框也低 4.1（參考頁 2817.6、引擎 2813.5）。舊參考頁在同一行有同樣的落差，但它從第 9 段起已經錯開一行，評分對齊時差距算法不同。不到一行的差照文字對齊補不掉，框的上下緣各錯一列格子。orv:14 沒有逐行查。
>   - sherlock:63、orv:15 查到的原因都是引擎和 WebKit 本來就有的差異（CLREQ 擠壓、上標註腳圖示撐高行），兩份參考頁都量得到，新參考頁斷行更接近後才在畫面分顯現；量法沒有量錯，不改量法。
> - 測試書 S032–S035 的改前量測另見 run `s6-0400-gaps`。

# Render fidelity — s6-0400

Generated 2026-12-18T22:22:36 · scorer v6 · reference `ios27.2-1ff0ef55f2246422`

Measured: reader `~/.config/superpowers/worktrees/Yuedu-reader-retire/Yuedu-reader (retire/app c485b3ec + uncommitted changes)` · engine package `~/.config/superpowers/worktrees/YueduCoreText-retire/YueduCoreText @ local (detached 35a3bb6)`

**Goal (every book ≥ 80): MET** — 36 of 36 books pass.

| Book | Score | Dev | Holdout | Layout | Visual | Lowest chapter | Chapters | Browser / Legacy | Below 60 (spine) | Unmeasured |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---|---:|
| book-4c6b296c | **81.2** | 80.9 | 81.7 | 77.1 | 94.3 | 78.0 | 16 | 16 / 0 | — | 0 |
| redchamber-vertical | **82.8** | 82.4 | 83.4 | 81.8 | 84.5 | 71.8 | 16 | 16 / 0 | — | 0 |
| book-d53a7692 | **92.8** | 93.8 | 91.2 | 98.0 | 87.7 | 87.4 | 16 | 16 / 0 | — | 0 |
| guimi | **95.8** | 94.6 | 99.0 | 99.3 | 92.2 | 86.0 | 21 | 21 / 0 | — | 0 |
| redchamber | **95.9** | 95.0 | 97.6 | 97.9 | 93.8 | 84.7 | 18 | 18 / 0 | — | 0 |
| harry-potter | **96.4** | 95.6 | 97.9 | 99.5 | 92.9 | 80.2 | 16 | 16 / 0 | — | 0 |
| book-c0e3d541 | **97.1** | 97.4 | 96.6 | 99.9 | 92.7 | 96.1 | 16 | 16 / 0 | — | 0 |
| book-6fd6695e | **97.1** | 98.7 | 94.3 | 99.6 | 92.5 | 74.2 | 16 | 16 / 0 | — | 0 |
| book-ce879db4 | **97.2** | 97.6 | 96.5 | 99.1 | 84.9 | 89.8 | 16 | 16 / 0 | — | 0 |
| hongwu | **97.4** | 97.1 | 97.9 | 99.9 | 94.1 | 88.4 | 16 | 16 / 0 | — | 0 |
| orv | **97.4** | 97.7 | 96.8 | 99.7 | 95.2 | 94.8 | 16 | 16 / 0 | — | 0 |
| book-770f5d9a | **97.5** | 97.9 | 96.3 | 98.0 | 96.4 | 94.5 | 14 | 14 / 0 | — | 0 |
| book-16ebf943 | **97.5** | 98.6 | 95.8 | 98.3 | 96.8 | 84.8 | 16 | 16 / 0 | — | 0 |
| kusamakura | **97.5** | 97.0 | 98.6 | 98.9 | 70.6 | 90.0 | 15 | 15 / 0 | — | 0 |
| book-47e03e8c | **97.7** | 97.8 | 97.4 | 98.8 | 95.7 | 96.6 | 16 | 16 / 0 | — | 0 |
| quanzhi | **97.7** | 96.9 | 99.2 | 99.9 | 95.4 | 85.3 | 18 | 18 / 0 | — | 0 |
| ai-glossary | **97.8** | 97.8 | 97.8 | 99.3 | 96.3 | 95.4 | 16 | 16 / 0 | — | 0 |
| book-8b70d206 | **98.1** | 98.2 | 97.8 | 99.8 | 83.9 | 91.7 | 16 | 16 / 0 | — | 0 |
| game-designer | **98.1** | 97.7 | 99.0 | 99.6 | 96.6 | 79.9 | 19 | 19 / 0 | — | 0 |
| book-8fbb4b7b | **98.3** | 97.4 | 99.6 | 97.9 | 98.6 | 80.9 | 16 | 16 / 0 | — | 0 |
| book-199bcc55 | **98.3** | 98.3 | 98.2 | 98.1 | 98.4 | 94.5 | 16 | 16 / 0 | — | 0 |
| book-3804b2ae | **98.3** | 98.6 | 97.7 | 99.7 | 96.6 | 95.3 | 16 | 16 / 0 | — | 0 |
| israelsailing | **98.5** | 98.4 | 98.6 | 98.8 | 97.9 | 93.6 | 12 | 12 / 0 | — | 0 |
| mahabharata | **98.5** | 99.3 | 97.0 | 98.5 | 97.1 | 91.2 | 16 | 16 / 0 | — | 0 |
| georgia | **98.5** | 98.5 | — | 98.4 | 98.9 | 98.5 | 1 | 1 / 0 | — | 0 |
| book-376d3716 | **98.5** | 98.5 | 98.6 | 98.6 | 98.8 | 87.3 | 16 | 16 / 0 | — | 0 |
| sherlock | **98.5** | 98.7 | 98.3 | 99.2 | 97.7 | 94.8 | 16 | 16 / 0 | — | 0 |
| hail-mary | **98.8** | 98.3 | 99.9 | 99.1 | 97.8 | 87.0 | 17 | 17 / 0 | — | 0 |
| book-40e2c051 | **99.0** | 98.7 | 99.3 | 99.8 | 96.4 | 94.9 | 16 | 16 / 0 | — | 0 |
| book-0be89331 | **99.2** | 99.1 | 99.3 | 100.0 | 98.3 | 98.6 | 16 | 16 / 0 | — | 0 |
| book-772d4bf7 | **99.3** | 99.3 | 99.1 | 99.9 | 98.2 | 98.9 | 16 | 16 / 0 | — | 0 |
| book-f2209900 | **99.5** | 99.4 | 99.5 | 99.8 | 92.4 | 98.1 | 16 | 16 / 0 | — | 0 |
| the-deal | **99.6** | 99.6 | 99.7 | 99.8 | 99.1 | 98.2 | 16 | 16 / 0 | — | 0 |
| book-782cc072 | **99.6** | 99.9 | 99.3 | 99.7 | 98.8 | 96.3 | 16 | 16 / 0 | — | 0 |
| book-d3cb8cb5 | **99.8** | 99.8 | 99.6 | 99.9 | 97.2 | 98.9 | 16 | 16 / 0 | — | 0 |
| book-f0f1d275 | **99.9** | 99.9 | 99.8 | 99.9 | 99.2 | 98.9 | 16 | 16 / 0 | — | 0 |

## Where the points go

Points are book-score points: what one book loses on average to each cause.

| Cause | Points |
|---|---:|
| paint:other | 0.71 |
| paint:image | 0.54 |
| line-break | 0.46 |
| font-size | 0.28 |
| paint:background | 0.21 |
| indent | 0.18 |
| paint:border | 0.17 |
| block-gap | 0.15 |
| inline-size | 0.06 |

## Largest gaps by CSS context

| Cause | Context of the reference block | Points |
|---|---|---:|
| line-break | plain | 0.43 |
| font-size | plain | 0.26 |
| indent | plain | 0.18 |
| block-gap | plain | 0.09 |
| inline-size | plain | 0.05 |

## Engine route of the measured chapters

Browser engine: 567 chapters, mean 97.0. Legacy fallback: 0 chapters, mean —.

A chapter falls back whole when the capability scanner finds any of these; one chapter can name several.

| Fallback reason | Chapters | Books | Mean score of those chapters |
|---|---:|---|---:|

| Route as reported | Chapters |
|---|---:|
| browser | 567 |

## Reference caveats

| Book | Chapters | Caveat |
|---|---:|---|
| book-772d4bf7 | 15 | fonts still loading when the reference was measured |
| harry-potter | 8 | fonts still loading when the reference was measured |
