# Render fidelity — release-0390

> **評分方式改版（scorer 4 → 5，擷取 extractor 2 → 3，2026-12-18，維護者同意）。**
>
> - **scorer 5（Q2，維護者 2026-12-18 選「中文用蘋方、其他用系統字型」）：** 參考頁原本一律用書指定的字型，系統裡沒有的字型由 WebKit 自己換，和引擎換的不同，量到的是兩邊換字型的差。現在參考頁和引擎用同一套：中文用蘋方，其他文字用系統字型。
> - **extractor 3（維護者 2026-12-18 選「每格擷取前等圖解碼完」）：** 參考頁每格截圖前，等畫面內的圖片解碼完（最多 5 秒），再等兩個畫面更新（最多 2 秒）。之前大圖常在還沒畫出來時就截圖，量到的是一片空白。
>
> 這份是 scorer 5 + extractor 3 的基線（run `release-0390`：套件 0.39.0、參考頁 `ios27.2-656c72e9479a5c6e`）；對照的是 run `release-0380b`（套件 0.38.0、scorer 4、extractor 2、參考頁 `ios27.2-32c823fa58959671`）。兩次之間同時有套件 0.39.0 和量法改版；分數上升主要來自參考頁字型。
>
> - 567 章平均 95.60 → 96.96；36 本書都 ≥ 80（最低 book-4c6b296c 81.17）；沒有章節低於 60（最低 redchamber-vertical:0 71.79，兩次相同）。
> - 上升最多：book-8fbb4b7b 89.20 → 98.26、book-782cc072 91.25 → 99.64、book-f2209900 91.78 → 99.45、book-40e2c051 91.85 → 98.95、hail-mary 92.36 → 98.84、book-376d3716 92.29 → 98.53（都是參考頁原本換成別的字型的書）。
> - 下降：mahabharata 99.03 → 98.47（天城文斷行，參考頁改用系統字型後兩邊斷在不同字，已知）；orv:9、sherlock:47 畫面分各降 3–6 分；book-f2209900:3 畫面分 100 → 37.5，但這章只有 0.1% 面積有顏色，總分只降 1.5。
>   - orv:9 是參考頁換字型造成的，引擎在 0.38.0 和 0.39.0 排出的位置完全相同：中文旁的彎引號在參考頁變成系統字型（寬 7.37，引擎用蘋方 9.13），中文裡的英文也變成系統字型。擷取第 4、5 版（同日，維護者同意）讓引號也用蘋方；之後還差的是引擎的兩個既有行為（CoreText 在中文裡的英文旁多加 1/8 em、CLREQ 標點擠壓），見 GAPS.md 與 `scorer6-baseline-2026-12-18.md`。
>   - sherlock:47：斷行扣分兩次都是 5.0（引擎的標點擠壓，0.39.0 以前就有）；畫面分的下降也是同一個引號字型問題，擷取第 4 版後回到 94.9（run `x4-zh`，畫面分 90.0 → 94.9）。
> - **擷取偶發空白：** 第一次擷取時 book-782cc072:0（封面）的參考頁是一片空白（frameTimeouts 0，圖片解碼回報成功），這章得 53.6。單獨重跑同一頁四種等法都畫得出來；把這章參考頁移開重抓（run `recap-782`）後 100 分，本報告是重抓後用 `--score-only` 重算的。原因未查明，記在 GAPS.md 的雜訊。
> - 注意：book-772d4bf7（15 章）和 harry-potter（8 章）量參考頁時字型還沒載完（報告 caveats）。

Generated 2026-12-18T20:14:21 · scorer v5 · reference `ios27.2-656c72e9479a5c6e`

Measured: reader `~/.config/superpowers/worktrees/Yuedu-reader-retire/Yuedu-reader (retire/app 9543e636 + uncommitted changes)` · engine package `~/.config/superpowers/worktrees/YueduCoreText-retire/YueduCoreText @ local (detached a8c82e8)`

**Goal (every book ≥ 80): MET** — 36 of 36 books pass.

