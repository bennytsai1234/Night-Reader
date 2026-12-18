---
name: animation-dashboard
description: 需要播放、逐格查看或並排展示夜讀動畫時，製作互動儀表板。
---

# 動畫儀表板

只查工作量、像素跳變或裝置卡頓時，依 `AGENTS.md` 的巡檢入口與 `docs/agents/main-thread.md` 量測。需要回放時選用現有素材或以下入口。

- 已有巡檢情境用 `bash tool/animation_survey/run_all.sh --viewer [區域…]`。用 `SURVEY_ONLY=鍵,鍵` 選段，暖身與前置操作照跑。量字貼圖時才限定單一鍵，因為整個程序共用貼圖。這時用 `SURVEY_GLYPH=1`，與回收取樣分開跑。
- 版本並排用 `FRAME_VIEW=1 bash tool/frame_budget_compare.sh <改前提交> <量測測試檔…>`。工作量採用同次執行中未錄影的結果。
- 自訂候選或段落用下列做法。

## 自訂錄影與播放頁

1. 依 `test/support/frame_recording.dart` 檔頭，在 `test/_screens/` 寫臨時測試。整個 App 先暖身，資料庫放在獨立 isolate。每個候選含目前版本，依變化分別錄淺色與深色。用 `tool/flutter_test.sh test/_screens/<檔名>_test.dart`，需看回收時加環境變數 `FRAME_GC=1` 和參數 `--enable-vmservice`。
2. 核對各段的 `frames.rgba` 與 `meta.json`。按實際 `frameMs`、`phases` 確認從操作前到動畫結束後的靜止畫面都錄到。條件提早成立時補足 `tailFrames`。只有可疑或結果不一致的段落需要複測。
3. 在專案外依 `tool/frame_viewer/example.json` 寫設定檔。每段名稱對應 `phases` 的鍵，在 `notes` 說明畫面和主執行緒的工作。欄位、來源與保留方式見 `tool/frame_viewer/build.py` 檔頭。
4. 執行 `python tool/frame_viewer/build.py <設定檔>`。Linux 預設讀取 `.local/last-recording` 指向的目錄，完成後清除已用原始畫面。需要重建時先設 `FRAME_VIEW_KEEP=1`。

## 核對與判讀

在 T3 用 `html_preview` 檢查播放頁，確認無主控台錯誤，切換候選與淺深色後，拼圖、時間軸、分段和說明對得上。用預覽高度交給 `html_render`。保留已查看或展示的畫面、播放頁與所需素材。

- 分開看操作連同第一格、預留停頓與動畫進行中的工作量。靜止期間可做準備，也要核對是否推遲回應。換回真畫面時有色差，先定位差異及底層內容是否改變（ADR 0035、0037）。
- 比較前確認輸入、取樣與階段一致。重建突增用 `FRAME_ATTRIBUTE=1` 定位，排版用 `FRAME_PHASES=1`。回收發生的格次受環境影響。
- 桌機 8 毫秒只供比較工作量。主執行緒卡頓用限速模擬器確認，繪製與實際觀感看手機（ADR 0036、0096）。回報具體操作、發生時刻、成因與驗證結果。
