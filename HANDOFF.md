# 交接：fix/reader-reopen-indent（轟炸第 1 類：段首重開整頁下移）

- **目標**：讀者停在段首那一行離開，重開後回到同一行同一高度；已存的續讀、書籤、朗讀與同步位置照舊回到對的地方。
- **目前進度**：主對話裁定採方案 A，已在 Linux 改完並驗收，等主對話收尾（開 PR、合併、刪本檔）。
- **踩坑**：測試預設字型與 Roboto 下縮排框和字一樣高，重現不了；改成段首「並載入 repo 內的 `assets/fonts/NightReaderPunct-Regular.ttf`（垂直度量同 Noto Sans CJK），CI 的 Linux 沒有中文字型也量得到 8.064 的框差。
- **下一步**：主對話收尾。

## 原因（已核對原碼）

- 存位置：`lib/features/reader/text_view/geometry/text_geometry.dart:343` 在行的左端取位置。段首那一行的左端是縮排 placeholder，它的高度等於字級、對齊行底（`layout/reader_paragraph_layout.dart:184`），量到的是縮排框的上緣。`ParagraphTextMap.sourceOffsetForParagraphOffset`（`core/text_view_types.dart:728`）把縮排換成來源字 0，存下來的是「字 0，加上相對縮排框上緣的偏移」。
- 還原：`text_geometry.dart:489` 的 `paragraphOffsetForSourceOffset`（`text_view_types.dart:707`）會跳過縮排，量的是第一個正文字的框。中文字型的字框比字級高，兩個框的上緣差 6.54630 邏輯像素。
- 行首補白：補白不會出現在行首。`ParagraphTextMap` 的建構式不收 offset 0 或落在換行處的補白；補白的高度是 0、對齊行底（`reader_paragraph_layout.dart:194`）。這點只看了程式，還沒有實測。

## 資料相容結論（主對話已裁定方案 A）

- 存下來的錨點只有章、字與行內偏移，從錨點本身看不出當時量的是縮排框還是字框。
- 寫錨點的地方：
  - 經過 `locationAt`（偏移相對縮排框）：續讀進度、`readerAnchorJson`。
  - 只給字、偏移為 0 或錨線：書籤（`features/bookmark/reader_bookmarks.dart:159`）、朗讀（`features/tts/reader_tts_controller.dart:414`）、同步（`session/reader_progress_sync.dart:375`）、換源、搜尋與跳章。
- **方案 A，改存的一邊（建議）**：`locationAt` 改成量「存下來的那個來源字」的框，和還原同一條路（`paragraphOffsetForSourceOffset` 接 `textBoxTopForOffset`），做到兩邊互為反函數。
  - 還原的數字完全不變，所以書籤、朗讀、同步與所有舊錨點都回到和以前一樣的地方。
  - 但新存的段首錨點，偏移的意義從「相對縮排框」變成「相對字框」。已存的段首錨點重開時還會偏一次，要等讀者捲動後重新存才變正確，不會累積。
  - 這一項改到存下的值的意義，所以要先回報。
- **方案 B，改還原的一邊**：還原改量「那個字所在那一行最左邊的框」。
  - 舊的段首續讀進度不用遷移就能回到原位。
  - 但書籤、朗讀、同步落在縮排段第一行的字，都會比以前高約 6.5 邏輯像素。
  - 顧問認為這接近不允許的段首特判，不建議。
- 不論選哪一個：不要動還原在量不到框時退回 `?? 0.0`、存位置退回 `?? line.top` 這個不對稱，回報時註明即可。`glyphAt` 與游標的路徑也不要動。

## 已跑的驗收（Linux，合併 `origin/beta` 後）

- 改前（`48724f78a`，`lib/` 未改）：`reopen_line_anchor_test.dart` 段首與長段第一塊兩項失敗，各差 8.064，紀錄 `.local/reopen-before-linux.log`。轟炸成本 2、20 各一次 13 項全過，輸出 `.local/reader-stress/20261218-190338-735538/`、`20261218-190525-736414/`。
- 改後（`3eadfc1f9`）：
  - `tool/flutter_test.sh --no-pub` 跑交接列的 7 個測試檔 +161 全過；另 grep `readerAnchorJson`、`visualOffsetPx` 補跑 8 檔 +220 全過；`flutter analyze` 無問題。紀錄 `.local/quick-after-{1,2}.log`、`.local/analyze-after.log`。
  - 轟炸成本 2、20 各兩次 13 項全過，`bombard.py` 判讀與同成本改前逐欄相同（既有的「切色首拍像素不同」、`motion.late` 待正文 3、停住 1 照舊）。
  - 這台拖 32 時 `reopen.indent` 停在章名那行（字 0、偏移 32），沒落到縮排行（推測是字型讓章名行高和 Windows 不同）。臨時把 `tool/reader_stress/bombard.dart` 的 -32 改成 -48（不提交）停在字 7，成本 2 各跑一次：改前（`48724f78a`）邏輯位移 8.06400、字跡 rows_down {20: 512, 21: 367}；改後（`651faa3c4`）邏輯位移 0、rows_down {-1: 512, 0: 376}。輸出 `.local/reader-stress/before-drag-20261218-192149-754698/`、`20261218-192352-755816/`。
- 獨立審查：Codex（GPT-6 Luna xhigh）PASS，無要修項目（只讀審查，沒有重跑測試）。
- 只跑了 15 個相關測試檔，其餘命中 `readerAnchorJson`、`visualOffsetPx` 的測試（例如 `reader_progress_controller_test`、`reader_chapter_follow_test`、`test/screens/`）交給 PR 的 CI。
