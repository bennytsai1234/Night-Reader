# 哪些工作佔主執行緒

判斷掉幀是誰造成的、說某件工作會不會卡動畫之前先看這份。只有在主執行緒（主 isolate）上跑的工作會讓動畫掉幀；在背景 isolate 跑的再重也不會，除了它把結果送回主執行緒的那一段。

「背景」有兩種意思，要分清楚：在**背景 isolate** 跑，和在主執行緒上用 `Future`、`unawaited` 不等它跑。後者只是不擋住呼叫的人，計算照樣佔主執行緒，照樣會卡動畫。

## 在背景 isolate（不會卡動畫）

- **書源 isolate**（ADR 0028、0034）：書源的網路、解析、規則 JS。**檢查書架更新**整段（含目錄比對與寫回，`BookUpdateService`）。**書架自動下載**與手動下載的規劃、抓章、存正文（`download_executor.dart` 的 `…InSourceIsolate`）。搜尋、換源、發現的抓取也在這裡。
- **網路 isolate**（`SourceIo`，ADR 0034）：替停住的書源 isolate 發請求、讀快取。
- **內容轉換 worker**（常駐，`ReaderContentTransformWorker`）：閱讀器每一章的替換規則、重分段、繁簡轉換、切段落與雜湊。替換規則的逾時在主執行緒計時（每開始一條規則收一則訊息、重設計時器），跑超過就結束 worker 重開。
- **資料庫 isolate**（drift 的 `DriftIsolate`）：SQL 本身。
- **一次性的 `Isolate.run`／`compute`**：同步的合併計算、正文前處理、規則階段的正文替換、排版快取讀寫、繁簡字典解析、EPUB 解析、還原備份解碼、匯入書源解析、字型雜湊、本地書的原檔指紋與同步本地書的壓縮解壓（`local_book_fingerprint.dart`、`local_book_sync.dart`）。

## 在主執行緒（會卡動畫）

- **畫面**：建構、排版、繪製；閱讀器的分頁與量字（要用 `dart:ui`）。
- **多台手機同步**（`SyncService`）：讀這台的資料、套用到資料庫與畫面在主執行緒；解 JSON、算指紋、比對在背景 isolate（`sync_merge.dart`）。日常只同步閱讀進度，其他資料只在全面同步時才同步（ADR 0046）。同步本地書的上傳下載在主執行緒等網路，讀檔、壓縮與算指紋在背景 isolate；期間進度框鎖住 App。
- **背景工作送回主執行緒的那一段**：收到的結果要複製進來（上千章的目錄、正文）；資料表改了，`watch()` 重查的結果要轉成物件、畫面跟著重建；`AppEventBus` 的 `upBookshelf` 會讓書架重讀。這幾件通常很小，懷疑它們之前先量。
- Cookie 檔與限流、WebView（書源 isolate 經代理用主 isolate 的）；合併搜尋結果、寫搜尋快取（ADR 0028）。
- **記憶體回收**：新生區每次幾毫秒，多半塞得進兩幀之間；舊生區標記完的收尾一次十幾毫秒，動畫播放中由低延遲模式擋下、靜止後才做（ADR 0036「動畫播放中不做舊生區回收」）。幀預算加 `FRAME_GC=1` 看每一幀有沒有回收、是哪一種。

## 怎麼確認

