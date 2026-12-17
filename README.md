<p align="center">
  <a href="https://bennytsai1234.github.io/Night-Reader/"><img src="docs/readme/hero.webp" width="100%" alt="夜讀：讀網路小說、漫畫、有聲書與 TXT、EPUB，書源相容 Legado。免費、開源、沒有廣告"></a>
</p>

<p align="center">
  <a href="https://github.com/bennytsai1234/Night-Reader/releases/latest"><b>下載 Android 版</b></a>
  &nbsp;·&nbsp;
  <a href="https://bennytsai1234.github.io/Night-Reader/">網站</a>
  &nbsp;·&nbsp;
  <a href="CHANGELOG.md">更新說明</a>
</p>

<br>

<p align="center"><img src="docs/readme/reading.webp" width="100%" alt="流暢：開書、換頁都不掉幀；六種風格：白天、晚上各選一個，正文可以另選，晚上可以純黑；朗讀：標出正在讀的那句，從選到的地方開始念，可以定時停"></p>

<p align="center"><img src="docs/readme/tidy.webp" width="100%" alt="隱藏廣告：長按選字按「隱藏」，套用替換規則的書都不再出現；正文整理：替換規則清掉雜訊，簡體轉成繁體，選一段字，自己的 AI 服務也能找出替換規則，網站亂換行時，替一本書打開「重新分段」；隱藏狀態列：整個螢幕都是正文；統一封面：書架上的書不用書源的封面"></p>

<p align="center"><img src="docs/readme/kinds.webp" width="100%" alt="漫畫：漫畫書源一路往下捲，CBZ 與圖片資料夾也能匯入；有聲書：一集一集聽，離開播放器也能從書架暫停、繼續，要離線聽可以選範圍下載；插圖：打開「顯示插圖」，正文與 EPUB 的圖夾在字中間"></p>

<p align="center"><img src="docs/readme/library.webp" width="100%" alt="多書源搜尋：繁簡一起找，同一本書合成一筆；換源：照章名與章號找回讀到的那一章，書籤和標註都還在。某一章抓不到時，可以只向別的書源借這一章，不用整本換源；整本下載：小說與漫畫放上書架就整本下載，沒網路也能讀；本地書：TXT、EPUB 匯入自動分章；多台同步：經 WebDAV，Android 也能用 Google 雲端硬碟"></p>

<p align="center"><img src="docs/readme/records.webp" width="100%" alt="閱讀統計：今天、本週、總計，有聲書的收聽也算；書籤：留一句記號，換源、同步後換手機也還在；標註與備忘：選字畫上底色或底線，旁邊寫一段自己的備忘；書架分組：自己建分組，一本書可以同時在好幾組"></p>

<p align="center"><img src="docs/readme/sources.webp" width="100%" alt="書源校驗：批次找出失效的書源，也能逐步除錯；AI 修復：用自己的 AI 服務修好壞掉的書源，校驗通過才換上，也能一次修一批；AI 建立書源：貼一個網址，自己的 AI 服務寫出書源，校驗通過才加入，付費、要登入的網站不建立；AI 找書：寫一段想看的，用自己的 AI 服務在書源裡搜尋、看詳情、讀章節、看書架與發現頁，推薦幾本並寫理由，看過沒推薦的也列出原因。夜讀不附書源，網路上搜「Legado 書源」，Android 上在書源網站點「一鍵導入」就會打開夜讀"></p>

<p align="center"><a href="https://github.com/bennytsai1234/Night-Reader/releases/latest"><img src="docs/readme/download.webp" width="100%" alt="下載夜讀"></a></p>

<details>
<summary><b>iOS 怎麼裝</b></summary>
<br>

