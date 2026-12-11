# 產品基線盤點：旅程與頁面地圖

從現在的程式反向整理出夜讀的頁面地圖，並逐步走三條旅程：找書讀書、書源壞掉換源、跨裝置接續。旅程裡的摩擦分五類：多的操作、等待、重複確認、資訊斷掉、狀態不見。只看只列，不修；每一筆由使用者在看板上定分類，定了再另給修正計畫。

- **讀的版本**：`beta` 的 `d7a9933c`，下面的「檔案:行號」都是這個提交的。
- **怎麼查的**：三份唯讀探勘讀程式走完每一步，主對話抽九筆打開原始碼核對；八筆對得上，一筆不成立已拿掉。「點幾下」照程式結構推算，沒在手機上點過。
- **分類**沿用設計語言盤點的四類：**特色保留**、**通用統一**、**遺留修正**、**缺規範補上**；每筆附建議，使用者定了照改。
- **定案**：使用者 2026-12-11 在看板上定了，19 筆全照下面的建議分類；接著照分類另給修正計畫。
- **已拍板**：有 ADR、`DESIGN.md`「否決過的方向」或 `docs/design/` 規格寫明的，列在最後，不當候選。

## 頁面地圖

- **頂層**：三個分頁（書架、發現、我的），開 App 一律在書架（`lib/features/home/main_page.dart:38-58`、`:226`）。搜尋不是分頁，是分頁列上的放大鏡，推一整頁（`:476`）。
- **整頁約 40 個**；彈出層（底部面板、選單、提示框）約 60 種。入口最多的是搜尋（約 10 處）、書籍詳情（8）、閱讀器（6 以上）、書源管理（5）。
- **「我的」第一層九列**：八個入口加「檢查更新」，和 ADR 0015、0030 一致（`lib/features/settings/settings_page.dart:56-132`）。閱讀器與漫畫閱讀器的「更多 → 全域系統設定」會再推一次「我的」。
- **深度**：最深 5 下，都在書源管理「更多 → 子選單 → 項目」（見 M1）；WebDAV、書源除錯、AI 修復、閱讀器裡的換源與書籍詳情是 4 下。
- **返回**：大多回上一頁。換掉目前這一頁的有 8 處（閱讀器、漫畫、有聲書的換源；閱讀器的反轉目錄、設定編碼、從書籍詳情選章；AI 建立書源開始後；書源登入轉網頁）；閱讀器與漫畫閱讀器的返回是離開流程（問「加入書架？」）；書架、書源管理、書源編輯、替換規則在多選或編輯中，返回先退出編輯。沒有 `popUntil`、`pushAndRemoveUntil`。

```mermaid
flowchart TD
  APP(["開 App"]) --> SHELF["書架"]
  SHELF <-->|分頁列| EXPLORE["發現"]
  SHELF <-->|分頁列| MINE["我的"]
  SHELF -->|點書卡| READER["閱讀器／漫畫／有聲書"]
  SHELF -->|長按書卡| DETAIL["書籍詳情"]
  SHELF -->|放大鏡| SEARCH["搜尋"]
  EXPLORE -->|點分類| EXSHOW["分類書單"] --> DETAIL
  SEARCH -->|點結果| DETAIL
  SEARCH -->|✦| AIFIND["AI 找書"] --> DETAIL
  DETAIL -->|開始閱讀| READER
  READER -->|更多 → 換源（換掉本頁）| READER
  READER -->|更多 → 書籍詳情| DETAIL
  READER -->|更多 → 全域系統設定| MINE
  MINE --> READSET["閱讀偏好"] & APPEAR["外觀與主題"] & TTS["朗讀與語音"] & BMARK["閱讀紀錄"] & SRCMGR["書源管理"] & AISET["AI 服務"] & BACKUP["備份與同步"] & ABOUT["關於夜讀"]
  BMARK -->|點書籤| READER
  BACKUP --> SYNCSP["同步空間"] --> WEBDAV["WebDAV"]
  SRCMGR -->|點列| SRCEDIT["編輯書源"]
  SRCMGR -->|長按列| AIFIX["AI 修復"] & SRCDBG["書源除錯"] & LOGIN["登入"]
  SRCMGR -->|更多 → 子選單| GROUP["分組管理"] & AICREATE["AI 建立書源"] & BATCHFIX["修復異常書源"]
  LOGIN -->|在網站登入（換掉本頁）| WEB["網頁"]
```

