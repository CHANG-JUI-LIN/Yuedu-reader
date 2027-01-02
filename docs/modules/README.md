# 模組開發文件

模組是一個 JSON 檔：它告訴「閱讀」去哪個網站拿書單、怎麼搜尋、怎麼用 ISBN 補資料、怎麼一章一章讀。
它**不執行 JavaScript**，只用規則引擎的規則（CSS、XPath、JSONPath、正則，和 `||` `&&` `%%` `##`），
所以匯入前就能完整檢查：哪個欄位有問題，匯入畫面會直接說。

App 內建的官方模組（`Resources/Assets/official-module-<id>.json`）跟你寫的模組是**同一種檔案、同一個驗證器**，
官方模組做得到的，你的模組也做得到。下面的範例都取自這些檔案：

| 檔案 | 示範 |
|------|------|
| `official-module-narou.json` | 排行清單、`offset` 分頁、搜尋、`reading`（在 App 內讀書）、`singleChapter` |
| `official-module-bangumi.json` | POST + `bodyEncoding: json`、`tags`、`aliases`、`excludeTags`、`contentKind` |
| `official-module-anilist.json` | GraphQL（POST JSON）、`localizations` |
| `official-module-openbd.json` | `lookup`（以 ISBN 補資料）、`isbnPrefixes` |

本文件有測試把關（`ModuleFormatDocumentationTests`）：格式多了欄位而這裡沒寫，測試就會失敗。

---

## 1. 最小的模組

```json
{
  "id": "example.newbooks",
  "title": "新書速報",
  "version": "1.0",
  "hosts": ["example.com"],
  "modules": [
    {
      "id": "new",
      "title": "新書",
      "request": { "url": "https://example.com/new.html" },
      "list": { "items": "li.book", "title": "h3@text", "url": "a@href" }
    }
  ]
}
```

加入方式：資源庫 ••• → 新增模組（從網址／從檔案／從剪貼簿），或 `yuedu://module?src=<網址>` 連結，
或設定 → 來源配置管理 → 模組 → 右上角。加入前會先顯示模組的作者、清單和**會連線的網站**，按 ✓ 才寫入。

新增模組是「閱讀Pro」的功能（官方模組、已安裝的模組和它們的更新不需要）。開發時用 Debug 版加啟動參數
`-debug-force-pro` 就能在模擬器裡加入自己的模組。

---

## 2. 頂層欄位

| 欄位 | 必填 | 說明 |
|------|------|------|
| `id` | ✓ | 代號，只能用 `A-Z a-z 0-9 . _ -`，最長 128 字。它是模組資料夾的名字，也是更新時認同一個模組的依據。官方模組的代號（`bangumi`、`anilist`、`openbd`、`openlibrary`、`narou`、`trends`、`zlibrary`、`rakuten-books`）不能用。 |
| `title` | ✓ | 名稱。 |
| `description` |  | 一兩句說明，顯示在模組頁和倉庫列表。 |
| `author` |  | 作者。 |
| `site` |  | 網站首頁，顯示在模組頁。 |
| `version` | ✓ | 數字點分版本（`1.0`、`1.2.10`）。「檢查更新」只接受比已安裝的**更高**的版本。 |
| `requiredVersion` |  | 能讀這個檔案的最低 App 版本。用到 3.0 欄位（見 §8）時至少要寫 `3.0`。 |
| `hosts` | ✓ | 模組**唯一**能連線的主機名稱。每個 `request.url` 的主機都必須列在這裡，封面也只從這些主機載入。HTTP 轉址和頁面 `<head>` 裡的 `<meta http-equiv="refresh">`（GET 才跟、只跟一次）也只會跟到這些主機；轉到別的主機時就照原頁讀，封面則當作沒有封面。寫成 `*.archive.org` 的項目只放行**轉址**：那個網域本身和它底下所有主機（Open Library 的封面會轉到 `iaNNNNNN.us.archive.org`），`request.url` 不能直接連；至少兩段（`*.org` 會被拒絕）。3.0。 |
| `rateLimit` |  | 請求頻率，跟來源配置的 `concurrentRate` 同語法：`1/1000` 是每 1000 毫秒 1 次。 |
| `modules` | ✓ | 清單（§3），可以是空陣列；最多 50 個。 |
| `search` |  | 搜尋（§3，沒有 `id`），會加進統一搜尋。 |
| `lookup` |  | 以 ISBN 查一本書（§5），用來補資料。3.0。 |
| `reading` |  | 怎麼讀它的書（§6）。沒有它，模組的書只有資料、不能讀。3.0。 |
| `reviews` |  | 讀者對一本書的評論和評分（§5.2），顯示在作品詳情的「讀者評論」。3.0.1。 |
| `detail` |  | 打開這個模組的書時，那本書自己的頁面（§5.3）：補清單沒給的簡介和標籤。3.0.2。 |
| `related` |  | 網站列的相關作品（§5.4），顯示在作品詳情的「相關作品」。3.0.2。 |
| `genre` |  | 一個分類的書（§5.5）：作品詳情點這個模組的書的分類時打開。3.0.2。 |
| `attribution` |  | 網站條款要求的署名（§7）。3.0。 |
| `icon` |  | 模組圖示的網址，主機必須在 `hosts`，不能用 `{{…}}`。顯示在資源庫的模組卡片、模組頁、選擇內容來源和搜尋來源清單；沒有或讀不到時用大家共用的拼圖符號。3.0.2。 |
| `globalParams` |  | 整個模組的參數（§3.1，寫法相同），讀者在模組頁的「設定」改一次。清單、搜尋、`lookup`、`detail`、`reviews` 的請求都能用 `{{name}}` 取它（`reading` 的頁面不帶）。只能是 `input`、`count`、`enumeration`、`constant`，不能 `followsLanguage`；名稱不能跟任何清單的參數相同，也不能是 `page`、`offset`、`keyword`、`isbn`、`id`、`url`、`tag`。3.0.2。 |
| `localizations` |  | 其他語言的名稱和說明（§7）。3.0。 |