同一個 [Release](https://github.com/bennytsai1234/Night-Reader/releases/latest) 附未簽章的 `.ipa`，用 AltStore 或 Sideloadly 以自己的 Apple ID 簽章安裝，免費帳號每 7 天重簽一次。iOS 版可以用夜讀開啟 TXT、EPUB 與書源 JSON，但沒有 App 內更新與分享進 App，也沒在 iPhone 上試過。

</details>

<details>
<summary><b>書源與本地書</b></summary>
<br>

夜讀不附書源，剛安裝時書架與搜尋都是空的。在 Android 上從書源網站點「一鍵導入」，或在「我的 → 書源管理」用網址、檔案、剪貼簿匯入；書源格式相容 [Legado](https://github.com/gedoor/legado)，要登入的書源照 Legado 的方式登入；Legado 的備份還原得了，書架、書源與替換規則也能和 Legado 互相匯入匯出。手邊的 TXT、EPUB 與漫畫不用書源：在書架選「加入本地書籍」，可以一次選多個 TXT、EPUB、CBZ、ZIP；漫畫資料夾（一話一個 CBZ、ZIP 或圖片資料夾）選「加入本地漫畫」。Android 與 iOS 都能貼書的網址加進書架、用夜讀開啟 TXT、EPUB；Android 上還能把別的 App 的文字分享進夜讀搜尋。

</details>

<details>
<summary><b>建置、執行與發布</b></summary>
<br>

**是什麼**：Flutter／Dart 專案 `night_reader`，App 名稱「夜讀」，套件名 `com.inkpage.reader`。Android 只發布 `arm64-v8a` APK，另附未簽章的 iOS IPA（[ADR 0003](docs/adr/0003-android-arm64-only.md)）。本機只用來寫程式與跑測試，發布用的 APK 與 IPA 都由 GitHub Actions 建置（[ADR 0002](docs/adr/0002-build-and-release-only-in-github-actions.md)）。

**環境**：Flutter 3.47.2（stable，Dart 3.13）、JDK 17；Android 要有 Android SDK，`android/local.properties` 的 `sdk.dir` 與 `flutter.sdk` 由 Flutter 自動產生。Flutter 版本以 `.github/workflows/*.yml` 的 `flutter-version` 為準，`ci.yml` 與 `android-release.yml` 兩份工作流程的設定由 CI 檢查一致。

**第一次設定與執行**

```sh
git clone https://github.com/bennytsai1234/Night-Reader.git
cd Night-Reader
git config core.hooksPath .githooks   # commit 前檢查格式、push 前跑 flutter analyze、簽出後補 sqlite3.dll
flutter pub get
flutter run                            # 接上手機或模擬器；開發版套件名 com.inkpage.reader.debug，和正式版並存
```

`lib/**/*.g.dart`（Drift 產生的程式）已進版控，不手改；改了資料表或 DAO 用 `dart run build_runner build` 重新產生，CI 會檢查產生的結果和提交一致。

**測試與檢查**：`tool/flutter_test.sh <測試檔或資料夾>` 只跑受影響的測試；`flutter analyze` 與 `dart format` 要乾淨。全套測試只在 CI 跑（`.github/workflows/ci.yml`，開 PR、PR 有新推送、推上 `beta` 時觸發）。

**本機建 APK（只做驗證，不是發布）**：`flutter build apk --release --split-per-abi --target-platform android-arm64`。沒有簽章金鑰時，release 會退回用 debug 金鑰簽，不能當正式版發。

**分支**：日常改動從 `beta`（預設分支）開分支、開 PR 回 `beta`，PR 標題用 Conventional Commits（`fix(reader): …`）；`main` 只快轉到 `beta` 上用過沒問題的提交，用來發正式版。

**發布到哪裡**：都發在 [GitHub Releases](https://github.com/bennytsai1234/Night-Reader/releases)，流程寫在 `.github/workflows/android-release.yml`，細節見 [`docs/agents/release.md`](docs/agents/release.md)。

- 測試版：`beta` 的 CI 通過後，`gh workflow run android-release.yml --ref beta -f channel=beta`，CI 把上一次發布之後 App 的改動發成預發布版（tag 形如 `v0.3.4-beta.2`）；沒有 App 改動時照常結束、不發。`-f channel=test` 只建測試 APK，不打 tag、不發布。
- 正式版：在 `beta` 推一個只改版號的提交（`pubspec.yaml` 的 `version` 升到還沒發布的版本、`CHANGELOG.md` 最上面加 `## X.Y.Z`），CI 通過後 `git push origin <這個提交>:main` 快轉 `main`，CI 建簽章 APK、打 `vX.Y.Z` tag 並以 `CHANGELOG.md` 的段落當說明發 Release。`v*` tag 只由 CI 建。
- 簽章：release APK 用 GitHub 倉庫 Secrets 裡的 `ANDROID_KEYSTORE_BASE64`、`ANDROID_KEYSTORE_PASSWORD`、`ANDROID_KEY_ALIAS`、`ANDROID_KEY_PASSWORD` 簽章；本機要簽章時把金鑰資訊放在 `android/key.properties`（已被 git 忽略）或同名環境變數，不進版控。金鑰與密碼由倉庫擁有者保管。
- iOS：同一個 Release 附未簽章 `.ipa`，要先過 iPhone 模擬器上的開 App 檢查才會附。
- 網站：`website/` 推上 `beta` 時由 `website-deploy.yml` 部署到 GitHub Pages。

更多開發規則：[AGENTS.md](AGENTS.md)（工作默契與開發設定）、[DESIGN.md](DESIGN.md)、[GLOSSARY.md](GLOSSARY.md)、`docs/agents/`（環境、模擬器、發版、合併）。

</details>

<br>

<p align="center">
  <sub>
    <a href="https://github.com/bennytsai1234/Night-Reader/issues">回報問題</a>
    &nbsp;·&nbsp;
    開發文件：<a href="AGENTS.md">AGENTS</a>、<a href="DESIGN.md">DESIGN</a>、<a href="docs/adr/">ADR</a>
    &nbsp;·&nbsp;
    <a href="LICENSE">GPL-3.0</a>
  </sub>
  <br>
  <sub>
    書源規則來自 <a href="https://github.com/gedoor/legado">Legado</a>，介面參考 <a href="https://github.com/TelegramMessenger/Telegram-iOS">Telegram iOS</a>，由 Claude 與 GPT 協助開發
  </sub>
  <br>
  <sub>夜讀不提供任何小說內容或書源，取得與使用是否合法由使用者自行確認</sub>
</p>
