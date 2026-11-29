# 對照 Legado：夜讀完全沒有的功能

Legado 有、夜讀整個沒有的功能，給使用者挑要做哪些。夜讀已有、只差選項的在 `legado-reading.md`、`legado-sources.md`、`settings-inventory.md`；這份只列使用者叫得出名字、自己一件事的功能。勾了的才照 `docs/agents/new-feature.md` 談定開工。

- 讀的版本：夜讀 `ab18b02f`（`beta`），Legado `2fe3ef80`（使用者的 fork）。
- 出處：`L:` 是 Legado 的 `app/src/main/java/io/legado/app/` 底下，`N:` 是夜讀的 repo 根目錄。
- 工程量是推測：小（一兩個畫面、用現有的程式）、中（新的服務或資料）、大（要新的對外介面或大量原生程式）。

## 書架與加書

- [ ] **書架分組**：自己建分組、把書分進去，書架照分組切換；現在書架只能照小說、漫畫、有聲書篩。中。備份裡 Legado 的分組讀得進來、畫面上看不到（`N:lib/core/models/book/book_group.dart`）。
- [ ] **貼網址加書**：在書架「加入」貼一本書的詳情頁網址，夜讀找出是哪個書源、抓詳情、加進書架（`L:ui/main/bookshelf/BookshelfViewModel.kt` 的 `addBookByUrl`）。小：從外面點書的連結進來已經會做（`N:lib/core/source/book_link_service.dart`），只缺入口；現在的「從網址匯入書架」收的是書架檔。
- [ ] **批次換源**：書架多選一批書、選一個書源，一次換完（`L:ui/book/manage/BookshelfManageViewModel.kt` 的 `changeSource`）。小到中：多選現在只有檢查更新與刪除（`N:lib/features/bookshelf/bookshelf_page.dart:49`），換源流程已有。
- [ ] **遠端書庫**：在自己的 WebDAV（Nextcloud、NAS、堅果雲）瀏覽資料夾、挑書加入書架，也能把本地書或匯出的書傳上去（`L:ui/book/import/remote/`、`L:model/remote/RemoteBookWebDav.kt`）。中。和「同步本地書」不同：那只搬書架上的原檔、放在夜讀自己的同步資料夾；這個是讀使用者任意資料夾裡、不在書架上的書。
- [ ] **用夜讀開啟書檔**：在檔案管理器點 TXT、EPUB、書源 JSON 選「用夜讀開啟」，直接加入（`L:ui/association/FileAssociationActivity.kt`）。小：現在只有從別的 App「分享」進來可以，「開啟」不行（`N:android/app/src/main/AndroidManifest.xml:51-66`）。
- [ ] **從別的 App 交給夜讀搜書**：在瀏覽器、聊天室選字或分享一段書名給夜讀，直接開搜尋（`L:receiver/SharedReceiverActivity.kt`）。小：現在分享進來的文字只當成要匯入的 JSON，其他跳「無法辨識」；選字選單也不會出現夜讀。
- [ ] **桌面捷徑**：長按夜讀圖示有「繼續閱讀」「開始朗讀」「書架」（`L:api/ShortCuts.kt`）。小，原生加一點；直接進閱讀器時跳過開 App 的進場要另外定（ADR 0025、0035）。

## 閱讀

- [ ] **搜尋本書正文**：在整本已下載的正文裡找字，列出每一處、點了跳過去（閱讀選單與選字選單都有）。中。
- [ ] **編輯正文**：手改這一章的字並存下。小到中。
- [ ] **反轉內容**：把這一章的字整個倒過來，對付把正文倒著放的網站。小。
- [ ] **模擬追讀**：照設定的起始日與每天章數，假裝這本書每天只更新幾章。小到中。
- [ ] **線上朗讀引擎**：照規則呼叫網路上的語音服務朗讀，引擎設定可以匯入、匯出（Legado 的 HTTP TTS）。中到大。引擎由使用者自己匯入，夜讀不附（產品界線 2、3）。
- [ ] **字典**：選字後照規則查線上字典，規則可以匯入、匯出。中。

## 書源與規則

- [ ] **QR 碼**：掃 QR 匯入書源與替換規則，把書源或一本書做成 QR 給別人掃（`L:ui/qrcode/`、`L:ui/book/info/BookInfoActivity.kt` 的 `menu_share_it`）。小到中，要加產生與掃描的套件；別人傳來的書連結夜讀已經認得。
- [ ] **規則訂閱**：記下書源清單的網址，之後一鍵更新（`L:ui/rss/subscription/RuleSubActivity.kt`）。小到中。
- [ ] **書本變數**：看或改書源替這本書存的變數，例如線路、token（`L:ui/book/info/BookInfoActivity.kt` 的 `menu_set_book_variable`）。小：資料有、沒有畫面；書源變數的面板已經有。
- [ ] **封面規則**：書源沒給封面時，照使用者填的規則去別的網站找（`L:ui/config/CoverRuleConfigDialog.kt`）。小到中：夜讀留著一個沒人用的設定值（`N:lib/core/constant/prefer_key.dart:320`）。

## 資料與手機

- [ ] **備份加密碼**：備份檔用一組密碼鎖住，裡面的網站登入資料與 AI 金鑰別人拿到也讀不出（`L:help/storage/BackupAES.kt`）。中。Legado 只加密 WebDAV 密碼那一份；夜讀的備份現在是明文 zip、含 Cookie 與金鑰（`N:lib/core/backup/backup_service.dart`），要保護到登入資料就得比 Legado 加密得多，和 Legado 互通時要另外處理。
- [ ] **換 App 圖示**：外觀設定裡從幾個圖示挑一個（`L:help/LauncherIconHelp.kt`）。小，圖要另外畫、由使用者在圖上選。
- [ ] **給其他 App 讀夜讀的書架與正文**：別的 App 透過 Android 的內容提供者查書架、目錄、正文、封面，存閱讀進度（`L:api/ReaderProvider.kt`）。大，也要改 `PRIVACY.md`；目前沒有已知的 App 在等。

## 拿不準是功能還是選項

- **漫畫的顯示選項**：顏色濾鏡、灰階、電子墨水、頁尾資訊（`L:ui/book/manga/config/`）；夜讀的漫畫偏好只有紙色與自動捲動速度。
- **書架多選的其餘動作**：批次開關自動檢查更新、加入分組、清除已下載、選取區間（Legado `bookshelf_menage_sel.xml`）。
- **長按插圖存到手機**：夜讀長按只開大圖（ADR 0050）。
- **檔案管理**：看 App 資料夾裡的檔、刪掉；和已排定的「App 內清除快取」重疊，跟著那條做。

## 不列的

- 訂閱源（`DESIGN.md`「否決過的方向」）、網頁服務（#187）、段評（#184）：已否決或已是留著的提案。
- 本機密碼：夜讀改用手機的指紋、臉或鎖屏密碼（ADR 0083）。
- 匯入舊版「閱讀」的資料夾：只有從那個舊 App 過來的人用得到，從 Legado 備份還原已經有。
- 自訂閱讀背景圖：紙紋背景圖已否決（ADR 0040）。
- Legado 自己發行用的：歡迎頁、評分、捐贈、說明頁、18+ 網址封鎖名單。