`modules`、`search`、`lookup` 至少要有一個，不然會被拒絕（「模組沒有任何清單」）。
檔案最大 256 KB。

---

## 3. 清單（`modules[]`、`search`）

| 欄位 | 必填 | 說明 |
|------|------|------|
| `id` | 清單 ✓ | 清單代號，同一模組內不能重複；`search` 沒有 `id`。首頁欄目用它記住是哪個清單。 |
| `title` | 清單 ✓ | 清單名稱。 |
| `description` |  | 說明。 |
| `cacheDuration` |  | 秒數：這段時間內同一頁直接用快取，不再請求。模組的 `version` 一變，舊版規則抓的快取就不再使用。 |
| `params` |  | 參數（§3.1）。 |
| `request` | ✓ | 請求（§3.2）。 |
| `list` | ✓ | 從回應取出書的規則（§3.3）。 |
| `contentKind` |  | `text`（預設）或 `comic`：整個清單是漫畫。3.0。 |
| `excludeTags` |  | 這個網站的 `tags` 裡不算題材的字（如 `漫画`、`单行本`），使用標籤時排除。3.0。 |
| `isbnPrefixes` |  | 只用在 `lookup`（§5）。3.0。 |
| `detail` |  | 只用在 `search` 和 `lookup`：那本書自己的頁面，補清單沒給的簡介或標籤（§5.1）。3.0。 |
| `minKeywordLength` |  | 只用在 `search`：關鍵字至少幾個字才送出（Open Library 是 `3`）。更短的不送：搜尋時這個模組不出現，補資料時也不用書名查。3.0。 |
| `searchesAuthors` |  | 只用在 `search`：寫 `true` 表示關鍵字可以是作者名、會搜出這位作者的書。作品詳情的「作者其他作品」會用作品的第一位作者搜一次，只留作者相同的結果。不寫就只用書名搜。3.0.1。 |
| `store` |  | 只用在 `modules[]`：這個清單自己的書店頁（§3.4）。首頁上這個清單的卡片點了開書店頁，不開清單本身。3.0.2。 |

### 3.1 參數 `params[]`

| 欄位 | 必填 | 說明 |
|------|------|------|
| `name` | ✓ | 在 `request` 裡寫成 `{{name}}`。 |
| `title` |  | 首頁欄目設定畫面顯示的名稱。 |
| `type` | ✓ | 見下表。 |
| `description` |  | 說明。 |
| `value` |  | 預設值。數字會讀成文字。`page`／`offset` 參數的 `value` 是**第一頁的位置**（整數，3.0）；不寫時 `page` 從 1、`offset` 從 0 開始。 |
| `enumOptions` | `enumeration` ✓ | 選項陣列：`{ "title": "顯示名稱", "value": "送出的值" }`。選項可以加 `language`（語言標籤，3.0），見下方「跟隨語言」；也可以加 `belongTo`（3.0.2），寫法同下一列，只在另一個參數是某些值時才列出這個選項，例如某個子類型只有英語地區有。讀者選了它、之後另一個參數換掉，就改送預設值。預設的選項和 `followsLanguage` 參數的選項不能加。 |
| `followsLanguage` |  | 只用在 `enumeration`：`true` 時，讀者沒選過就用讀者「中繼資料語言偏好推薦」那個語言的選項。3.0。 |
| `belongTo` |  | 只在另一個參數是某些值時才顯示：`{ "paramName": "sort", "value": ["genre"] }`。`paramName` 必須是同一份清單（或同在 `globalParams`）的另一個參數，不能指回自己或繞成一圈。藏起來時送它的預設值，不送讀者之前填的。3.0.2。 |
| `placeholders` |  | 只用在 `input`：建議值陣列 `{ "title": "顯示名稱", "value": "填入的值" }`，欄位旁的選單點了就填入。3.0.2。 |

| `type` | 意思 |
|--------|------|
| `input` | 讀者在欄目設定裡自己輸入。 |
| `count` | 數字。 |
| `constant` | 固定值。 |
| `enumeration` | 從 `enumOptions` 選一個。 |
| `page` | 分頁頁碼，捲到底時自動加一。 |
| `offset` | 分頁位移，每次加上一頁的筆數。 |

**跟隨語言**：`followsLanguage` 的參數，選項的語言是它的 `language`，沒寫就是 `value`（例如 `zh-Hant`、`en`）。
App 先找語言完全相同的選項，再找同一語言其他文字或地區的（`zh-Hans` 代替 `zh-Hant`）；都沒有就用 `value`，再沒有就用第一個選項。
欄目設定的選單第一項是「跟隨中繼資料語言偏好推薦」，讀者選了其他選項後也能選回來。

```json
{ "name": "region", "title": "地區", "type": "enumeration", "followsLanguage": true, "value": "en",
  "enumOptions": [{ "title": "華語（繁）", "value": "zh-Hant" }, { "title": "日本", "value": "ja" },
                  { "title": "英語", "value": "en" }] }
```

`{{page}}`、`{{offset}}` 不必宣告就能用；`search` 另外可用 `{{keyword}}`，`lookup` 可用 `{{isbn}}`。
其他 `{{…}}` 都必須是宣告過的參數，否則拒絕。

### 3.2 請求 `request`

| 欄位 | 必填 | 說明 |
|------|------|------|
| `url` | ✓ | `http://` 或 `https://`，主機必須在 `hosts`。主機不能由參數組成（`https://{{site}}/` 會被拒絕）。不支援 Legado 的 `url,{…}` 選項尾巴——方法、內容、標頭各寫在自己的欄位。 |
| `method` |  | `GET`（預設）或 `POST`。 |
| `body` |  | POST 內容，可用 `{{…}}`。 |
| `headers` |  | 標頭物件，值可用 `{{…}}`。 |
| `charset` |  | 回應編碼（如 `gbk`），不寫就照回應自己說的。 |
| `bodyEncoding` |  | `form`（預設，百分號編碼）或 `json`（值會照 JSON 字串跳脫），例如 `{"keyword":"{{keyword}}"}`。3.0。 |

### 3.3 取書規則 `list`

