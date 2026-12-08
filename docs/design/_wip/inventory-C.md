# 盤點 C：換場與捲動的動畫節奏（唯讀）

來源：`/home/benny/projects/Night-Reader-rhythm`（分支 feat/animation-rhythm）。數字照原始碼抄；常數寫常數名加數值。
格式：名稱｜時長｜曲線｜預留停頓｜先後｜檔案:行號。

注意：該工作區有未提交的 `docs/adr/0023、0036、0037` 改動，不是本次盤點產生的，未動。

## 一、換場清單（原地換成另一個畫面）

T1 開 App 書架定格換場（兩張定格由左而右混合）｜600ms（`SkeletonReveal.defaultDuration`，由 skeleton_switcher 傳入 `_controller.duration`）｜逐位置套 `AppMotion.fadeCurve`，`SnapshotSweep` 本身無曲線｜開始前：長完骨架後呼吸 `breath` 300ms（`launch_entrance.dart:131`）、收住 `pause`＝`breath` 300ms（:138）、拍兩張後 `idle`＝`AppMotion.stillGap` 100ms（:144，傳為 `gap`，:243）；換場前 GC（`settle`）｜長骨架→收住→拍照→隔 100ms→GC 後換場→換場完成標記 `revealed`｜`launch_entrance.dart:230-243`、`skeleton_reveal.dart:36`、`skeleton_switcher.dart:237-240`、`snapshot_sweep.dart:76`

T2 骨架換成內容（清單、設定頁、書源編輯等，由左而右）｜600ms（同上）｜`fadeCurve` 逐位置（`skeleton_reveal.dart:55`）｜內容先在骨架底下排好，下一幀才換（`docs/design/loading.md:17`）｜內容建好→換場；換場中骨架疊在內容上｜`skeleton_switcher.dart:237-240`

T3 閱讀器紙掀開（骨架→正文）｜掀紙 = `reveal.duration`（預設 600ms）寫入 `_cover.reverseDuration`（`loading_veil.dart:267-268`）；覆蓋與骨架控制器初始時長 `AppMotion.fade` 250ms（`loading_veil.dart:31,36-37`）；強度套 `fadeCurve`（`:489,:521`）｜正文排好後 `stillGap` 100ms（`reader_text_view.dart:465-468`）；骨架長完最深停 `restBeforeBreath` 500ms（`loading_veil.dart:191`）｜排好正文→停 100ms→掀紙｜`loading_veil.dart`、`reader_text_view.dart:465-468`

T4 深淺與風格墨水暈開｜450ms（`AppMotion.themeReveal`，`app_tokens.dart:256`）｜`AppMotion.themeRevealCurve`＝`Curves.easeInOutCubic`（`app_tokens.dart:257`，`theme_reveal_scope.dart:80,86`）｜換色重建的下一幀才開始暈開（`docs/design/motion.md`）｜觸發→拍舊畫面→換設定→暈開；暈開中再切換排隊｜呼叫點：`reader_page.dart:834`、`reader_settings_sheets.dart:196`、`comic_reader_page.dart:774`、`appearance_settings_page.dart:105,213,306`

T5 書架網格↔列表、換排序：整頁交叉淡化｜`AnimatedSwitcher` 總長 `AppMotion.fade + AppMotion.stillGap` = 350ms（`bookshelf_page.dart:802`）；前段靜止 hold＝100/350（:803），之後淡化 250ms 用 `Interval`（:816-817）｜`AppMotion.fadeCurve`（:816-817）｜開始前：排序選單收起 `glassMenuExitDuration` 160ms + `stillGap` 100ms（`bookshelf_page.dart:548`）；新清單先建好（:801 註解）｜選單收起→靜止 100ms→建新清單→交叉淡化｜`bookshelf_page.dart:548, 802-817`

T6 書架空態切換（有書源／無書源／未知）｜`AppMotion.fade` 250ms（`animate ? … : Duration.zero`）｜`fadeCurve`｜無｜—｜`bookshelf_page.dart:763-765`

T7 書卡移位（重排、移入、移出）｜彈簧 `AppMotion.spring` 400ms（`bookshelf_motion.dart:28`）；移出淡出 `AppMotion.fade` 250ms（:30）；移動中淡入用 `Interval(0, 250/400)` 套 `fadeCurve`（:125-126）；位移曲線 `AppMotion.springCurve`（:133）｜無（排序前的 T5 停頓已做）｜移出的書先原位淡出，淡完其他書卡再滑過去補位；新書淡入與移動同時完成（`docs/design/motion.md:41`）｜`bookshelf_motion.dart:24-30,120-135`