- 讀程式：找 `SourceIsolate.run`、`Isolate.run`、`compute`。呼叫端自己的流程不會因為裡面呼叫了 `BookSourceService` 就跟著搬過去，要整段寫成背景 isolate 的工作才算（ADR 0028；下載曾經漏在這裡）。
- 量：用幀預算（`tool/frame_budget_compare.sh`）看超過上限的那幾幀是誰在重建、主執行緒在做什麼，不要只憑推測。
- 繪製執行緒的建字貼圖（橫向平移或字縮放落在像素之間時補建）不在主執行緒、幀預算看不到：用 `SURVEY_GLYPH=1 SURVEY_ONLY=<一個鍵> bash tool/animation_survey/run_all.sh <區>` 逐格量（字貼圖整個程序共用，一次一個鍵；不和 `FRAME_GC=1` 一起開；這個模式不暖身，主執行緒時間偏大，只看補建字貼圖那一項），或照 `test/support/glyph_atlas.dart` 檔頭在電腦上量，判斷要不要對齊整數像素（`PixelTranslation`）。
- 背景模糊與系統原生程式（第一次載入瀏覽器元件、查「其他 App 處理文字」）電腦上量不到，要用手機追蹤。
- 讀比較表：「動畫中超過 8ms 的幀」與「動畫中最忙一幀」看這次改動讓動畫中變重還是變輕；要說哪裡會卡，打開完整輸出，照 ADR 0096 看那幾幀是卡一下、慢得穩定還是時快時慢，不拿幀數說卡不卡。同時看兩個和機器快慢無關的訊號。「動畫中重建元件數」：動畫自己的 `AnimatedBuilder`、`SlideTransition` 每幀一～十幾個是預期，上百個就是動畫中在重建整頁或整組內容，ADR 0037 的「靜止時準備」沒做到。「動畫中舊生區回收停頓」（`FRAME_GC=1`）出現就代表動畫中做了舊生區回收的收尾。電腦上「超過上限的幀數」會跟著負載大幅跳動，同一份程式兩次可以差到好幾倍（漫畫連續甩動就量過），這時改前改後各跑三次（`FRAME_REPEAT=3`），看每一次的幀數與中位數；改前自己各次差很多、或工具提醒有別的 `flutter_tester` 在跑的那一輪不採用。`FRAME_ENV` 出現時機器的頻率上限被壓低或加速關閉，幀數會偏高，只比同一時段的改前改後。排版要看時間落在哪一步用 `FRAME_PHASES=1`；`FRAME_ATTRIBUTE=1` 會記重建起點，數字會變大，只拿來找是誰。

## CI 的工作量檢查

CI 的「Frame work gate」那幾台照 ADR 0037「CI 怎麼擋」，對 `test/frame_budget/` 每段量測摘要比動畫中單幀的重建、重畫、排版數，並擋動畫中的同步讀寫檔。每段摘要多印一行 `FRAME_WORK <摘要>：動畫中 N 幀，單幀最多 重建 …（第 i 幀）、重畫 …、排版 …`，通過時也印。

- **跑**：一次一個檔，`FRAME_GATE=1 tool/flutter_test.sh --run-skipped -t frame_budget test/frame_budget/<檔>`。只比、不寫檔。排版數只在設了 `FRAME_GATE` 時數。
- **看失敗**：測試結束時一次列出，每項一行：`「<測試>／<摘要>」：動畫中第 i 幀重建 650 個，上限 27`，或 `動畫中第 6 幀同步讀寫檔 readAsStringSync <路徑>` 加上堆疊裡 App 與測試的幾層。重建多了上百個多半是動畫中整頁或整組內容在重建（ADR 0037 策略二沒做到），用 `FRAME_ATTRIBUTE=1` 找重建起點；同步讀寫檔照堆疊改成非同步，或移到靜止時做。上限檔缺一段、多一段（改了測試或摘要名稱）也會失敗。「動畫中 0 幀」是這段量不到動畫：本來就沒有動畫的（畫面只在點下去後換一次）在上限檔寫成 `{"static": "理由"}`，之後動畫中出現幀就會失敗；「計數沒接上」是整個測試某一項都是 0，查 `recordFrames` 的勾子。同一個測試裡同名的摘要照出現順序加「（第 n 次）」。
- **更新上限**：一次一個檔，連跑三次取最大：
  ```
  f=test/frame_budget/<檔>
  FRAME_GATE=update tool/flutter_test.sh --run-skipped -t frame_budget $f
  for i in 2 3; do FRAME_GATE=widen tool/flutter_test.sh --run-skipped -t frame_budget $f; done
  ```
  `update` 照這次量到的重寫這個測試的段落（變少也收緊），`widen` 和檔裡的取大的；上限是量到的加 25%、至少加 10。寫成不擋（`{"unguarded": "理由"}`）的段落兩者都不動，寫成 `static` 的段落這次也沒有動畫時不動。改了測試或摘要名稱時也這樣更新。
- **改上限的規矩**：上限檔只在本機寫，跟著造成改變的程式放同一個 PR，commit message 寫哪幾段變了、為什麼合理；工作量變少也更新，讓上限跟著收緊。不擋的段落與同步讀寫檔的例外（`test/support/animation_io_guard.dart`）每條寫理由，修好就拿掉。
