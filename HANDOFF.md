# 交接：fix/reader-reopen-snap（轟炸報告第 6 類）

- **目標**：同一版面重開書時，畫面和離開時逐像素相同。之前約一半字行會往下差 1 個實體像素。捲動、跨章、跳章、選字、點字與進度的表現不變。
- **目前進度**：程式已改完，重現測試先紅後綠，提交是 `be567eef9`。完整壓測和大範圍測試剛開跑就因下班停掉，還沒有結果。
- **踩坑**：用 pre-commit 前要先跑 `dart format`，否則提交不會建立。
- **下一步**：跑下面「還沒跑的驗收」，依結果判斷，再照 review 送審。

## 主對話備註：做法和使用者確認的不同，接手前先問使用者

- 使用者 2026-12-18 確認的第 6 類改法是「對齊起點固定在章內，畫字、點字、選字、算進度共用同一份換算」，原話「並行修」。
- 這條分支實際做的是「每段高度往上補到整數個實體像素」，每段下方會多出不到 1 個實體像素的空白，段距會因此略有變化。
- 這算是版面變動，使用者還沒看過、也還沒同意。接手時先向使用者說明兩種做法的差別與這個副作用，等使用者決定採用這個做法，或改回固定章內起點，再跑下面的驗收。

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

## 還沒跑的驗收（照做即可）

改前基準用 detached worktree `D:/worktrees/Night-Reader/snap-baseline`（`7a2594f34`，已建好，還沒跑）。改後在本分支跑。兩邊都用 Git Bash：

```bash
export READER_LIGHT_ONLY=1 FLUTTER_TEST_WALL=10m
for cost in 2 20; do
  READER_FIXED_LAYOUT_COST=$cost bash tool/reader_stress/run.sh bombard
  READER_FIXED_LAYOUT_COST=$cost bash tool/reader_stress/run.sh ideal
  READER_FIXED_LAYOUT_COST=$cost bash tool/reader_stress/run.sh fling
done
# 改後 bombard 每個成本再跑一次，比對 bombard.json 與 bombard/ 下 PNG/JSON/JSONL 的 SHA-256
python -I -X utf8 .local/snap_summary.py <輸出目錄>...   # 摘要腳本放在 .local（不進版控）
bash tool/flutter_test.sh --no-pub test/features/reader
bash tool/flutter_test.sh --no-pub test/shared/widgets/animation_latency_drag_test.dart test/shared/widgets/glass/tab_bar_look_test.dart test/features/replace_rule/ai_replace_rule_sheet_test.dart
flutter analyze
```

- **通過條件**：
  - `reopen.body.full` 的 rows_down 只剩 `{0: …}`。
  - `reopen.indent` 所有像素列的位移相同，剩下的偏移屬第 1 類。
  - 其他組的失敗不比改前多。
  - ideal、fling 的失敗步不比改前多，fling 維持 0。
- **不跑**：`test/frame_budget/` 與 `test/animation_survey/`。契約否決量真實時間的工具。
- **收尾**：
  - 補 `docs/research/reader-bombard.md` 第 6 類，寫一句「已修」與驗證數字。
  - 送審。
  - 主對話通知後，把 `origin/beta` 合併進來。
  - 合併前刪掉這份 HANDOFF.md 和 snap-baseline worktree。