| Book | Score | Dev | Holdout | Layout | Visual | Lowest chapter | Chapters | Browser / Legacy | Below 60 (spine) | Unmeasured |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---|---:|
| book-4c6b296c | **81.2** | 80.9 | 81.7 | 77.1 | 94.3 | 78.0 | 16 | 16 / 0 | — | 0 |
| redchamber-vertical | **82.8** | 82.4 | 83.4 | 81.8 | 84.4 | 71.8 | 16 | 16 / 0 | — | 0 |
| book-d53a7692 | **92.8** | 93.8 | 91.2 | 98.0 | 87.7 | 87.4 | 16 | 16 / 0 | — | 0 |
| guimi | **95.0** | 94.0 | 97.7 | 98.0 | 92.0 | 86.0 | 21 | 21 / 0 | — | 0 |
| redchamber | **95.8** | 95.0 | 97.6 | 97.8 | 93.9 | 84.7 | 18 | 18 / 0 | — | 0 |
| harry-potter | **96.4** | 95.6 | 97.9 | 99.5 | 92.9 | 80.2 | 16 | 16 / 0 | — | 0 |
| book-6fd6695e | **96.8** | 98.4 | 94.1 | 99.4 | 92.0 | 74.4 | 16 | 16 / 0 | — | 0 |
| book-c0e3d541 | **97.1** | 97.4 | 96.6 | 99.9 | 92.7 | 96.1 | 16 | 16 / 0 | — | 0 |
| book-ce879db4 | **97.2** | 97.6 | 96.5 | 99.1 | 84.9 | 89.8 | 16 | 16 / 0 | — | 0 |
| quanzhi | **97.2** | 96.5 | 98.6 | 99.1 | 95.3 | 85.2 | 18 | 18 / 0 | — | 0 |
| hongwu | **97.4** | 97.1 | 97.9 | 99.9 | 94.1 | 88.4 | 16 | 16 / 0 | — | 0 |
| orv | **97.4** | 97.7 | 96.8 | 99.6 | 95.3 | 94.8 | 16 | 16 / 0 | — | 0 |
| book-770f5d9a | **97.5** | 97.9 | 96.3 | 98.0 | 96.4 | 94.5 | 14 | 14 / 0 | — | 0 |
| book-16ebf943 | **97.5** | 98.6 | 95.8 | 98.3 | 96.9 | 84.8 | 16 | 16 / 0 | — | 0 |
| kusamakura | **97.5** | 97.0 | 98.6 | 98.9 | 70.6 | 90.0 | 15 | 15 / 0 | — | 0 |
| book-47e03e8c | **97.7** | 97.9 | 97.4 | 98.8 | 95.8 | 96.8 | 16 | 16 / 0 | — | 0 |
| ai-glossary | **97.8** | 97.8 | 97.8 | 99.3 | 96.3 | 95.4 | 16 | 16 / 0 | — | 0 |
| game-designer | **98.1** | 97.7 | 98.9 | 99.6 | 96.6 | 79.9 | 19 | 19 / 0 | — | 0 |
| book-199bcc55 | **98.1** | 98.1 | 98.1 | 97.7 | 98.4 | 93.7 | 16 | 16 / 0 | — | 0 |
| book-8b70d206 | **98.1** | 98.2 | 97.8 | 99.8 | 83.9 | 91.7 | 16 | 16 / 0 | — | 0 |
| book-3804b2ae | **98.1** | 98.6 | 97.4 | 99.6 | 96.4 | 94.3 | 16 | 16 / 0 | — | 0 |
| book-8fbb4b7b | **98.3** | 97.4 | 99.6 | 97.9 | 98.6 | 80.9 | 16 | 16 / 0 | — | 0 |
| sherlock | **98.4** | 98.8 | 97.8 | 99.2 | 97.5 | 92.3 | 16 | 16 / 0 | — | 0 |
| israelsailing | **98.5** | 98.4 | 98.6 | 98.8 | 97.9 | 93.6 | 12 | 12 / 0 | — | 0 |
| mahabharata | **98.5** | 99.3 | 97.0 | 98.5 | 97.1 | 91.2 | 16 | 16 / 0 | — | 0 |
| georgia | **98.5** | 98.5 | — | 98.4 | 98.9 | 98.5 | 1 | 1 / 0 | — | 0 |
| book-376d3716 | **98.5** | 98.5 | 98.6 | 98.6 | 98.8 | 87.3 | 16 | 16 / 0 | — | 0 |
| hail-mary | **98.8** | 98.3 | 99.9 | 99.1 | 97.8 | 87.0 | 17 | 17 / 0 | — | 0 |
| book-40e2c051 | **99.0** | 98.7 | 99.3 | 99.8 | 96.4 | 94.9 | 16 | 16 / 0 | — | 0 |
| book-0be89331 | **99.2** | 99.1 | 99.3 | 100.0 | 98.3 | 98.5 | 16 | 16 / 0 | — | 0 |
| book-772d4bf7 | **99.3** | 99.3 | 99.2 | 100.0 | 98.2 | 98.9 | 16 | 16 / 0 | — | 0 |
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
| line-break | 0.51 |
| font-size | 0.28 |
| paint:background | 0.21 |
| indent | 0.18 |
| paint:border | 0.16 |
| block-gap | 0.15 |
| inline-size | 0.06 |

## Largest gaps by CSS context

| Cause | Context of the reference block | Points |
|---|---|---:|
| line-break | plain | 0.48 |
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