T8 搜尋結果串流淡入｜`AppMotion.fade` 250ms｜`fadeCurve`（`search_page.dart:1640-1643`，`_ResultEntranceState`）｜等畫面靜止才放入，動畫中不重建（ADR 0037 策略三）｜資料到→排隊→靜止時放→淡入｜`search_page.dart:1629-1643`

T9 搜尋結果重新排序（列移位）｜`AppMotion.fade` 250ms｜`fadeCurve`（`search_page.dart:1398-1403`，`_ResultMoveState`）｜無｜與新列淡入同時完成（`docs/design/motion.md:42`）｜`search_page.dart:1394-1405`

T10 搜尋頁內容互換（`_FadeSwap`）｜`AppMotion.fade` 250ms（或 `Duration.zero` 當系統關動畫）｜`fadeCurve`（`search_page.dart:1352-1361`）｜無｜—｜`search_page.dart:1345-1364`

T11 封面淡入（圖解碼好才淡入）｜`AppMotion.fade` 250ms；系統即時圖時 `Duration.zero`（`_instantIn`）｜`fadeCurve`（`book_cover_widget.dart:545-547`）｜無｜畫面外已解碼的直接畫、不淡（`docs/design/comics.md:16` 漫畫同規則）｜`book_cover_widget.dart:543-548`

T12 更新檢查提示文字替換｜`AppMotion.fade` 250ms（`AnimatedSwitcher`，`KeyedSubtree` 以文字為鍵）｜`fadeCurve`（`bookshelf_page.dart:1459-1462`）｜無；提示 snackbar 停 30 秒（:1456）｜回來時換字，不收起再開｜`bookshelf_page.dart:1450-1464`

T13 書架勾選圈｜`AppMotion.menu` 200ms｜`AppMotion.menuCurve`＝`Curves.easeOutCubic`（`bookshelf_book_tiles.dart:69-74`）｜無｜—｜`bookshelf_book_tiles.dart:65-75`

T14 書卡角標（更新數、失敗）出現與消失、換字｜`AppMotion.fade` 250ms（切換 :175-177；膠囊容器 :214-215；內字 AnimatedSize + 切換 :232-237）｜`fadeCurve`｜無｜同一膠囊換字時寬度跟著淡換，不另開一條｜`bookshelf_book_tiles.dart:170-240`

T15 書架多選工具列（忙碌 ↔ 按鈕）｜`AppMotion.fade` 250ms（`_motion` 包住，系統關動畫時 0）｜`fadeCurve`（`bookshelf_book_tiles.dart:1014-1016`）｜無｜—｜`bookshelf_book_tiles.dart:1008-1018`

T16 書籍詳情：定位目前章，遠（目錄需要蓋住）｜頁底色蓋上 `AppMotion.fade` 250ms（`book_detail_page.dart:170-174`，`fadeCurve`）；跳轉無動畫（:1168 `animate: false` 路徑）；掀開 `_locateCover.reverse()` 250ms（:1175）｜蓋滿後等一幀（`_coverContent` 內，:1209）再換清單與跳（:1166-1170）；`_locating` 旗標防連按｜蓋→下一幀換清單跳轉→下一幀→掀開｜`book_detail_page.dart:1151-1210`

T17 書籍詳情：定位目前章，近（不蓋，直接捲）｜捲動 320ms，`Curves.easeOutCubic`（`book_detail_page.dart:1258-1259`，`animateToItem`）｜開始前等一幀（:1158 `endOfFrame`）｜—｜`book_detail_page.dart:1235-1262`

T18 書籍詳情封面背景（ambience）淡入｜`AppMotion.fade` 250ms｜`fadeCurve`（`book_cover_ambience.dart:109-110`）｜—｜—｜`book_cover_ambience.dart:105-112`

T19 閱讀選單進場／退場（上、下、亮度條三塊）｜進 `AppMotion.readerMenuIn` 320ms＋延遲；退 `AppMotion.readerMenuOut` 200ms（`app_tokens.dart:241-242`，`reader_menu_entrance.dart:48-49`）；亮度條延遲 `AppMotion.readerMenuStagger` 60ms（`app_tokens.dart:243`，`reader_menu_layout.dart:48`）｜進場 `Interval` 套 `Curves.easeOutCubic`，退場 `Curves.easeInCubic.flipped`（`reader_menu_entrance.dart:53-56`）｜三塊錯開，亮度條晚 60ms｜—｜`reader_menu_entrance.dart:45-57`

T20 分段控制選取指示滑動｜`AppMotion.spring` 400ms｜`AppMotion.springCurve`（`glass_segmented.dart:161-164`）｜—｜—｜`glass_segmented.dart:155-165`