## 三條旅程

### 找書讀書（書架 → 搜尋 → 書籍詳情 → 閱讀 → 加入書架）

1. 書架「加入 → 搜尋書籍」或放大鏡進搜尋；類別每次從小說開始（規格）。
2. 輸入關鍵字，結果照書源回應陸續出現，頂端有「正在搜尋 已完成/總數」（`lib/features/search/search_run.dart:41`）。
3. 點結果直接進書籍詳情，由程式挑代表書源（最新章節多 → 回應快 → 書源順序，`lib/core/models/search/search_book.dart:92`）；不讓人選書源。
4. 書架外的書在詳情頁抓書籍資訊與目錄，兩次網路都完成「開始閱讀」才出現，等的時候是骨架（`lib/features/book_detail/book_detail_provider.dart:549-601`、`widgets/book_read_capsule.dart:73`）。書名、作者、封面從搜尋帶過來，不重抓。
5. 開書：閱讀器沿用詳情頁抓好的目錄，只抓正文（`book_detail_page.dart:1369-1391`）。
6. 離開閱讀器問「加入書架？」：加入、直接退出、取消；直接退出把整本與進度刪掉（`lib/features/reader/use_cases/coordinators/reader_page_exit_coordinator.dart:72-90`、`lib/core/storage/book_storage_service.dart:49-55`）。

### 書源壞掉換源（正文抓不到 → 換源或借一章 → 接著讀）

1. 正文先讀存著的，沒有才向書源抓一次，不重試；失敗訊息如「加載章節失敗: 連線逾時」（`lib/core/storage/chapter_content_preparation_pipeline.dart:271-375`）。連線、接收各最多等 15 秒。
2. 讀到一半抓不到：浮動提示給「前往驗證」「登入」或「借源」（`lib/features/reader/screen/reader_source_remedy.dart:226-257`）。開書就失敗：錯誤頁給驗證或登入、重試、換源、單章借源、返回（`:100-150`）。
3. 換源面板：先列資料庫裡之前搜過的，再對全部啟用的書源重搜，每個抓到目錄才列出（`lib/features/book_detail/source/book_detail_change_source_provider.dart:127-188`）。
4. 選一個書源：先存好位置，只抓目標那一章驗證能讀，換掉閱讀器（`lib/features/reader/screen/reader_change_source.dart:50-96`、`lib/core/source_switch/source_switch_service.dart:346-483`）。
5. 換過去落在哪：章照「同名 → 近似章名 → 同章號 → 照比例估」，估不到也照樣停在估的那一章；章內照前後 48 字找回同一句，找不到照比例（`lib/core/models/book/chapter_alignment.dart:9-68`、`lib/features/reader/chapter/reader_content.dart:274-317`）。
6. 單章借源：選書源 → 核對同一本 → 目錄捲到估計的那一章 → 使用者點章，借來的正文蓋進這一章（ADR 0080）。

### 跨裝置接續（手機 A 讀 → 手機 B 接著讀）

