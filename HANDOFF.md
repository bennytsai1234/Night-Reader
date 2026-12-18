# 交接：fix/reader-reopen-indent（轟炸第 1 類：段首重開整頁下移）

- **目標**：讀者停在段首那一行離開，重開後回到同一行同一高度；已存的續讀、書籤、朗讀與同步位置照舊回到對的地方。
- **目前進度**：`lib/` 還沒改。只新增了 `test/features/reader/text_view/reopen_line_anchor_test.dart`，這個檔案還沒能重現問題（見踩坑）。改前的轟炸基準已經跑過（見下）。
- **踩坑**：用測試預設字型，或在測試裡把 `sans-serif` 換成 Flutter 附的 Roboto，段首存下的行內偏移都是 0.5，表示縮排框和第一個字一樣高，5 項測試在改前全部通過，沒有重現。Roboto 可能根本沒有套進正文，下一步要先確認這點。
- **下一步**：先讓重現測試在改前失敗，再等主對話裁定要改存位置還是改還原位置（見下），才動 `lib/`。

## 原因（已核對原碼）

- 存位置：`lib/features/reader/text_view/geometry/text_geometry.dart:343` 在行的左端取位置。段首那一行的左端是縮排 placeholder，它的高度等於字級、對齊行底（`layout/reader_paragraph_layout.dart:184`），量到的是縮排框的上緣。`ParagraphTextMap.sourceOffsetForParagraphOffset`（`core/text_view_types.dart:728`）把縮排換成來源字 0，存下來的是「字 0，加上相對縮排框上緣的偏移」。
- 還原：`text_geometry.dart:485` 的 `paragraphOffsetForSourceOffset`（`text_view_types.dart:707`）會跳過縮排，量的是第一個正文字的框。中文字型的字框比字級高，兩個框的上緣差 6.54630 邏輯像素。
- 行首補白：補白不會出現在行首。`ParagraphTextMap` 的建構式不收 offset 0 或落在換行處的補白；補白的高度是 0、對齊行底（`reader_paragraph_layout.dart:194`）。這點只看了程式，還沒有實測。

## 資料相容結論（需要主對話裁定，屬於停止條件）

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

## 已跑的驗收（改前，HEAD 7a2594f34，Windows）

- 轟炸 `READER_LIGHT_ONLY=1 FLUTTER_TEST_WALL=10m READER_FIXED_LAYOUT_COST=2 bash tool/reader_stress/run.sh bombard`：13 項全過，輸出在 `.local/reader-stress/20261218-171436-2008/`。
- 同上 `=20`：13 項全過，輸出在 `.local/reader-stress/20261218-171838-2660/`。兩個成本的 reopen 數字相同：
  - `reopen.indent`：字 7，偏移 -7.0424；`tops` 為 [8.81383, 2.26753]；重開後實體位移 17.375，邏輯位移 6.54630，`rows_down` 為 {17: 469, 18: 425}。
  - `reopen.body`：字 53，邏輯位移約 0，`rows_down` 為 {0: 468, 1: 434}（第 6 類）。
  - 既有異常，修之前就有：`changes.style.issues` 有「切色首拍像素不同」；`motion.late.counts` 為 {待正文: 3, 停住: 1}。
- 新測試 `bash tool/flutter_test.sh --no-pub test/features/reader/text_view/reopen_line_anchor_test.dart`：5 項全過（沒有重現），紀錄在 `.local/reopen-test-before2.log`。

## 還沒跑的驗收

- 重現測試改成在改前會失敗。做法擇一：確認 Roboto 有套進正文；或在測試裡用 `ParagraphTextMap` 加一個高度和字框不同的縮排 placeholder 直接比兩個框；或比照 `loadScreenshotFonts` 的作法，但要注意 CI 的 Linux 上不一定有中文字型。
- 主對話裁定後修改 `lib/`，重跑上面那個測試，以及 `test/features/reader/text_view/chapter_delivery_test.dart`、`test/features/reader/reader_reopen_progress_test.dart`、`test/features/reader/reader_more_bookmark_test.dart`、`test/features/reader/reader_progress_sync_test.dart`、`test/features/reader/text_view/reader_text_selection_test.dart`、`test/features/reader/text_view/layout_pump_test.dart`。
- `flutter analyze`。
- 兩個成本各跑兩次轟炸，判讀用 `python -I -X utf8 tool/reader_stress/bombard.py <輸出目錄>/bombard`。通過標準：`reopen.indent` 的邏輯位移為 0、字跡位移只剩 0 或 1。
- `docs/research/reader-bombard.md` 第 1 類補一句「已修」與驗證數字，並更新 `#L342`、`#L484` 的連結。