每個值都是一條規則；`items` 先選出每一本書，其餘規則都在那一本的範圍裡讀。

| 欄位 | 必填 | 說明 |
|------|------|------|
| `items` | ✓ | 每一本書。 |
| `title` | ✓ | 書名。 |
| `author` |  | 作者。規則讀到好幾個值（例如 JSON 陣列）時是好幾位作者，最多 5 位。 |
| `cover` |  | 封面網址（只從 `hosts` 載入）。 |
| `intro` |  | 簡介。 |
| `url` |  | 書的網址。有 `reading` 時是書的目錄頁。 |
| `kind` |  | 分類。 |
| `language` |  | 語言。 |
| `aliases` |  | 其他書名（可多個值）。3.0。 |
| `tags` |  | 題材、標籤（可多個值）。3.0。 |
| `publisher` |  | 出版社。3.0。 |
| `isbn` |  | ISBN-10 或 -13；檢查碼不對的會被丟掉。可以讀到好幾個值（一個版本的 ISBN-10 和 -13），`lookup` 時任一個跟書架那本相同就算；搜尋結果最多留 5 個。網站把幾個 ISBN 寫在同一個值裡（`9787309138856,7309138856`，用 `,` `;` `/` `|` 隔開）也會分開讀。3.0。 |
| `series` |  | 系列。3.0。 |
| `seriesCovers` |  | 同系列其他冊的封面網址（可多個值），照系列順序排在這一筆後面：這一筆代表整個系列（趨勢用系列第一冊）。作品詳情把它們扇形疊在封面後面，最多 4 張。只從 `hosts` 載入。這一筆本身就是整個系列時（書名就是系列名）可以不給 `series`。3.0。 |
| `contentKind` |  | 讀到 `comic` 時這本是漫畫，其他值照清單的 `contentKind`。3.0。 |
| `id` |  | 這筆紀錄在網站上的代號。有些網站查評論用的是代號、不是書的網址；`reviews` 的請求用 `{{id}}` 取它（§5.2）。3.0.1。 |
| `volumes` |  | 這一筆代表一個系列時，系列裡的每一冊（含這一筆自己那一冊），照系列順序。寫一條在這一筆裡面選出各冊的規則（例如 `$.volumes[*]`），每一冊再用這份 `list` 自己的規則讀（`title`、`author`、`cover`、`url`…）。有 `volumes` 的卡片點下去先開系列頁、列出各冊；有 `url` 的那一冊可以點進去當成一部作品，沒有的只列出書名和封面。最多 60 冊；一冊裡面再寫的 `volumes` 不讀。3.0.1。 |

規則裡的 `{{…}}` 只能放一條規則（例如 `https://ncode.syosetu.com/{{$.ncode}}/`），由規則引擎就地讀出；
不能放參數。

### 3.4 書店頁 `store[]`

一個清單（例如一個題材）可以有自己的書店頁：好幾個欄目由上往下排，每個欄目都是這個清單本身，只是換了參數、換了排法。
首頁上這個清單的卡片（拼貼卡片、大圖卡片、類型清單…）點下去就開這一頁；探索右上的「分類」列出所有有書店頁的清單。
每個欄目的名稱是它設定的選項名稱（例如 `window` 設成 `month` 就叫「本月熱門」），已在地化的照 `localizations`。
頁面最底下再列出所有有書店頁的清單，像書店的「類型」。

| 欄位 | 必填 | 說明 |
|------|------|------|
| `layout` | ✓ | 排法，放書的排法之一：`heroCards`（主打卡片）、`multiRow`（多行橫向輪播）、`row`、`largeRow`（大型封面書架）、`heroGrid`（一大四小）、`rankedRow`、`colorBand`、`coverGrid`、`list`、`featured`。 |
| `params` |  | 這個欄目的參數值，用參數的 `name` 當鍵；選項參數只能填它有的選項。沒寫的照參數自己的 `value`。 |
| `shelves` |  | 一排書架（`layout` 要寫 `groupedShelves`，這個欄目不能有 `params`），像書店的「更多愛情」：每個書架是一份清單，點開那份清單。最多 40 個。 |

書架的欄位：

| 欄位 | 必填 | 說明 |
|------|------|------|
| `list` |  | 同一個模組另一份清單的 `id`；名稱用那份清單的名稱。沒寫就是這個清單本身。 |
| `params` |  | 那份清單的參數值，同欄目的 `params`。沒寫 `list` 時，名稱是它設定的第一個選項的名稱（例如 `subgenre` 設成 `-historical` 就叫「歷史愛情」）。 |
| `belongTo` |  | 只在這個清單的某個選項參數是某些值時才列：`{ "paramName": "region", "value": ["en"] }`，例如某個子類型只有英文維基有。值照讀者目前的設定（跟隨語言的參數照語言）。 |

欄目的名稱是「更多」加這個清單的名稱；一個書架都沒列出來的話，整個欄目不顯示。

最多 12 個欄目。

```json
"store": [
  {"layout": "heroCards", "params": {"window": "today"}},
  {"layout": "multiRow", "params": {"window": "month"}},
  {"layout": "groupedShelves", "shelves": [
    {"params": {"subgenre": "-historical"}},
    {"params": {"subgenre": "-yuri"}, "belongTo": {"paramName": "region", "value": ["zh-Hant", "zh-Hans", "ja"]}},
    {"list": "genre-mystery"}
  ]}
]
```

---

## 4. 不允許的寫法

驗證器會拒絕，並在匯入畫面說出是哪個欄位：

- `@js:`、`<js>…</js>`、`request` 的 `script` —— 除非模組宣告了 `"javascript": true`（§4.1）。`{{ }}` 裡的 JavaScript 一律不行。
- `@get:`、`@put:` —— 模組沒有變數。
- 沒宣告的 `{{…}}`。
- `request.url` 連到 `hosts` 沒列的主機，或主機由參數組成。
- 非 `http`／`https` 網址、Legado 的 `,{…}` 網址選項。
- `GET`／`POST` 以外的方法。
- 不認得的 `type`、`contentKind`、`bodyEncoding`、`localizations` 語言標籤。
- 清單代號重複、超過 50 個清單、檔案超過 256 KB。
- 用了 3.0 欄位但 `requiredVersion` 低於 `3.0` 或沒寫。
- `requiredVersion` 比使用者的 App 版本新（會請使用者更新 App）。