T21 列滑出動作（滑開、收回）｜`AppMotion.spring` 400ms＋`springCurve`；帶明確時長時 `AppMotion.menu` 200ms＋`menuCurve`（`swipe_actions.dart:214-219`）｜—｜—｜`swipe_actions.dart:208-220`

T22 選字選單展開（寬度 AnimatedSize）｜140ms（`_expand`）｜未指定，Flutter 預設 linear（`reader_text_selection_layer.dart:764, 933-937`）｜—｜—｜`reader_text_selection_layer.dart:764, 930-940`

未列入（註記）：App 換頁（推入、返回）的六種動畫時長由「外觀與主題」設定選，屬設定，不列；定義在 `app_page_transition.dart:21-41`。按壓回饋（`glass.dart:435-437`）不在換場範圍，只在「不一致」列出。

## 二、捲動清單（程式控制的捲動與翻頁）

S1 閱讀器翻頁（點擊、音量鍵、選單的上下一屏）｜`pageTurnSpeed.duration`：快 160ms／標準 260ms／慢 400ms，預設慢（`reader_page_turn_speed.dart:3-5`；預設 `reader_prefs_repository.dart:407-409`）｜`Curves.easeOutCubic`（`viewport_commands.dart:352, :435`）｜無｜先確認排版窗口就緒才開始（`viewport_commands.dart:330-345`）；連點時從當下改捲到新目標（`reader_scroll_controller.dart:45-55`）｜`viewport_commands.dart:340-356, 425-440`

S2 閱讀器把某字或選取範圍捲進可見區｜`_viewportMotionDuration` 260ms（`viewport_commands.dart:131`，用於 :565-568）｜`Curves.easeOutCubic`（:568）｜無｜排版窗口就緒→捲→`_onSettled`（:569-571）｜`viewport_commands.dart:484-575`

S3 閱讀器文字翻頁時長的建構預設｜260ms（`reader_text_view.dart:84`）｜—｜—｜只是預設，實際由設定覆蓋｜`reader_text_view.dart:84`

S4 閱讀器側欄（目錄）抽屜開合與甩動｜控制器 `_settleDuration` 246ms（`reader_side_panel.dart:73,83`），實際以 `fling()` 物理模擬收放（:180,207,229,235,282）｜未指定（物理模擬）｜面板準備工作後隔 `stillGap` 100ms（`reader_side_panel.dart:199`）｜準備→隔 100ms→fling｜`reader_side_panel.dart:71-85`

S5 目錄捲軸：拖曳鈕淡入淡出｜`AppMotion.fade` 250ms（`chapter_scrollbar.dart:203-204`）；停止捲動後 1500ms 才淡出（`_hideDelay`，:51）｜`fadeCurve`｜停 1.5 秒｜—｜`chapter_scrollbar.dart:51, 195-210`

S6 目錄捲軸：拖曳鈕變寬變色（按下、放開）｜`AppMotion.menu` 200ms（`chapter_scrollbar.dart:306-307`）｜`AppMotion.menuCurve`｜—｜—｜`chapter_scrollbar.dart:300-312`

S7 目錄捲軸：章名泡泡長大與縮回｜進 `AppMotion.menu` 200ms＋`AppMotion.springCurve`；退 `reverseDuration` 160ms＋`Curves.easeInCubic.flipped`（`chapter_scrollbar.dart:66-79`）｜—｜—｜`chapter_scrollbar.dart:66-79`

S8 拖曳溢出文字（放開後甩動，回到邊界內）｜300ms（`drag_overflow_text.dart:296`）｜`Curves.decelerate`（:297）｜甩動低於 `kMinFlingVelocity` 不動（:289）｜放開→交接手勢→甩動｜`drag_overflow_text.dart:280-300`

S9 漫畫上下一屏（點擊區、音量鍵）｜250ms（硬寫，`comic_strip_view.dart:833`）｜`Curves.easeOutCubic`（:834）｜無｜目標夾在捲動範圍內（:826-830）｜`comic_strip_view.dart:820-840`

S10 漫畫放大時左右甩｜400ms（硬寫，`comic_strip_view.dart:738`）｜`Curves.decelerate`（:742）｜—｜註解「照 Mihon 的 zoomFling，0.4 × 速度 ÷ 2、400ms 減速」（:733）｜`comic_strip_view.dart:728-745`

S11 漫畫縮放（雙擊等）｜`ComicStripView.zoomDuration` 200ms（`comic_strip_view.dart:133`，用於 :781）｜`Curves.decelerate`（:783）｜—｜—｜`comic_strip_view.dart:778-786`

