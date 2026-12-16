# 往後要做的事

一條一行：做什麼、為什麼。開工時在那條後面加「（分支 xxx）」，直接在 `beta` 上做的寫「（主線）」；做完刪掉那一行。分支上這次的步驟寫在分支的 `TODO.md`。

- **文字閱讀器快滑**（分支 `perf/reader-rolling-layout`）：沿用已量好的換行與字距，捲動和換章只檢查變動的正文範圍，核對長捲記憶體。
- **發現頁兩段式展開實驗**（分支 `t3/two-stage-explore-scroll`）：先捲到書源再展開分類，量兩段交接和展開時的停頓。
- **找卡頓並修完**（ADR 0096，主線起頭；工具與各修正各開分支；2026-12-12 使用者改成剩下的優化一下就好；重錄後閱讀偏好、書源管理剩下的重幀落在換頁第一幀排整頁骨架字，拆開要讓骨架晚出現或動畫延後，照 ADR 0029、0096 不修）：模擬器限速成比使用者慢的手機，錄全 App 常用操作，出報告後把主執行緒造成的卡頓全部修完，每處證明有用、行為不變，最後整輪重錄。
- **拆閱讀頁的元件拆除成本**：返回書架最後一幀變輕但沒消失（#795 後剩下的部分）。
- **冷啟動後持續畫幀**：觸控前約 2–8 秒連續畫幀（每幀主執行緒約 1ms），新舊版都有、畫面看起來靜止；另有一次錄影看到書架自己往上滑，原因未查。
- **設計語言盤點**（交接分支 `wip/design-audit-handoff`，照它的 HANDOFF.md 在家重拍、錄完 12 區動畫、開看板給使用者分類）：拍真畫面、從程式推數值、對規範與 ADR 檢查，做成分類看板給使用者定位，前端優化的第一步。
- **UX 摩擦盤點：剩下只列出的 23 筆**（面板往下拉 #780、58 筆中 #783 已修 33 筆，分組與搜尋範圍另 2 筆已加離開確認，朗讀圓鈕與面板微調 #784）：清單在 `docs/proposals/ux-friction.md`，每筆附已拍板與預設修法，使用者點到哪筆再動；另有「可以拿掉或收起來的按鈕」一類尚未盤，原則：只用大家共通的手勢取代按鈕、讀屏動作要留、✕ 與破壞性動作不靠手勢。尚未收：#783 留下的小尾巴（開關、目錄、色票、換源提示的點擊範圍與替換規則面板慢速下拉已在 #790 修好；點擊範圍已定為 44，書籍詳情目錄列、搜尋提示與進度、搜尋結果工具列和朗讀色票已補齊；書源管理標頭圓鈕上緣要在真機看；`reader.md` 插圖點一下關閉與重複書籤兩句規格）。
- **產品基線盤點：狀態一致性**：斷網、做一半成功、載入中再按、切到背景、同步衝突、沒權限、快速取消、操作失敗，各功能怎麼處理的對照表，接著 `docs/state-machines.md` 與之前的全面檢查做橫向比。
- **產品基線盤點：產品原則對帳**：拿前三份與設計語言定位的結果，對 `DESIGN.md` 的原則、否決方向與 ADR，列出過時、互相衝突、程式在做卻沒寫下的，交出 `DESIGN.md` 改寫稿；等設計語言定位定了再做。
- **發布 0.4.5 正式版**（主線，12/18）：已發 beta.109（12 個狀態錯誤）、beta.110（朗讀與同步 6 個），#790 已併進 beta 還沒發測試版。剩下：用 `tool/frame_budget_compare.sh v0.4.4` 跑 `test/frame_budget/` 比 0.4.4 與現在有沒有變慢；發一版測試版；照 `tool/changelog.sh titles v0.4.4 origin/beta` 對齊網站、版本號與更新說明，定候選版；照 `docs/agents/release.md` 發 v0.4.5。
- **GPT 改動審查**（2026-12-16 雲端讀程式碼審 #794–#814，沒在手機跑；行號照 `314d9fe`）：#813 字形輪廓已由 #815 退掉、發 beta.160，512 排版快取留著；#811、#812、#801、#802、#795、#794 主體看過沒問題，留著（#795 多等一幀建字形圖集的理由在退掉 #813 後又成立）。以下「審查：」開頭各條是查出要處理的，本機接手做完向使用者彙報。
- **審查：0.4.5 前修 App 鎖回前景多停純色畫面**（#796）：`lib/core/app_lock/app_lock.dart` `_prepareUncover`（約 536–570 行）用 `addTimingsCallback` 等鎖頁畫出才撤視窗遮罩，正式版幀時間一秒才送一批，每次回 App 可能多停最多 1 秒，原生端 1.5 秒會跳「重試」；改成 `endOfFrame` 後再等一幀，改完用 release 版在手機走一次開鎖、切出、回來。
- **審查：0.4.5 前修還原備份後有聲書進度不再存**（#809）：`lib/features/audiobook/audiobook_player.dart` 約 1013 行存進度前查 `inUse.isCurrent`，但有聲書沒像文字（`reader_menu_pages.dart:191`）、漫畫（`comic_reader_page.dart:845`）在還原後重開，播放中還原備份後每次存檔都回 false、沒提示；照漫畫的 replacement 做法停播重開。
- **審查：0.4.5 前修換源到書架上已有的書時訊息錯誤**（#809）：`lib/core/source_switch/source_switch_service.dart` 約 541 行目標已在書架就回 false，649 行手動換源時丟「書籍已變更，請重新換源」，重試永遠同樣結果；分開回傳原因，給「這個書源的同一本書已在書架上」這類訊息。
- **審查：待使用者決定，書架下拉檢查沒有進行中提示**（#797）：拿掉流光省電後，`bookshelf_page.dart:845` 用的 `RefreshIndicator.noSpinner` 本來就不轉圈，檢查期間畫面全靜止，沒新章節時看不出跑了沒；`bookshelf_update_mixin.dart:38-40` 的 `checkingShelf` 只剩測試在用。
- **審查：待使用者決定，自動捲動時記憶體回收一直延後**（#808，ADR 0036 記為使用者 12/15 定的）：`lib/shared/widgets/animation_latency.dart:92-132` 拿掉 `latencyMaxHold` 5 秒上限，自動捲動用 Ticker 每幀推進（`reader_auto_page_controller.dart:16-18`），整段閱讀都不回收，讀久了一次大回收會卡；替代做法是手指拖動、甩動維持到停穩，Ticker 驅動的持續動畫恢復上限。
- **審查：0.4.5 後把書籍舊工作寫回的檢查收進資料層**（#809）：`revisionOf`、`writeIfCurrent` 散在約 12 個檔案，部分只在交易外先擋（`download_service.dart:377`、`auto_source_switch.dart:191`、`book_update_service.dart:77`），另有詳情頁 `_bookEpoch`、下載 `_holds`、`BookInUse.revision` 三套；`book_dao.dart:133-141` `writeFields` 找不到列會整筆 upsert 沒防護，`bookshelf_exchange_service.dart:336` 覆蓋不在書架的列不遞增版本號，`app_database.dart:268-275` 版本號暫存表只建在共用連線；讓 BookDao 寫入直接帶版本號。
- **審查：0.4.5 後把延後回收開關改成狀態列舉**（#808）：`animation_latency.dart` 由 `_handle`、`_check`、`_preparing`、`_animated`、`_underPressure` 五個狀態一起決定，`request()` 回傳的結束函式只做 `_preparing--`（約 85 行），重複呼叫會變負數。
- **審查：0.4.5 後讓預建改等事件**：發現頁 `main_page.dart:700-713` 畫面不靜止時每 250ms 輪詢、`_prebuildTimer` 全分頁共用（#794）；閱讀選單 `reader_page.dart:302-320` `_buildMenusIfStill` 不自己排幀，可能建在第一次觸控後那一幀（#795），改聽 `_info` 與紙的狀態。
- **審查：0.4.5 後下載「書已移除」改存失敗代碼**（#814）：`download_manager_page.dart:39` 拿存進資料庫的顯示文字比對 `DownloadFailure.bookRemoved.reason`，改文案後舊任務會被當成可重試。
- **審查：0.4.5 後清掉正文圖片快取留下的量測說明與工具**（#811）：`AGENTS.md` 驗證段還要求核對每次更新製圖數、`during_snapshot_ms` 文字製圖與 `queue.tsv` 製圖次數；`tool/phone_trace/reader_raster_report.py`（約 88–128、161、225–233 行）的製圖排隊分析、`tool/reader_stress/return_scroll.dart`（約 22–38、65 行）每步影像建立釋放欄位已無對象（最後「建立數為 0」可留著防回歸）；`test/features/reader/text_view/layout_pump_test.dart:81` 寫死 512 改用 `ParagraphCache.defaultCapacity`。
- **0.4.5 收尾查到沒修的狀態錯誤**：朗讀中某章載入失敗不提示原因也不給換源、付費章節不跳過、來電打斷後前景服務沒回來、引擎一直不回報念完時沒有逾時、暫時失去音訊焦點的狀態可能卡住、睡眠計時晚載入。朗讀幾項要先定產品行為或在真機確認。