### 4.1 JavaScript `javascript`

網站的請求要簽名、回應是加密的，規則讀不了的時候，在頂層寫 `"javascript": true`，就可以：

- 在任何規則裡用 `@js:` 和 `<js>…</js>`，寫法跟來源配置一樣：`result` 是上一步的結果，`baseUrl` 是這一頁的網址。
  回傳字串就是字串，回傳陣列或物件會當成 JSON 給下一步（清單的 `items` 可以直接回傳陣列）。
- 在任何 `request` 加 `script`：樣板填完之後、送出之前執行。`request` 是 `{url, method, body, headers}`，
  `values` 是各個 `{{…}}` 的值；改 `request`，或回傳一個新的。

```json
"javascript": true,
"search": {
  "request": {
    "url": "https://example.com/api/search?q={{keyword}}&t={{page}}",
    "script": "request.headers['X-Sign'] = java.md5Encode(values.keyword + 'salt'); request"
  },
  "list": { "items": "@js:JSON.parse(java.aesBase64DecodeToString(JSON.parse(result).data, 'key……', 'AES/CBC/PKCS5Padding', 'iv……')).books", "title": "$.title", "url": "$.href" }
}
```

**腳本只做運算，不能連線。** 沒有 `fetch`、`XMLHttpRequest`、計時器，也沒有來源配置的 `java.ajax`、`java.connect`、
`java.webView`、`cookie`、`source`、`cache`。所有請求還是模組自己的 `request`，`script` 改出來的網址一樣只能連到 `hosts`
（連別的主機，那個請求直接失敗、不會送出）。`eval` 和 `new Function` 不能用。

`java` 有這些函式，名稱照來源配置的：

| 函式 | 說明 |
|------|------|
| `java.md5Encode(s)`、`java.md5Encode16(s)` | MD5，32 位／中間 16 位十六進位。 |
| `java.digestHex(s, 演算法)` | `MD5`、`SHA-1`、`SHA-256`、`SHA-384`、`SHA-512`。 |
| `java.HMacHex(s, 演算法, key)`、`java.HMacBase64(…)` | `HmacMD5`、`HmacSHA1`、`HmacSHA256`、`HmacSHA384`、`HmacSHA512`。 |
| `java.base64Encode(s)`、`java.base64Decode(s)` | UTF-8 文字。`base64DecodeStr` 是同一個。 |
| `java.hexEncodeToString(s)`、`java.hexDecodeToString(hex)` | |
| `java.aesEncodeToBase64String(s, key, 轉換, iv)`、`java.aesBase64DecodeToString(…)` | 轉換是 Java 的寫法（`AES/CBC/PKCS5Padding`），DES、3DES 也可以。 |
| `java.aesEncodeToString(…)`、`java.aesDecodeToString(…)` | 同上，密文是十六進位。 |
| `java.randomUUID()`、`java.encodeURI(s)`、`java.log(s)` | |

一段腳本最多跑 2 秒、最長 100 KB。跑超過時間的腳本停不下來，這個模組的腳本會整個關掉，到 App 重新啟動為止。
匯入畫面會告訴使用者這個模組會執行 JavaScript。

---

## 5. 以 ISBN 補資料 `lookup`

書架上的書有 ISBN、但缺封面、簡介或出版社時，「閱讀」會用 `lookup` 查。
`lookup` 是一個清單（§3），另外：

- `request.url` 或 `request.body` 必須含 `{{isbn}}`。
- `list.isbn` 必填：回應裡的 ISBN 要跟書架那本一致才採用。
- `isbnPrefixes`：網站有的 ISBN-13 前綴（openBD 是 `9784`）。其他書的 ISBN **不會離開裝置**。

可以補的欄位：`cover`、`intro`、`publisher`、`series`、`tags`、`aliases`。模組的 `search` 也會用書名補資料。
使用者在 設定 → 聚合設定 → 資料來源 取消勾選就不會用它補資料（搜尋在同一頁的「搜尋來源」），或在模組頁按「停用」整個關掉。

### 5.1 書的詳情頁 `detail`

有些網站的搜尋結果沒有簡介，要再開那本書自己的頁面才有（Open Library 的簡介在 `/works/<編號>.json`）。
`search` 或 `lookup` 可以加 `detail`：

```json
"detail": {
  "request": { "url": "{{url}}.json" },
  "intro": "$.description.value||$.description",
  "tags": "$.subjects[*]"
}
```

- `request` 跟 §3.2 一樣，但只能用 `{{url}}`：那筆結果的 `url`（所以 `list.url` 必填）。
  放在網址開頭時照原樣代入，放在其他地方會百分號編碼。代入後的網址一樣只能連到 `hosts`。
- `intro`、`tags`：在詳情頁上直接讀的規則（沒有 `items`），至少要有一個。
- 只在補資料時、而且只對確定是那本書的那一筆結果請求一次，不會每一列都開；
  清單已經給了簡介和標籤、或書架那本不缺這兩項時就不請求。
- 首頁清單（`modules[]`）不能用 `detail`。舊版 App 會忽略它，只是補不到這兩項。

### 5.2 讀者評論 `reviews`

作品詳情打開時，「閱讀」會問模組有沒有這本書的評論，有就在簡介和目錄下面顯示「讀者評論」，
點標題進去看全部。**只畫網站有給的東西**：沒有 `rating` 規則的評論不畫星星，沒有 `title` 就沒有標題，
沒有評論（或請求失敗）整個區段不出現。

```json
"reviews": {
  "request": { "url": "https://example.com/api/books/{{id}}/reviews?limit=100" },
  "cacheDuration": 86400,
  "ratingScale": 10,
  "list": {
    "items": "$.reviews[*]",
    "text": "$.content",
    "title": "$.headline",
    "author": "$.user.name",
    "date": "$.created_at",
    "rating": "$.score",
    "likes": "$.helpful"
  },
  "rating": {
    "score": "$.summary.average",
    "count": "$.summary.total",
    "distribution": "$.summary.stars[*]"
  }
}
```