S12 漫畫自動捲動｜無固定時長，每幀依經過時間捲（`_onAutoScrollTick`，`comic_strip_view.dart:854`）｜—｜—｜ADR 0036：一直在播的動畫最多開 5 秒（`docs/adr/0036-three-rules-for-smooth-animation.md:30`）｜`comic_strip_view.dart:845-870`

S13 文字選字拖到邊緣自動捲動｜每幀依經過時間（`reader_text_selection_layer.dart:470-485`）｜—｜—｜—｜`reader_text_selection_layer.dart:465-490`

S14 書籍詳情：捲到目錄（點「目錄」）｜`AppMotion.spring` 400ms（`book_detail_page.dart:851-853`）｜`Curves.easeOutCubic`（:854）｜—｜—｜`book_detail_page.dart:839-856`

S15 發現頁：展開書源，捲到頁首下方｜`AppMotion.fade` 250ms（`explore_page.dart:608-610`）｜`Curves.easeOutCubic`（:611）｜—｜—｜`explore_page.dart:596-613`

S16 書源除錯頁：捲到底｜200ms（硬寫，`source_debug_page.dart:46`）｜`Curves.easeOut`（:47）｜—｜—｜`source_debug_page.dart:41-50`

S17 返回手勢放開後完成或取消（主頁分頁）｜完成：`BackSwipe.finishDuration`（依距離與速度，`back_swipe.dart:37-47`，文件寫 0.05–0.2 秒）；取消：`BackSwipe.cancelDuration` 100ms（`back_swipe.dart:17`，:783）｜`BackSwipe.releaseCurve`（依速度銜接，`back_swipe.dart:22-29`）｜—｜—｜`main_page.dart:756-767, 783-787`

## 三、不一致

I1 程式捲到某處的時長各自定，沒有共用 token｜同類：程式捲動。數值：字定位 260（S2）、目錄定位 320（T17）、目錄到頂 400（S14，且用 `AppMotion.spring`）、展開書源 250（S15，且用 `AppMotion.fade`）、漫畫上下一屏 250（S9）、書源除錯 200（S16）、拖曳溢出 300（S8）。
- 原因分類：沒有記錄的理由。
- 證據：`docs/adr/`、`docs/design/` grep 260、320、250 等數字，沒有對應說明；`docs/design/motion.md` 只規定 spring、fade、menu 三種 token 的用途，沒有程式捲動的時長。`git log -S` 顯示多數是最初提交時寫死的：`5a4c55ee`（init，書源除錯 200、目錄定位 320）、`af311975`（feat(comic)，漫畫 250 與 400）、`c1a43873`（refactor 搬出 260，本身不是引入）。

I2 程式捲動的曲線混用｜同類：程式捲動。`easeOutCubic`（S1、S2、S9、S14、S15）、`decelerate`（S8、S10、S11）、`easeOut`（S16）。
- 原因分類：漫畫甩動與縮放（S10、S11）有註解指向 Mihon，刻意（`comic_strip_view.dart:733`）。拖曳溢出（S8）與書源除錯（S16）用哪條曲線沒有記錄，沒有理由。

I3 `AppMotion.spring` 名字與實際曲線不符｜`AppMotion.spring` 的 400ms 配 `Curves.easeOutCubic`（S14，`book_detail_page.dart:851-854`）；同一 token 在其他地方配 `springCurve`（T7、T20、T21）。
- 原因分類：沒有記錄的理由（看起來只是拿 token 當時長用）。

I4 選字選單展開沒有曲線、時長 140ms｜同類：寬度展開。T22 是 `AnimatedSize` 沒寫 `curve`，Flutter 預設 linear。同類的書架角標寬度（T14）用 `fadeCurve`。
- 原因分類：沒有記錄的理由。時長 `_expand` 也沒有說明。

I5 按壓與淡入的寫死數字｜同類：淡入或淡墨。按壓淡墨 `press_ink.dart:69` 寫死 200ms；按壓微縮 `glass.dart:435` 按下 90ms、回彈用 `AppMotion.spring`。其他內容淡入一律 `AppMotion.fade` 250ms。
- 原因分類：沒有記錄的理由。`docs/design/motion.md`「按壓回饋」寫了縮放倍率與淡墨高亮比例，沒有時長。

I6 書卡位置移動：書架用彈簧 400ms，搜尋用淡化 250ms｜同類：列表移位（書卡滑到新位置）。書架 T7 `bookshelf_motion.dart:28`，搜尋 T9 `search_page.dart:1398`。
- 原因分類：沒有記錄的理由。`docs/design/motion.md:41-42` 兩邊都寫「滑到新位置」，沒寫時長，也沒寫為什麼不同。搜尋那邊是否刻意只淡化，需要確認。