1. 第一次設定：Google 點一下加系統授權畫面；WebDAV 填三欄按連線。沒有確認框，選好就全面同步（`lib/features/settings/sync_space_page.dart:131-150`、`webdav_settings_page.dart:73-105`）。
2. A 讀書：位置停住 8 秒才送，同一本至少隔 30 秒，捲動中不送（`lib/core/sync/reading_upload_pacer.dart:15-16`）。離開閱讀器、切背景時存好再送一輪；滑掉 App 沒有收尾，沒送出的要等 A 下次開 App 才補（`lib/core/sync/sync_service.dart:645-654`）。
3. B 開 App 或回前景送一輪進度：書沒開著、雲端較新、讀得比 B 遠就直接改位置，書卡進度線默默變（`lib/core/sync/progress_sync.dart:126-149`）。
4. B 開同一本：點下就抓，動畫播完最多再等 0.5 秒；等到了就直接開在 A 的位置，晚到而正文已出現才問「另一台讀到較新的地方」加「跳過去」，6 秒收起（`lib/features/reader/session/reader_progress_sync.dart:166-336`）。
5. 閱讀器開在前景時不抓，回前景才問。

## 候選

每筆：發生什麼｜出處｜建議分類。

### 找書讀書

- **J1 搜尋全部失敗時兩句話打架**：上方提示條說「N 個書源搜尋失敗」，下方仍寫「找不到相關書籍」「放寬搜尋條件或搜尋範圍後再試一次」，會讓人去改關鍵字。｜`lib/features/search/search_page.dart:534-540`、`:569-636`｜**遺留修正**
- **J2 「N 個書源」到詳情就斷了**：結果卡知道有幾個書源，詳情頁不知道；要換只能開換源面板重新搜一次。｜`lib/features/search/widgets/search_result_item.dart:109-114`、`book_detail_change_source_provider.dart:127-170`｜**缺規範補上**
- **J3 目錄抓失敗也說「已加入書架」**：抓目錄的地方把錯誤收掉，加入書架不知道目錄是空的。｜`lib/features/book_detail/book_detail_provider.dart:580-601`、`:934-953`｜**遺留修正**

### 書源壞掉換源

- **J4 抓不到正文的浮動提示沒有「換源」**：錯誤頁有換源，浮動提示只有驗證、登入、借源；要換整本得走「更多 → 換源」。｜`reader_source_remedy.dart:100-150`、`:226-257`｜**通用統一**
- **J5 手動換源不核對章名，換完也不說換到哪一章**：章名對不上時照比例估一章、不提示；自動換源有核對。ADR 0080 否決「章名對得上就自動借」時附帶說「換源換錯看得到」，程式上看不到。｜`source_switch_service.dart:236-240`、`:346-442`；`lib/core/models/book/book_logic.dart:17-26`｜**缺規範補上**
- **J6 換源面板看不出搜到第幾個、什麼時候搜完**：只有「正在搜尋可用書源...」，一列一列長出來。｜`book_detail_change_source_provider.dart:174`｜**缺規範補上**
- **J7 書架書背景下載失敗，閱讀時不知道**：失敗的任務在背景下載佇列重試，要讀到缺的那章才知道。｜`docs/design/screens.md:62`；佇列頁 `lib/features/downloads/download_manager_page.dart:64`｜**缺規範補上**

### 跨裝置接續

- **J8 提示沒按就離開，位置在背景換成另一台的**：B 看到「跳過去」沒按、沒翻頁就按返回，離開時那一輪同步把位置改成 A 的，沒有提示；ADR 0039 只寫開著的書不在背景改。｜`reader_progress_sync.dart:340-353`、`:456-457`；`lib/core/sync/sync_records.dart:169-173`；`progress_sync.dart:126-127`｜**缺規範補上**
- **J9 同步失敗只在「備份與同步」的副標看得到，也不自動重試**：閱讀器與書架沒有任何提示，下次觸發才再試；有沒有送出也看不出來。｜`sync_service.dart:773-777`、`lib/features/settings/sync_status_text.dart:16`｜**缺規範補上**
- **J10 「跳過去」的提示被別的通知蓋掉就不再出現**：出新通知時先收掉目前那個，同步提示的狀態沒清，要等下次回前景才再問。｜`lib/features/reader/screen/reader_page.dart:943`、`:346-356`｜**遺留修正**
- **J11 提示只寫「另一台讀到較新的地方」**：沒有章名、沒有時間；規格寫死這句，沒寫理由。｜`reader_page.dart:333`、`docs/design/reader.md:39`｜**缺規範補上**
- **J12 書架停在畫面上時不會更新進度**：沒有定時拉，要切背景再回來或開書才拿到；ADR 0039 只禁止讀書途中拉。｜`progress_sync.dart:136`｜**缺規範補上**
- **J13 「全面同步完成」比新書下載完成早出現**：新書下載在背景接著跑，完成提示不等它。｜`lib/core/sync/bookshelf_sync.dart:329`｜**缺規範補上**