| 欄位 | 必填 | 說明 |
|------|------|------|
| `request` | ✓ | 跟 §3.2 一樣，但只能用 `{{id}}`（那筆紀錄的 `list.id`）和 `{{url}}`（它的 `list.url`），至少要用一個。`{{url}}` 放在網址開頭時照原樣代入。代入後的網址一樣只能連到 `hosts`。 |
| `cacheDuration` |  | 秒數：這段時間內同一本書直接用上次的結果，「沒有評論」也算。建議設一天以上，否則每次打開作品詳情都會請求。 |
| `ratingScale` |  | 網站的評分滿分是多少（Bangumi 是 `10`），預設 `5`。App 一律換算成五顆星顯示。 |
| `list` | ✓ | 每一則評論的規則，見下表。 |
| `rating` |  | 這本書的整體評分，在同一頁上直接讀（沒有 `items`），見下表。 |

`list`：

| 欄位 | 必填 | 說明 |
|------|------|------|
| `items` | ✓ | 每一則評論。想排除「回覆別人的留言」就在這裡篩掉。 |
| `text` | ✓ | 內文。會轉成純文字，最長 2000 字；空的那一則略過。 |
| `title` |  | 評論自己的標題。 |
| `author` |  | 寫的人，照網站顯示的名稱。 |
| `date` |  | 日期：`2025-01-02 15:43:23`、ISO 8601、`2025-01-02`，或 1970 年起的秒數（毫秒也可以）。讀不懂的格式就不顯示日期。 |
| `rating` |  | 這位讀者給的分數，數字，滿分是 `ratingScale`。0 當作沒評分。 |
| `likes` |  | 多少人覺得有幫助，數字。有的話評論頁可以依「最有幫助」排序。 |

`rating`：

| 欄位 | 必填 | 說明 |
|------|------|------|
| `score` | ✓ | 平均分，數字，滿分是 `ratingScale`。 |
| `count` |  | 評分人數。 |
| `distribution` |  | 每一種星數各有幾人，**五個值、五星在前**。不是剛好五個值就不畫分佈條。 |

**哪一本書**：模組必須有 `search` 或 `lookup`，而且其中至少一個讀得到請求用到的 `{{id}}`／`{{url}}`。
App 照這個順序找紀錄：

1. 這本書本來就是從這個模組開的：直接用那一筆。
2. 書架那本有 ISBN：用 `lookup` 查，ISBN 相同的那一筆。
3. 用書名搜 `search`：書名（或 `aliases`）相同、作者相容、同一種內容的結果，**最多前 3 筆**，評論合在一起
   （同一本書的不同版本或不同上傳）。沒有作者的書不搜：只有書名不足以認定是同一本。

一次最多留 100 則。使用者在 設定 → 聚合設定 → 資料來源 取消勾選這個模組，或在模組頁按「停用」，就不會問它。
請在模組的 `description` 寫明：打開作品詳情時會把 ISBN 或書名送到你的網站。

### 5.2.1 正文裡的評論 `comments`

讀者讀一本書時，「閱讀」會問模組有沒有**正在讀的這一章**的評論，畫在正文裡，跟來源配置自帶的段評一樣：

- **段評**：段落最後一個字後面的則數氣泡，點了看那一段的評論。
- **熱評**：某一段下面一張卡片。
- **作者說**、**本章說**：章末的卡片；本章說點了看整章的評論。

任何書都會問：本機的 TXT／EPUB、沒有評論的線上來源、別的模組的書。來源自己已經畫了段評的章不問。
氣泡和卡片不佔正文的位置：書籤、高亮、閱讀進度不會因為評論有沒有出現而移動。樣式跟著讀者的「氣泡設定」和評論卡片模板。

```json
"comments": {
  "cacheDuration": 3600,
  "chapters": {
    "request": { "url": "https://example.com/api/books/{{id}}/chapters" },
    "list": { "items": "$.chapters[*]", "id": "$.id", "title": "$.title" }
  },
  "chapter": {
    "request": { "url": "https://example.com/api/chapters/{{chapterId}}/comments?sort={{sort}}&page={{page}}" },
    "sorts": [{ "title": "最熱", "value": "hot" }, { "title": "最新", "value": "new" }],
    "total": "$.total",
    "list": { "items": "$.list[*]", "text": "$.content", "author": "$.user", "date": "$.time", "likes": "$.likes" }
  },
  "counts": {
    "request": { "url": "https://example.com/api/chapters/{{chapterId}}/paragraphs" },
    "list": { "items": "$.paragraphs[*]", "count": "$.reviewNum", "quote": "$.text", "id": "$.segmentId" }
  },
  "paragraph": {
    "request": { "url": "https://example.com/api/chapters/{{chapterId}}/paragraphs/{{paragraphId}}?page={{page}}" },
    "list": { "items": "$.list[*]", "text": "$.content", "author": "$.user", "likes": "$.likes" }
  },
  "hot": {
    "request": { "url": "https://example.com/api/chapters/{{chapterId}}/hot" },
    "list": { "items": "$.reviews[*]", "text": "$.content", "author": "$.user", "likes": "$.likes", "quote": "$.paragraphText" }
  },
  "authorSay": {
    "request": { "url": "https://example.com/api/chapters/{{chapterId}}/author" },
    "text": "$.say", "author": "$.authorName"
  }
}
```

