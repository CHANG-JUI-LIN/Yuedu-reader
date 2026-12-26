# Mac 版 DMG 發行

Mac 版在 Mac App Store 以外發行：一個用 Developer ID 簽章、經 Apple 公證的 DMG，放在 [GitHub Releases](https://github.com/CHANG-JUI-LIN/Yuedu-reader/releases)。打包和發行都在 GitHub 的雲端 Mac 上跑（`.github/workflows/mac-dmg.yml`），指令在 `scripts/mac_dmg.sh`。

## 發行一版

1. 版本號在 `xcconfig/Yuedu-reader_version.xcconfig`，和 iOS 共用。
2. 寫 `Technotes/ReleaseNotes/mac-<版本>.md`，它就是發行頁的說明。沒有這個檔，發行會停下。
3. 先不勾選發行跑一次，把做好的 DMG 裝到一台登入 iCloud、帳號有 Pro 的 Mac 上：打開書選一段字按右鍵，「筆記」沒有鎖頭而且能寫。雲端 Mac 沒有登入 iCloud，測不到這一項。
4. 合併到 main 之後，在 [Actions 的「Mac DMG」](https://github.com/CHANG-JUI-LIN/Yuedu-reader/actions/workflows/mac-dmg.yml) 按 Run workflow，選 main，勾選「發行到 GitHub Releases」。

流程依序是：建置 Release 版、簽章、做 DMG、送 Apple 公證、把公證結果釘進 DMG、照使用者的步驟安裝並打開一本書，最後建立標籤 `mac-v<版本>-<build>` 和發行頁。任何一步失敗都不會發行。不勾選就只做 DMG，放在該次執行的 artifact `dmg`；`details` 裡有 dSYM、公證紀錄和測試截圖。

同一個 build 只能發行一次；要重發先升 build 號。

## 需要的密鑰

放在 repo 的 [Settings → Secrets and variables → Actions](https://github.com/CHANG-JUI-LIN/Yuedu-reader/settings/secrets/actions)。別人從 fork 開的 pull request 讀不到這些值。

| 名稱 | 內容 |
|---|---|
| `MAC_CERTIFICATE_P12` | 「Developer ID Application」憑證連同私鑰匯出的 `.p12`，轉成 base64 |
| `MAC_CERTIFICATE_PASSWORD` | 匯出 `.p12` 時設的密碼 |
| `APP_STORE_CONNECT_PRIVATE_KEY` | App Store Connect API 團隊金鑰的 `.p8` 內容 |
| `APP_STORE_CONNECT_KEY_ID` | 這把金鑰的 Key ID |
| `APP_STORE_CONNECT_ISSUER_ID` | 同一頁上方的 Issuer ID |

- 憑證只有帳號持有人（Account Holder）能建立，而且要在 [Apple 網站](https://developer.apple.com/account/resources/certificates/add)建立：Xcode 27 把帳號持有人當成 Admin，會說「This operation can only be performed by the Account Holder」（[Apple 已重現](https://developer.apple.com/forums/thread/857637)）。步驟：
  1. 產生私鑰和申請檔：`openssl req -new -newkey rsa:2048 -nodes -keyout key.pem -out yuedu.certSigningRequest -subj "/CN=Yuedu Mac DMG"`
  2. 在網站選 Developer ID Application、G2 Sub-CA，上傳申請檔，下載 `developerID_application.cer`。
  3. 合成 `.p12`：`openssl x509 -inform der -in developerID_application.cer -out cert.pem`，再 `openssl pkcs12 -export -inkey key.pem -in cert.pem -keypbe PBE-SHA1-3DES -certpbe PBE-SHA1-3DES -macalg sha1 -out cert.p12`。指定舊的加密方式，因為 macOS 的 `security import` 讀不了 OpenSSL 3 預設的格式。
  4. `base64 -i cert.p12 | pbcopy`
- 金鑰在 [App Store Connect → 使用者和存取權限 → 整合](https://appstoreconnect.apple.com/access/integrations/api) 建立，要用團隊金鑰：[個人金鑰不能用來公證](https://developer.apple.com/documentation/appstoreconnectapi/creating-api-keys-for-app-store-connect-api)。角色選 App Manager：公證之外，打包時還用它產生描述檔。`.p8` 只能下載一次。
- 缺任何一個時，DMG 改用 ad-hoc 簽章：只能在做它的那台 Mac 上試，不能發行。

不用 Apple 的雲端代管 Developer ID 憑證，因為[用 API 金鑰登入時不能拿它簽章](https://developer.apple.com/forums/thread/776036)，Apple 說這是已知問題。

## 限制

- Developer ID 發行的 App [不能用 App 內購買和「使用 Apple 登入」](https://developer.apple.com/help/account/reference/supported-capabilities-macos/)。CloudKit、鑰匙圈共享、推播可以，但要多嵌入一份 Developer ID 描述檔。Mac 版從 iCloud 認出 Pro，所以發行版用 `Targets/YueduMac/YueduMac-DeveloperID.entitlements` 簽章，描述檔由 `scripts/mac_dmg/profile.py` 向 Apple 取得。沒有密鑰時的 ad-hoc 版沒有 iCloud，會把每個人都當成沒有 Pro。
- Release 版的 bundle id 和 iOS App 相同。Mac 上已經裝了 App Store 的 iOS 版時，兩者會不會搶同一個容器，Apple 沒有文件說明，也還沒實測。
- DMG 版不會自動更新，使用者要自己回發行頁下載新版。

## 已測和沒測的

2026-12-25 在雲端 Mac（macOS 27，Apple 晶片）用 ad-hoc 簽章試跑（3.0.4 build 22）：DMG 掛載後顯示 App 和「應用程式」，複製進去能打開，匯入 EPUB、雙擊開書、翻頁、結束都正常。App 是 Intel 和 Apple 晶片通用。

還沒測：Developer ID 簽章、公證、描述檔（等密鑰）；macOS 14–26；Intel Mac；從瀏覽器下載後第一次打開的提示。