I7 翻頁時長：三組數字不同｜同類：翻一屏。閱讀器標準 260（S1，設定預設值）、慢 400（S1，預設）、漫畫 250（S9，硬寫）、閱讀器定位字 260（S2）。
- 原因分類：漫畫 250 與閱讀器 260 沒有記錄的理由；閱讀器三段是使用者選的設定，不算不一致。`docs/design/comics.md` 只寫捲四分之三屏，沒有時長。

I8 閱讀選單退場 200 與玻璃選單退場 160｜同類：控制元件退場。閱讀選單 `readerMenuOut` 200（`app_tokens.dart:242`）；玻璃選單 `glassMenuExitDuration` 160（`glass_menu.dart:191`）；目錄泡泡退場 160（`chapter_scrollbar.dart:71`）。
- 原因分類：刻意。`app_tokens.dart:238-241` 註解寫「Material 動態離場比進場快」，閱讀選單單獨一組；泡泡與玻璃選單同組，`chapter_scrollbar.dart:61-62` 註解寫明。

I9 骨架呼吸：開 App 300ms、其他 800ms｜同類：骨架呼吸。`launch_entrance.dart:131` 的 `breath` 300ms；`AppMotion.skeletonPulse` 800ms（`app_tokens.dart:261`）。
- 原因分類：刻意。`launch_entrance.dart:127-130` 註解寫明 2026-10-24 使用者定的；`docs/design/loading.md:10` 寫閱讀器與重新載入用 `skeletonPulse`。

I10 骨架長完後的停頓：100ms、500ms、0.5 秒（漫畫）｜同類：長完後停一下。T3 `restBeforeBreath` 500（`loading_veil.dart:191`）、T3 `stillGap` 100（`reader_text_view.dart:465`）、開 App 的 `idle` 100（`launch_entrance.dart:144`）；漫畫長完停 0.5 秒（`docs/design/comics.md:15`）。
- 原因分類：刻意。`docs/adr/0037-smoothness-strategy-per-scene.md`（策略一「靜止時準備」）與 `docs/design/reader.md:75` 寫明：停 0.5 秒是為了讓正文在這段內排好；停 100ms 是預留給主執行緒工作後的間隔。

I11 換場時長：600ms、深淺 450ms｜同類：換場。`SkeletonReveal` 600（`skeleton_reveal.dart:36`）、`themeReveal` 450（`app_tokens.dart:256`）。
- 原因分類：刻意。`docs/adr/0024-skeleton-drawn-from-last-screen.md:18` 寫「換場時長…一律改成 0.6 秒」；`app_tokens.dart:253-255` 註解說明 450 是因為圓要擴到螢幕最遠角。

I12 網格↔列表交叉淡化總長 350ms，其他交叉淡化 250ms｜同類：交叉淡化。T5 `bookshelf_page.dart:802`，T6、T10、T15 都是 250。
- 原因分類：刻意。`bookshelf_page.dart:798-801` 註解寫明：前 100ms 讓新清單建好，淡化本身仍是 250ms；依 ADR 0037 策略一。

I13 側欄抽屜 246ms｜同類：抽屜收放。`reader_side_panel.dart:71-72` 註解寫「照 Flutter 的抽屜」，刻意。但實際以 `fling()` 物理模擬收放，時長是否生效不明（見拿不準）。

## 四、拿不準

- S4 側欄抽屜 246ms：`fling()` 是物理模擬，`_settleDuration` 是否真的決定收放時長，沒有驗證。
- S3 閱讀器建構預設 260ms：是否還有路徑不經設定而使用它，沒有追到。
- I6 搜尋列表移位用淡化而非彈簧：是有意還是沒統一，文件沒寫，需要使用者決定。
- I4 選字展開沒曲線：可能只是漏寫，也可能是刻意要線性；沒有記錄。
- I5 按壓淡墨 200 與 按下 90：沒有文件，只能判定為沒有記錄的理由。
- I7 漫畫翻一屏 250 與文字標準 260 是否該對齊：沒有記錄，是否要統一屬於設計決定。
- 換場 T1 與 T2 的 600ms 與 T3 掀紙的 600ms 共用同一個 `SkeletonReveal`，但掀紙前的 `restBeforeBreath` 500ms 與開 App 收住的 300ms 是不同機制，沒有逐段量測。

## 數量

- 換場清單 22 列（T1–T22）。
- 捲動清單 17 列（S1–S17）。
- 不一致 13 條（I1–I13）。