| 欄位 | 必填 | 說明 |
|------|------|------|
| `cacheDuration` |  | 秒數：這段時間內同一本書的章節表、同一章的每一種回答直接用上次的結果。讀者每讀一章都會問，建議設。 |
| `chapters` | ✓ | 這本書在你網站上的章節表。`request` 跟 `reviews` 一樣只能用 `{{id}}`、`{{url}}`（至少一個）；`list` 的 `items`、`id`、`title` 都必填。 |
| `chapter` | ✓ | 一章的評論（本章說）。`request` 必須用 `{{chapterId}}`（章節表給的 `id`），還可以用 `{{id}}`、`{{url}}`、`{{page}}`（從 1 開始）、`{{sort}}`。章末卡片畫第一頁的前三則。 |
| `chapter.sorts` |  | 網站有的排序（`title` 顯示、`value` 送出），第一個是預設。有 `sorts` 就要用 `{{sort}}`，反過來也是。 |
| `chapter.total` |  | `total`：這一章總共幾則，在頁面上直接讀（沒有 `items`）；`128`、`128条` 都讀得懂。卡片上的「N 條評論」。 |
| `chapter.list` | ✓ | 每一則評論，跟 `reviews.list` 一樣（`items`、`text` 必填；`rating` 不讀）。 |
| `counts` |  | 段評：這一章每一段有幾則。`list` 的 `items`、`count` 必填，另外要說是哪一段（見下）。有 `counts` 就要有 `paragraph`。 |
| `paragraph` |  | 一段的評論，寫法跟 `chapter` 一樣，`request` 必須再用 `{{paragraphId}}`。 |
| `hot` |  | 熱評：`list` 的 `items`、`text` 必填，`author`、`likes` 選填，另外要說是哪一段。一段只畫第一則。 |
| `authorSay` |  | 作者說：`text` 必填、`author` 選填，在頁面上直接讀。 |

`counts`、`hot`、`authorSay` 的 `request` 都必須用 `{{chapterId}}`。其中一個請求失敗，其他的照樣顯示。

**哪一本書**：跟讀者評論（§5.2）一樣。差別是沒有作者的書（大部分 TXT）：書名相同的搜尋結果，
要它的章節表有讀者手上八成以上的章名（至少 5 章）才算同一本。

**哪一章**：用章名對，不用「第幾個」（番外、分卷會讓位置錯開）。「第十二章 風起」「第12章：風起」「Chapter 12 風起」
是同一章。章名在你的章節表裡只有一個就對上；章名對不上但章號兩邊都只有一個也算。對不上、或有兩章可能，就不顯示評論。

**哪一段**（`counts.list` 和 `hot.list`）：讀者手上的版本跟你網站的版本分段不一定一樣，所以：

- `quote`：那一段的文字，或開頭幾個字（至少 4 個字）。讀者的章裡**只有一段**是這樣開頭的才對上。最可靠，建議一律給。
- `index`：第幾段（從 1 開始）。只有同時給了 `paragraphCount`（你這一章總共幾段，在頁面上直接讀），而且讀者這一章的段數一樣多，才會用。
  整段只有標點的（「……」「***」）也算一段；你的網站不算它們的話，`paragraphCount` 和 `index` 都不算就好，兩種算法都對得上。
- `id`：這一段在你網站上的代號，給 `paragraph` 的 `{{paragraphId}}` 用；沒寫就用 `index`。
- `title`：這一項是不是**章名**的評論。有些網站把章名當成一段來算段評（起點的段落代號是 -1、QQ閱讀是 0），
  網站直接標了就讀那個欄位（`"title": "$.isTitle"`）；要比對代號就用腳本，例如
  `"title": "$.paragraph_id@js:result == -1"`（要宣告 `"javascript": true`）。讀到的值是 true（不是空的、`false`、`0`、`no`）的那一項，
  不看 `quote` 和 `index`，氣泡畫在讀者這一章的章名後面，點下去打開 `paragraph`（`{{paragraphId}}` 是這一項的 `id`）。
  讀者這一章的正文不是從章名開始的，就不顯示。
- `hot`（只有 `counts` 有）：這一段的段評是不是網站標的**熱門**。讀到 true 的那一段，氣泡換成讀者氣泡樣式的強調顏色
  （內建樣式是紅色）。沒寫這條就沒有熱門氣泡；App 不會自己用則數判斷熱不熱門。
- `voice`（只有 `counts` 有）：這一段的段評裡**有沒有語音**。讀到 true 的那一段，氣泡換成樣式的語音版（數字下方有聲波）。
- 氣泡裡的數字最多顯示到讀者在「段評氣泡 › 數字上限」選的 99 或 999，超過就是 `99+`／`999+`。`count` 照實給就好。
- 對不上的那一段不顯示氣泡或熱評，不會掛到別段去。

請在模組的 `description` 寫明：讀者讀書時會把書名、作者（或 ISBN）送到你的網站。章名和內文不會送出。
讀者可以在 設定 → 模組 關掉「在正文顯示模組的評論」，或在「資料來源」取消勾選這個模組。

#### 寫的人、樓層、樓中樓

評論列表是 App 自己畫的，`chapter.list`、`paragraph.list`（還有 `reviews.list`）除了上表，還讀得懂這些，有給才畫：

| 欄位 | 說明 |
|------|------|
| `avatar` | 寫的人的頭像，http(s) 網址（`//` 開頭、相對網址都行）。畫在名字左邊。 |
| `badge` | 網站給這個人的稱號，例如起點的粉絲稱號（盟主、學徒），畫在名字後面的小標籤。最長 20 字。 |
| `floor` | 第幾樓。純數字（`3`、`#3`）顯示成「3 樓」，其他照原樣（`沙發`）。 |
| `id` | 這則評論在你網站上的代號，`replies` 的 `{{commentId}}`。 |
| `replyCount` | 這則評論總共幾則回覆，`12`、`12条` 都讀得懂。 |
| `quote` | 評論引用的原文（段落原文引用），畫在內文上面、左邊一條線。最長 300 字。 |
| `meta` | 網站寫在評論下面的時間和地點，例如 `11-11 22:10 · 江蘇`，照原樣畫在日期的位置；有它就不畫 `date`。最長 60 字。 |
| `images` | 評論的配圖，多個值，http(s) 網址（`//` 開頭、相對網址都行）。最多留 9 張，卡片畫前 3 張縮圖。 |
| `voice` | 語音評論的音檔網址，http(s)。卡片多一個「播放語音」，同時只放一則。 |
| `isAuthor` | 寫的人是這本書的作者時為真（`true`、`1`；`false`、`0`、空的都算假）。名字後面多一個「作者」標籤。 |
| `replies` | 這則評論下面頁面上就有的回覆：`items`、`text` 必填，`author`、`date`、`likes`、`id`、`avatar`、`badge`、`floor`、`meta`、`images`、`voice`、`isAuthor` 選填，在這則評論的範圍裡讀。最多留 20 則，卡片畫前 3 則（讀者可在 評論列表 改）。回覆不會再有回覆。 |

