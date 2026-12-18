# 交接：fix/reader-reopen-snap（轟炸報告第 6 類）

- **目標**：同一版面重開書時，畫面和離開時逐像素相同。之前約一半字行會往下差 1 個實體像素。捲動、跨章、跳章、選字、點字與進度的表現不變。
- **目前進度**：程式已改完（`be567eef9`，審查後補 `cebad6a1a` 換倍率時捲動位置跟著錨線那段移）。2026-12-18 在 Linux 跑完改前改後驗收，只有成本 20 的 ideal 多一步失敗，等主對話裁定，見「驗收結果」。
- **踩坑**：用 pre-commit 前要先跑 `dart format`，否則提交不會建立。
- **下一步**：主對話裁定成本 20 ideal 多出的第 196 幀能不能接受；接受後再補 `docs/research/reader-bombard.md` 第 6 類的「已修」與數字。

## 使用者已接受此做法（2026-12-18）

- 使用者原本確認的第 6 類改法是「對齊起點固定在章內」，原話「並行修」。
- 主對話說明本分支實際做法（每段高度往上補到整數個實體像素，段距多出不到 1 個實體像素）與原定做法的差別後，使用者 12-18 接受此做法，原話「第一點接受啊」。
- 否決「以章首為原點」：長章深處重開做不到（見下節）。

## 設計方向（已實作）

「固定章內起點」最後做成這個機制：文件索引把每段在文件裡佔的高度往上補到整數個實體像素。實作在 `lib/features/reader/text_view/measure/document_index.dart` 的 `pixelRatio`、`extentOf`、`_extent`。量到的 `metricsFor` 不變，量測快取、磁碟快取和 layout signature 都沒有動。

- 補齊後任兩段的上緣都差整數個實體像素。繪製只依捲動位置取整（`reader_scroll_view.dart` 的 `_shift` 沒有改），所以文件從哪一段起算，字行都落在同一組像素格上。
- 沒有採用「以章首為原點」：重開時新的量測庫是空的，章首到中心段之間的段落高度要開書時全部量過才知道，長章深處做不到。章高也不是整數像素，換章時還要另訂換基準的規則。
- 繪製（`itemExtentBuilder`）、選字和點字（`text_geometry.dart` 三處改讀 `extentOf`）、進度（`topOf`/`bottomOf`/`chapterRange`）都讀同一份補齊後的位置。
- 倍率在 `reader_text_view.dart` 的 `didChangeDependencies` 設定，取自 `MediaQuery.devicePixelRatioOf`，和整頁對齊用同一個倍率。倍率改變時，已放行的段落照新的像素格重算位置。
- 副作用：每段下方最多多出不到 1 個實體像素的空白，同一段落拆成多塊時接縫也一樣。最小行高是 1.2，行頂的行距空白比這個多，不會露出下一行的筆畫。回報時要寫明這一點。
- **跨章換基準**：像素格是整份文件共用的，捲過章界、跳章、重開都不需要換基準，也不會出現比 1 像素更明顯的跳動。

## 已跑過的驗收（be567eef9，Windows，tool/flutter_test.sh --no-pub）

- `test/features/reader/text_view/reader_pixel_grid_test.dart`（新增）：改前 1 過 2 敗，改後 3 過。
  - 改前失敗原文：段距差 198.45 實體像素，不是整數。
- `chapter_delivery_test.dart`：跳遠再定位回原字的位移原本容許 0.5，收緊為 0。
  - 改前失敗原文：位移 0.2。改後全檔 8 過，重建 10 次的位移都是 0.0。
- `layout_pump_test.dart` 47 過。
- pre-push 的 analyze 與檔名檢查通過。

## 驗收結果（2026-12-18，Linux）

改前基準是 `origin/beta` 的 `074129100`（等於 `7a2594f34` 加上 beta 修過的判讀工具，lib/test 只差本分支的改動）。改後是本分支合併 beta 後的 `5fd806938`；倍率修正 `cebad6a1a` 後成本 2 的 bombard 和先前改後輸出 586 個檔 SHA-256 全同，其餘結果沿用。兩邊都用 `READER_LIGHT_ONLY=1 FLUTTER_TEST_WALL=10m`，跑 `run.sh bombard ideal-long-light fling`，改後加 `BEFORE=<改前輸出>`。原始輸出複製在 `/var/tmp/nr-snap-results/{before,after}/`（改前 `192743`＝成本 2、`193704`＝成本 20；改後 `194419`＝成本 2、`195509`＝成本 20）。

- **重現測試**：`reader_pixel_grid_test` 在改前 1 過 2 敗（段距差 198.45 實體像素），改後全過；倍率那項改前錨線段跳 28.33 邏輯像素。
- **第 6 類（通過）**：`reopen.body.samples.full.rows_down` 改前兩個成本都是 `{0: 551, 1: 376}`，改後 `{0: 924}`；捲動座標差從 0.375 實體像素變 0。這台的改前數字和 Windows 寫在調查報告的 468／434 不同。
- **第 1 類對照**：`reopen.indent` 在這台改前改後都全為 0 位移，段首整頁下移沒有重現，這項條件在這台分不出差別。
- **轟炸其他組（通過）**：`changes` 四組的問題改前改後相同（都只有切色首拍那一筆），`motion` 八組全同；只有停點的字和行內偏移因段高略變。
- **fling（通過）**：兩個成本改前改後都是 347 幀 0 失敗。
- **ideal 成本 2（通過）**：21 對 21，`regressed` 為空。
- **ideal 成本 20（未過）**：`verdict {passed: false, before: 55, after: 56, regressed: [196]}`。在 `ee37178de` 重跑一次（輸出 `after/20261218-201456-808068`），`ideal-long-light.json` 與 `frames.jsonl` 和第一次逐位元相同，可重現。第 196 幀要求 3937.5 實體像素，改後只走 3911.59（停在已排好的前緣 45750，改前前緣 46142.8）。逐幀看，前緣常在同一捲動位置晚一幀接上下一段，那一幀前緣比改前少一段（約 −195 實體像素），196 正好落在這種幀；之後改前改後都追不上，改後每幀走 284 對改前 283.5。**推論（未驗證）**：預排條件拿補齊後的 `afterExtent` 比像素門檻，每段高一點，門檻晚一幀觸發。預排在 `layout_pipeline.dart`，不在本分支範圍。
- **raw_missing**：改後成本 20 第 372–392 幀多了 `[0, 86]`（改前 0）。兩邊都停在往回捲已排好的上緣；改後停點是整數像素，繪製比捲動位置少 1/1024 像素，理想輪裡上一段只露出 0.001 像素就被列入，判讀沒算缺段。
- **重跑一致（成本 20 未過）**：成本 2 改後兩次 586 個檔全同。成本 20 改後三次、改前兩次都只有 `bombard/resize/change.json` 的幾筆 `extent` 不同（差一段高），`bombard.json` 相同；改前就有，是工具既有的不穩定，不是這次改動造成，照契約字面這項沒過。
- **快測**：`tool/flutter_test.sh --no-pub test/features/reader` 1126 過；三個指定 widget 測試 31 過；`flutter analyze` 無問題。
- **不跑**：`test/frame_budget/` 與 `test/animation_survey/`。
- **沒測到**：實體尺寸不變、只換倍率（邏輯寬度跟著變而重排）那條路；測試只涵蓋邏輯尺寸不變的情況。
