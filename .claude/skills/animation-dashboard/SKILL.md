---
name: animation-dashboard
description: 需要播放、逐格查看或並排展示夜讀動畫時，製作互動儀表板。
---

# 動畫儀表板

只查工作量、像素跳變或裝置卡頓時，依 `AGENTS.md` 的巡檢入口與 `docs/agents/main-thread.md` 量測。需要回放時選用現有素材或以下入口。

- 已有巡檢情境用 `bash tool/animation_survey/run_all.sh --viewer [區域…]`。用 `SURVEY_ONLY=鍵,鍵` 選段，一般巡檢照跑暖身與前置操作。字貼圖取樣會跳過暖身，限制見 `docs/agents/main-thread.md`。
- 版本並排用 `FRAME_VIEW=1 bash tool/frame_budget_compare.sh <改前提交> <量測測試檔…>`。工作量採用同次執行中未錄影的結果。
- 自訂候選或段落用下列做法。

## 自訂錄影與播放頁

1. 依 `test/support/frame_recording.dart` 檔頭，在 `test/_screens/` 寫臨時測試。整個 App 先暖身，資料庫放在獨立 isolate。依變化分別錄淺色與深色，比較候選時加入目前版本。用 `tool/flutter_test.sh test/_screens/<檔名>_test.dart`，需看回收時加環境變數 `FRAME_GC=1` 和參數 `--enable-vmservice`。
2. 核對各段的 `frames.rgba` 與 `meta.json`。需要操作前的畫面時，先錄一格再用 `onFrame` 觸發操作。需要操作耗時才傳 `tapMs`。按 `frameMs`、`phases` 核對範圍，提早結束先修正 `until`，用 `tailFrames` 補結尾靜止畫面。只有可疑或結果不一致的段落需要複測。
3. 在專案外依 `tool/frame_viewer/example.json` 寫設定檔。每段名稱對應 `phases` 的鍵，在 `notes` 用顯示名稱說明畫面和主執行緒的工作。欄位、來源與保留方式見 `tool/frame_viewer/build.py` 檔頭。
4. 執行 `python3 tool/frame_viewer/build.py <設定檔>`（Windows 用 `python`）。Linux 預設讀取 `.local/last-recording` 指向的目錄，完成後清除已用原始畫面。重建單段頁面可先設 `FRAME_VIEW_KEEP=1`。指定 `recordings` 或 `NR_SURVEY_ROOT` 時自行管理原檔。巡檢另有清理流程。

## 核對與判讀

在 T3 用 `html_preview` 檢查播放頁，確認無主控台錯誤，切換候選與淺深色後，拼圖、時間軸、分段和說明對得上。用預覽高度交給 `html_render`。保留已查看或展示的畫面、播放頁與所需素材。

- 分開看操作連同第一格、預留停頓與動畫進行中的工作量。靜止期間可做準備，也要核對是否推遲回應。換回真畫面時有色差，先定位差異及底層內容是否改變（ADR 0035、0037）。
- 比較前確認輸入、取樣與階段一致。回報具體操作、發生時刻、成因與驗證結果。