有 `avatar`、`badge`、`floor` 或 `isAuthor` 的評論，名字畫在內文上面（像起點的評論區），沒有就照舊畫在下面。

列表長什麼樣子是讀者的事，不是模組的：閱讀設定 → 氣泡設定 → 評論列表 調卡片、字級、哪些部分要顯示，還能寫樣式表；這些跟著主題包走。

```json
"replies": {
  "request": { "url": "https://example.com/api/comments/{{commentId}}/replies?page={{page}}" },
  "total": "$.total",
  "list": { "items": "$.list[*]", "text": "$.content", "author": "$.user", "avatar": "$.face", "badge": "$.fansTitle" }
}
```

`comments.replies`：一則評論的全部回覆。`request` 必須用 `{{commentId}}`（評論的 `id`），
還可以用 `{{chapterId}}`、`{{id}}`、`{{url}}`、`{{paragraphId}}`、`{{page}}`。有 `replies` 的話，`chapter.list` 或 `paragraph.list`
至少要有一個寫 `id`。評論有回覆時，卡片下面多一行「查看全部 N 則回覆」，點了推一頁看全部；沒有 `replies` 時，
頁面上的回覆超過 3 則才有這一行，裡面就是頁面上那些。

#### 接手來源配置的評論頁 `sourcePages`

讀者在 氣泡設定 打開「使用 App 內建評論列表」後，點**來源配置**的段評氣泡或本章說卡片，如果它要開的網址是某個模組
認得的評論頁，就改成那個模組的評論，畫在 App 的列表裡；沒有模組認得的，也不開來源的網頁，而是在 App 的列表裡說明
沒有模組能讀。開關關著時，一律照舊開來源的網頁。

```json
"sourcePages": [
  {
    "hosts": ["comments.example.net", "*.proxy.example.org"],
    "path": "^/comments$",
    "query": { "id": "bookId", "chapterId": "chapterId", "paragraphId": "paragraphId" }
  },
  { "hosts": ["example.net"], "path": "^/book/(?<id>\\d+)/chapter/(?<chapterId>\\d+)/comments$" }
]
```

| 欄位 | 必填 | 說明 |
|------|------|------|
| `hosts` | ✓ | 評論頁的主機，寫全名，或 `*.example.org`（它和底下所有名稱）。 |
| `path` |  | 正規表示式，**整個路徑**都要符合。具名群組 `(?<id>…)`、`(?<chapterId>…)`、`(?<paragraphId>…)` 就是那幾個值。 |
| `query` |  | 哪個查詢參數是哪個值：`{"chapterId": "cid"}` 讀 `?cid=…`。寫了的參數網址裡一定要有，否則不算這一頁。 |

讀得到的值只有三個：`id`（紀錄的 `{{id}}`）、`chapterId`、`paragraphId`，而且一定要讀到 `chapterId`。
有 `paragraphId` 打開 `paragraph`，沒有就打開 `chapter`。模組的請求如果還要 `{{url}}`，就接手不了。
**網址的其他部分不會讀、不會送出**：來源的評論頁網址常帶著讀者的 token，它只留在來源那邊。

### 5.3 打開一本書 `detail`（頂層）

點開這個模組列出的書時，「閱讀」會用頂層的 `detail` 讀那本書自己的頁面，補上清單沒給的簡介和標籤
（Forward 的 `loadDetail`）。跟 §5.1 寫法一樣，另外：

- `request` 必須用 `{{url}}`（那本書的 `url`，所以至少一份清單要有 `list.url`），也可以用 `globalParams`。
- `cacheDuration`：秒數，這段時間內同一本書直接用上次讀到的。只有頂層的 `detail` 讀它。
- 只問「從這個模組打開的那一本」，每次打開一次；請求失敗就照清單給的顯示。

### 5.4 相關作品 `related`

```json
"related": {
  "request": { "url": "https://example.com/api/books/{{id}}/related" },
  "cacheDuration": 86400,
  "list": { "items": "$.works[*]", "title": "$.title", "author": "$.author", "cover": "$.cover", "url": "$.href" }
}
```

| 欄位 | 必填 | 說明 |
|------|------|------|
| `request` | ✓ | 跟 `reviews` 一樣：只能用 `{{id}}`、`{{url}}`（至少一個）和 `globalParams`。 |
| `cacheDuration` |  | 秒數：這段時間內同一本書直接用上次的結果。 |
| `list` | ✓ | 每一部相關作品，跟 §3.3 的規則一樣（`items`、`title` 必填）。 |

找「哪一本書」的方式跟讀者評論（§5.2）相同。最多 30 部；那本書自己會被拿掉；網站沒給就整區不出現。

### 5.5 分類 `genre`

作品詳情會把這個模組的書的 `tags` 列成可以點的分類。點了打開一頁，列出這個模組那個分類的書：

- 有 `genre`：它是一份清單（§3，沒有 `id`），`request` 必須用 `{{tag}}`（分類的文字），可以有 `page`／`offset` 分頁。
- 沒有 `genre`：用模組的 `search` 搜這個詞（關鍵字太短、不到 `minKeywordLength` 的不搜）。
- 兩個都沒有：分類只顯示、不能點。

---

## 6. 在 App 內讀書 `reading`

有 `reading` 的模組，書可以加進書架、一章一章讀（`official-module-narou.json`）。
清單裡書的 `url` 是目錄頁。

| 欄位 | 必填 | 說明 |
|------|------|------|
| `headers` |  | 每一頁都帶的標頭（如 `User-Agent`），不能用 `{{…}}`。 |
| `charset` |  | 頁面編碼。 |
| `toc` | ✓ | 目錄規則，見下表。 |
| `content` | ✓ | 內文規則，見下表。 |