### 頁面與返回

- **M1 書源管理有四個功能只藏在「更多 → 子選單」**：新建書源、AI 建立書源、分組管理、修復異常書源都要 5 下，只有這一條路。｜`lib/features/source_manager/widgets/source_manager_menus.dart:68`、`:135`、`:141`、`:169`｜**缺規範補上**
- **M2 閱讀紀錄點下去要整批讀完才換頁**：書籤、標註、各本書的目錄與統計讀完才推頁，中間畫面沒反應；ADR 0036 第 1 條要點下去先畫出有反應的那一格。｜`lib/features/bookmarks/bookmarks_page.dart:69-101`｜**遺留修正**
- **M3 開 App 不回到上次在讀的書**：一律在書架，閱讀中被系統關掉也一樣；ADR 0017 只寫開 App 直接進書架，沒寫要不要回到書裡。｜`main_page.dart:226`｜**缺規範補上**
- **M4 文字書與漫畫不能從左緣滑回，有聲書可以**：只有程式註解寫「維持原樣」，DESIGN 原則 6 要求拖曳返回到處一致。｜`lib/shared/navigation/book_open_route.dart:9-13`、`:60`｜**缺規範補上**
- **M5 網頁登入後返回不回登入表單**：轉網頁時換掉登入頁，返回回到打開登入的地方；程式註解寫明，ADR 0038 沒寫。｜`lib/features/source_login/source_login_page.dart:440-455`｜**缺規範補上**
- **M6 AI 建立書源開始後返回回書源管理**：輸入頁被換成建立中的修復頁；建立已轉成背景工作，回輸入頁沒有用。｜`lib/features/source_manager/ai_repair/ai_create_source_page.dart:167`｜**特色保留**

## 已拍板（不列候選）

- 開 App 直接進書架（ADR 0017）；「我的」第一層只放九個入口（ADR 0015、0030）。
- 書籍詳情先畫骨架、資訊與目錄都好了「開始閱讀」才出現（DESIGN 原則 3）。
- 日常只同步進度，新書、書源、書架增刪要按全面同步；全面同步鎖住 App、不放背景（ADR 0046、DESIGN「否決過的方向」）。
- 開書最多等 0.5 秒、沒按的「跳過去」下次回前景再問、讀書途中不拉進度、停住 8 秒才送（ADR 0039）。
- 替換規則的管理只在閱讀器裡（DESIGN 原則 5）。
- **只有規格、沒有 ADR 的**（使用者要重看時從這裡挑）：離開閱讀器問「加入書架？」、直接退出不留進度（`docs/design/reader.md:40`）；搜尋類別每次從小說開始（`docs/design/screens.md:33`）；換源清單每列只寫「共 N 章」（`screens.md:21`）。

## 未核對

- 漫畫閱讀器、有聲書的同步路徑沒有逐步走完。
- 殺掉 App 時正在寫雲端檔，會不會留下寫到一半的檔。
- 抓正文碰到不是 App 自己定義的錯誤時，畫面上寫什麼（`lib/features/reader/session/reader_runtime.dart:623-633`）。
- 換源後找不到同一句、退回章首的情況多不多。
- 停用的書源照樣能抓已加入的書的正文（`chapter_content_preparation_pipeline.dart:296-299`），是不是刻意的。