`toc`：

| 欄位 | 必填 | 說明 |
|------|------|------|
| `items` | ✓ | 每一章（或卷名）。 |
| `title` | ✓ | 章名。有章名沒網址的是卷名。 |
| `url` | ✓ | 章節網址。 |
| `nextPage` |  | 目錄下一頁的網址；空了、重複了、或讀滿 300 頁就停。 |
| `singleChapter` |  | 只有「整本只有一章」的頁面才對得上的規則（なろう的短篇：`.p-novel__body`）。先檢查它：一本書只有在頁面這麼說時才算單章，不會因為目錄讀空就當成單章。 |

`content`：

| 欄位 | 必填 | 說明 |
|------|------|------|
| `text` | ✓ | 內文，保留 HTML（`@html`），跟來源配置的正文規則一樣。 |
| `title` |  | 章名。 |
| `nextPage` |  | 一章分好幾頁時的下一頁。 |

---

## 7. 署名與多語言

`attribution`：網站條款要求的署名，顯示在模組頁。

| 欄位 | 必填 | 說明 |
|------|------|------|
| `text` | ✓ | 照網站的寫法，例如 `Supported by Rakuten Developers`。 |
| `url` |  | 署名連結，`http`／`https`。 |

`localizations`：以語言標籤（`en`、`zh-Hans`、`ja`）為鍵，值可以有 `title`、`description`，
以及 `entries`（以清單 `id` 為鍵，各自的 `title`、`description`）。App 用相同語言和文字（繁／簡）的那一份，
沒有就照原文：`zh-Hans` 不會代替 `zh-Hant`，`en` 也不會代替其他語言。`entries` 的鍵必須是存在的清單 `id`。

清單的參數也能翻譯：在該清單底下加 `params`，以參數 `name` 為鍵，值可以有 `title`、`description`，
以及 `options`（以選項的 `value` 為鍵、翻譯後的選項名為值）。鍵必須是那份清單有的參數和選項；
沒翻到的照原文。

```json
"localizations": {
  "en": {
    "entries": {
      "year": {
        "title": "Popular This Year",
        "params": {
          "region": { "title": "Region", "options": { "zh-Hant": "Chinese (Traditional)", "ja": "Japan" } }
        }
      }
    }
  }
}
```

---

## 8. 版本

`version` 是你的模組版本；`requiredVersion` 是讀它需要的 App 版本。
下列欄位是格式 3.0 才有的，用到任何一個都要 `"requiredVersion": "3.0"` 以上，
否則舊 App 會匯入後讀錯（例如把 JSON 內容百分號編碼送出）：

`attribution`、`localizations`、`lookup`、`reading`、`contentKind`、`excludeTags`、`isbnPrefixes`、`detail`、
`minKeywordLength`、`hosts` 裡的 `*.` 項目、`bodyEncoding`、`page`／`offset` 參數的 `value`、`followsLanguage`、選項的 `language`，以及 `list` 的 `aliases`、`tags`、`publisher`、`isbn`、`series`、`seriesCovers`、`contentKind`。

格式 3.0.1 才有的（要 `"requiredVersion": "3.0.1"` 以上）：`reviews`、`searchesAuthors`，以及 `list` 的 `id`、`volumes`。

格式 3.0.2 才有的（要 `"requiredVersion": "3.0.2"` 以上）：`icon`、`globalParams`、頂層的 `detail`、`related`、`genre`、清單的 `store`（含 `shelves`）、參數和選項的 `belongTo`、`placeholders`，以及 `javascript`、`request` 的 `script`、`comments`。
舊版 App 會拒絕用了 `globalParams` 的模組（它看不懂那些 `{{…}}`），其他幾個會被忽略。

---

## 9. 模組倉庫

倉庫是一個列出模組的 JSON 檔。使用者在 新增模組 → 從網址 貼上倉庫網址就能訂閱，之後在「模組」頁挑選安裝；
打開倉庫頁時會重新讀一次，有新版本的模組顯示「更新」，按了才換。更新若會連到新的網站，一定先讓使用者看過。

```json
{
  "name": "範例倉庫",
  "modules": [
    {
      "id": "example.newbooks",
      "title": "新書速報",
      "description": "範例網站的新書",
      "author": "範例作者",
      "version": "1.1",
      "url": "newbooks.json"
    }
  ]
}
```

| 欄位 | 必填 | 說明 |
|------|------|------|
| `name` | ✓ | 倉庫名稱。 |
| `modules` | ✓ | 模組陣列，最多 500 個；索引檔最大 1 MB。 |
| `modules[].id` | ✓ | 必須跟模組檔自己的 `id` 一樣，否則安裝時拒絕。同一倉庫不能重複。 |
| `modules[].title` | ✓ | 列表上的名稱。 |
| `modules[].description` |  | 說明。 |
| `modules[].author` |  | 作者。 |
| `modules[].version` | ✓ | 倉庫裡的版本，用來判斷「更新」；實際安裝的是模組檔自己的 `version`。 |
| `modules[].url` | ✓ | 模組檔網址，可以是相對於索引檔的路徑。安裝後它就是模組的訂閱網址，「檢查更新」讀它。 |

一個 JSON 若有 `modules` 而沒有 `id`，就當成倉庫；倉庫只能用網址加入（從檔案或貼上的文字沒有網址可以重新讀）。

---

## 10. 測試你的模組

1. 用 `python3 -m http.server 8000` 在電腦上開一個資料夾，模擬器的 App 可以用 `http://localhost:8000/…`
   （`127.0.0.1` 會被擋，要寫 `localhost`；`hosts` 也寫 `localhost`）。
2. 資源庫 ••• → 新增模組 → 從網址，看預覽列出的清單和網站對不對。
3. 探索 → 編輯首頁 → 新增欄目，選你的模組清單；搜尋頁試 `search`。
4. 改了檔案要提高 `version`，到模組頁按「檢查更新」。
