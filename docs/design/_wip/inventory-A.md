# 動畫節奏盤點 A：換頁、面板

範圍：`/home/benny/projects/Night-Reader-rhythm`（分支 `feat/animation-rhythm`）。唯讀，未改任何 repo 檔案。
數字照原始碼；用常數的寫出常數名與數值。「開」＝進場，「關」＝退場。
Flutter SDK 預設值依 `/home/benny/development/flutter/packages/flutter/lib/src/` 核對。

## 一、換頁

| 名稱（使用者看到的說法） | 時長（開／關） | 曲線（開／關） | 預留停頓 | 先後順序 | 檔案:行號 |
|---|---|---|---|---|---|
| 上浮（換頁設定「上浮」） | 280ms／280ms | 開 easeOutCubic；關 同一條曲線從滿往下扣 | 無；換頁第一、二幀停在起點（ADR 0018，邏輯在 `_AtStart`） | 與底頁淡暗同步 | 時長 `lib/shared/navigation/app_page_transition.dart:21`；曲線 `lib/shared/navigation/transition_poses.dart:79`（關 `:276-279` 共用） |
| 平移（預設，Telegram iOS） | 500ms／500ms | 開、關 `_Curves.telegramSpring` = `Cubic(0.23,1.0,0.32,1.0)`（`transition_poses.dart:15`），關用 1−f(t) 同一條 | 同上 | 與底頁視差、陰影同步 | `app_page_transition.dart:25`；曲線 `transition_poses.dart:82`、`:123`、`:279`、`:319` |
| 滑入（Telegram Android） | 150ms／150ms | 開、關 `_Decelerate(1.5)`（`transition_poses.dart:18`，`:84`） | 同上 | 底頁不動 | `app_page_transition.dart:28`；`transition_poses.dart:84` |
| 推進（Android 14） | 450ms／450ms | 開 `Curves.easeInOutCubicEmphasized`、關 `Easing.emphasizedDecelerate`（`transition_poses.dart:22-23`，`:87`） | 同上；舊頁前 25% 時間淡掉 | — | `app_page_transition.dart:31`；`transition_poses.dart:86-89` |
| 覆蓋（Legado MD3） | 480ms／480ms（淡 360ms 的部分未逐行核） | `_Curves.standard`：開 `Curves.fastOutSlowIn`、關 `Easing.legacyDecelerate`（`transition_poses.dart:27-28`，`:99`） | 同上 | — | `app_page_transition.dart:35`；`transition_poses.dart:97-101` |
| 縮放（Material 共享 Z 軸） | 300ms／300ms | 同 `_Curves.standard`（`transition_poses.dart:111`） | 同上 | 先出後進 | `app_page_transition.dart:38`；`transition_poses.dart:110-112` |
| 展開（iOS 18 縮放） | 500ms／500ms | 開、關 `telegramSpring`（`transition_poses.dart:123`）；尾端淡出 `AppMotion.fadeCurve`，`_expandTail = 0.12`（`transition_poses.dart:165`、`:179`） | 同上；沒有卡片時從手指按下處長出 | 起點那一列在結束前淡掉 | `app_page_transition.dart:41`；`transition_poses.dart:121-124` |
| 推入／返回的進場時長來源（一般頁，含 `MaterialPageRoute` 與 `BookOpenRoute`） | 同所選換頁，開與關相同 | 同所選換頁 | 第一幀 offstage 不算（`app_page_transition.dart:589-603`） | 頁面蓋住或露出時不整頁重建 | `app_page_transition.dart:78`（`transitionDuration`）、`:81`（`reverseTransitionDuration`）；`lib/shared/navigation/book_open_route.dart:19` |
| 系統預測返回（Android，拖曳中跟手） | 同所選換頁，放開由系統決定 | 跟手，不套曲線 | 系統回報進度的那一幀起算（`app_page_transition.dart:233-241` 的 `_route.handleStartBackGesture`） | 放開後若路由已 `isCurrent` 不再補動 | `lib/shared/navigation/app_page_transition.dart:233-241`；`:262-300`（進度）|
| 左緣拖曳返回（App 自己的） | 送完 50–200ms（依速度，`_minFinishSeconds`／`_maxFinishSeconds`）；彈回 100ms | 送完與彈回 `BackSwipe.releaseCurve`（從放開速度接著走，`_ReleaseCurve`） | 感應區 20 寬（motion.md）；速度取樣 `_delay = 38ms`（用途未逐行核） | 放開後才 `_runFinish` | 常數 `lib/shared/navigation/back_swipe.dart:15-17`（`_minFinishSeconds = 0.05`、`_maxFinishSeconds = 0.2`、`cancelDuration = 100ms`）、`:75`（`_delay`）、`:22-30`（`releaseCurve`）；使用 `lib/shared/navigation/app_page_transition.dart:362-384` |
| 放開判定（返回門檻） | — | — | — | — | `back_swipe.dart:11-12`（`_popFraction = 0.2`、`_popVelocity = 1000`） |
| 手勢途中被蓋住後補回（`_restoreIfUncovered`） | 所選換頁時長 × (1−進度) | `Curves.linear`（等速） | 第一次 postFrame 等一幀（`app_page_transition.dart:197`、`:257`） | 蓋住的頁返回播完才補 | `app_page_transition.dart:240-241` |
| 底部分頁切換（主頁 `PageView` 換頁，含預測返回） | 所選換頁時長（`_switch.duration = AppPageTransition.of(context).duration`） | 數值本身線性（`_switch` 無 curve），實際形狀由所選換頁的 pose 曲線決定 | 首次進這個分頁停 `AppMotion.stillGap` 100ms（`firstVisit`），之後 `Duration.zero`（`Timer` 0ms）；之前先等一幀 `addPostFrameCallback` | 先拍快照、停、再 `forward(from: 0)` | `lib/features/home/main_page.dart:242`（`_switch`）、`:552-566`（`:555` 時長、`:557-564` 停與開始）；預測返回收尾 `:756-787`（`BackSwipe.finishDuration`／`cancelDuration`） |
| 底部分頁列膠囊（換分頁時滑過去） | 開 `AppMotion.spring` 400ms（直接換時 `Duration.zero`） | `AppMotion.springCurve`（`AppSpringCurve` bounce 0.12） | 換頁中直接到位、分頁列膠囊另用彈簧（`main_page.dart:235-237` 註解） | 膠囊與頁面不同步：頁面先走，膠囊用彈簧接 | `lib/shared/widgets/glass/floating_tab_bar.dart:405-407`；`app_tokens.dart:246-247` |
| 底部分頁列本身收起／顯示 | `AppMotion.menu` 200ms | 顯示 `AppMotion.menuCurve`（easeOutCubic）、收起 `Curves.easeInCubic` | 無 | — | `floating_tab_bar.dart:76-77`、`:316-317`；`app_tokens.dart:235-236` |
| 分頁列的按下縮放（膠囊內項目） | `AppMotion.menu` 200ms | `AppMotion.springCurve`，縮放 1.06 | 無 | — | `floating_tab_bar.dart:421-422` |
| 對話框式整頁 | 未找到獨立路由，走 `MaterialPageRoute` 全域換頁主題（`app_page_transition.dart:61`），即上面所選換頁 | 同上 | 同上 | — | `lib/shared/navigation/app_page_transition.dart:56-64`（`AppPageTransitionsBuilder`） |
| 開書（書架 → 閱讀器）骨架淡出與換場 | 骨架淡 `AppMotion.fade` 250ms | `AppMotion.fadeCurve`（easeInOut） | 等換場播完才開始載入（motion.md；`reader_page.dart:225-230` 註解） | 骨架與換頁同時開始 | `lib/features/reader/screen/reader_page.dart:227-229`；`lib/features/reader/screen/reader_page_shell.dart:668-675`、`:728` |

## 二、面板

| 名稱（使用者看到的說法） | 時長（開／關） | 曲線（開／關） | 預留停頓 | 先後順序 | 檔案:行號 |
|---|---|---|---|---|---|
| 底部面板（`pushAppSheet`，含 `showAppActionSheet`、`AppBottomSheet.showCustom`） | 開 250ms／關 200ms（Flutter 預設，App 未傳 `sheetAnimationStyle`） | 開、關 `Easing.legacyDecelerate`（Flutter 預設） | 無 | 遮罩隨面板淡 | App：`lib/shared/widgets/popups/popup_routes.dart:159-200`（呼叫）、`:111-`（`_AppSheetRoute`）；`lib/shared/widgets/popups/app_dialogs.dart:683-693`（動作表）；Flutter 預設 `packages/flutter/lib/src/material/bottom_sheet.dart:27-29`、`:244-250` |
| 提示框（`showAppAlert`、`showStatefulAppAlert`、`showAppConfirm`） | 開 `AppMotion.menu` 200ms／關 200ms（未覆寫 reverse，沿用開的時長） | 開、關 `AppMotion.fadeCurve`（easeInOut），只淡入不縮放 | 無 | 玻璃與模糊一起淡（`GlassReveal`） | `lib/shared/widgets/popups/app_dialogs.dart:218`（時長）、`:223`（曲線）；reverse 預設 `packages/flutter/lib/src/widgets/routes.dart:148` |
| 玻璃彈出選單（`showGlassMenu`） | 開 `AppMotion.menu` 200ms／關 `glassMenuExitDuration` 160ms | 開 `AppMotion.springCurve`（展開的框與位置）、關 `Curves.easeInCubic.flipped`；內容淡用 `AppMotion.fadeCurve` | 無；選了項目後等收完才做會重建的工作（ADR 0037 策略一，註解見 `glass_menu.dart:187-190`） | 收起結束才做重工作 | `lib/shared/widgets/glass/glass_menu.dart:191`（常數）、`:226`（開）、`:229`（關）、`:331-336`（曲線） |
| 長按預覽（同一條玻璃選單路由，帶 `preview`） | 同上：開 200ms／關 160ms | 同上；預覽框的位移與抬起用同一條 `curved` 值 | 無 | 預覽框從錨點放大、抬起陰影 | `glass_menu.dart:397-403`（位置與抬起）、`:437-439`（縮放進度）；呼叫端例：`lib/features/bookshelf/bookshelf_page.dart`、`lib/features/search/search_page.dart` |
| 閱讀選單（上、下、亮度條）進場與收起 | 進 `AppMotion.readerMenuIn` 320ms（亮度條加 `readerMenuStagger` 60ms，計為 380ms）；出 `AppMotion.readerMenuOut` 200ms | 進 `Interval(延遲比例, 1, easeOutCubic)`；出 `Curves.easeInCubic.flipped` | 亮度條延遲 60ms（上、下沒有延遲） | 三塊錯開：上、下先出發、亮度條最後；收起時三塊同時 | `lib/shared/theme/app_tokens.dart:241-243`；`lib/features/reader/features/menu/reader_menu_entrance.dart:46-56`、`:62-63`；`reader_menu_layout.dart:43-48`（亮度條 delay）；`reader_top_menu.dart:53`、`reader_bottom_menu.dart:144`（上、下，預設 delay 0）；`lib/features/comic_reader/comic_reader_menu.dart:89`（漫畫選單共用） |
| 閱讀選單：從別頁回來時的顯示時機 | — | — | 先隱藏選單，`addPostFrameCallback` 後開別頁，開完才顯示（`ensureVisualUpdate`） | 先收、開頁、再顯示 | `lib/features/reader/features/menu/reader_menu_panel.dart:14-32`（`:20` 等一幀） |
| 閱讀選單：拖動章節時的「本章 n/10」泡泡文字 | `AppMotion.fade` 250ms | `AppMotion.fadeCurve`（靜止時 `Duration.zero`） | 無 | 按下淡入、放開淡出 | `lib/features/reader/features/menu/reader_bottom_menu.dart:336-337` |
| 閱讀器側邊面板（目錄，`ReaderSidePanel`） | 基準 `_settleDuration` 246ms（controller 的 duration）；開與關都用 `fling`，速度由 Flutter 彈簧決定；最低甩速 `_minFlingVelocity` 365 | `AnimationController.fling` 的彈簧（Flutter 預設 `_kFlingSpringDescription`，`packages/flutter/lib/src/animation/animation_controller.dart:40`）；無 easing 參數 | 開：面板先放在畫面外建好；那一幀超過 `_heavyFrame` 16ms 就停 `AppMotion.stillGap` 100ms 再滑（`:195-199`） | 先準備 → 停（視情況）→ 滑；滑動中每一幀只平移面板、改暗幕濃淡 | `lib/features/reader/screen/reader_side_panel.dart:73-74`（`_settleDuration`、`_minFlingVelocity`）、`:79`（`_heavyFrame`）、`:81-84`（controller）、`:180`、`:186-208`（`_prepareOpening`、`_slideOpen`）、`:229`、`:235`、`:282`；`AppMotion.stillGap` `app_tokens.dart:265` |
| 章名泡泡（目錄拖曳鈕旁的玻璃泡泡，`chapter_scrollbar`） | 開 `AppMotion.menu` 200ms／關 寫死 160ms | 開 `AppMotion.springCurve`、關 `Curves.easeInCubic.flipped` | 無；縮完才拿掉（`:66-75`） | 按下從靠拖曳鈕那一側長大 | `lib/shared/widgets/book/chapter_scrollbar.dart:68-79`（`:70` 時長、`:71` 寫死 160ms、`:78-79` 曲線） |
| 章名拖曳鈕的淡入淡出 | `AppMotion.fade` 250ms | `AppMotion.fadeCurve` | 無 | — | `chapter_scrollbar.dart:203-204` |
| 章名拖曳鈕的放大縮小 | `AppMotion.menu` 200ms | `AppMotion.menuCurve`（easeOutCubic） | 無 | — | `chapter_scrollbar.dart:306-307` |
| 選字選單（文字閱讀器，工具列展開） | 展開 `_expand` 140ms（寫死） | 未指定 → Flutter `AnimatedSize` 預設 `Curves.linear`（`packages/flutter/lib/src/widgets/animated_size.dart` 建構子預設） | 無 | 工具列寬度變化；收起沒有獨立的時長 | `lib/features/reader/text_view/overlay/reader_text_selection_layer.dart:764`（常數）、`:936`（`AnimatedSize`） |
| 玻璃按鈕按下與回彈（選單、閱讀器按鈕） | 按下 90ms（寫死）；放開回彈 `AppMotion.spring` 400ms | 按下 `Curves.easeOut`（寫死）；回彈 `AppMotion.springCurve` | 按下那一幀太重（超過 16ms）就停 `AppMotion.stillGap` 100ms 才回彈（ADR 0037 策略一）：`glass.dart:372`（`_heavyTapFrame` 16ms）、`:383-407`（`stillGap` 計時）| 點擊幀畫完才回彈 | `lib/shared/widgets/glass/glass.dart:372`、`:407`、`:435-437` |
| 有聲書迷你播放鈕（進場與收起） | 進 `AppMotion.menu` 200ms；收起 `animateBack` 時長同 controller（`:72`） | 進 `AppMotion.menuCurve`；收起 `Curves.easeInCubic`（`:124`）；隱藏 `:176-177` | 進場前等換頁完全被蓋住（`TransitionSettled.uncovered`，`:132`），再停 `AppMotion.stillGap` 100ms（`:135`） | 換頁結束 → 停 → 滑進 | `lib/features/audiobook/audiobook_mini_button.dart:72`、`:124`、`:132-139`、`:176-177` |
| 有聲書「定時」面板 | 底部面板（同上一列） | 同上 | 無 | — | `lib/features/audiobook/audiobook_page.dart:1101-1111`（`AppBottomSheet.showCustom`） |
| 漫畫「更多」動作表 | 底部面板（同上一列） | 同上 | 無 | — | `lib/features/comic_reader/comic_reader_page.dart:795-799`（`showAppActionSheet`） |
| 漫畫閱讀選單進場 | 同閱讀選單 | 同閱讀選單 | 漫畫內容先畫好，停 `AppMotion.stillGap` 才掀開（`comic_reader_page.dart:430-448`） | 同閱讀選單 | `lib/features/comic_reader/comic_reader_menu.dart:89`；`comic_reader_page.dart:448` |
| 漫畫紙色列（選單裡的色票列） | `AppMotion.menu` 200ms | 未逐行核 | 無 | — | `lib/features/comic_reader/comic_paper_tint_row.dart:116` |

## 三、不一致

分類：**刻意**（有 ADR 或提交的理由）、**沒有記錄的理由**（看起來各寫各的）。

### 面板

1. **收起時長不一**：玻璃選單收 160ms（常數，`glass_menu.dart:191`）；提示框收 200ms（沿用開的時長，`app_dialogs.dart:218`）；底部面板收 200ms（Flutter 預設，`bottom_sheet.dart:28`）。
   - 玻璃選單 160ms：**刻意**。提交 `d8073ebb`（常數從 `:229` 那行抽出；註解說「選了項目後等它收完才做重工作，ADR 0037 策略一」）。
   - 提示框與底部面板 200ms：**沒有記錄的理由**。`app_dialogs.dart:218` 沒有寫 reverse；`popup_routes.dart:159-200` 沒傳 `sheetAnimationStyle`。
2. **底部面板沒走 token**：開 250ms、`legacyDecelerate`（Flutter 預設），`AppMotion.menu` 的註解卻寫「選單、面板滑入」用 200ms + `menuCurve`（`app_tokens.dart:233-236`）。
   - **沒有記錄的理由**（App 沒有覆寫；`docs/design/motion.md` 也沒寫底部面板的時長）。證據：`popup_routes.dart:159-200` 無 `animationStyle`；`app_tokens.dart:233-236`。
3. **玻璃選單開用 `springCurve`，`menuCurve` 卻被寫成「選單、面板滑入」用的**：同樣是 200ms 的選單，玻璃選單 `springCurve`（`glass_menu.dart:333`）；分頁列收起、章名拖曳鈕、有聲書迷你鈕用 `menuCurve`（`floating_tab_bar.dart:77`、`chapter_scrollbar.dart:307`、`audiobook_mini_button.dart:139`）。
   - **沒有記錄的理由**。`springCurve`、`menuCurve` 與玻璃選單的用法都來自 `aed1da3d`（「paper-ink glass kit」），提交訊息沒寫為什麼玻璃選單用彈簧。
4. **章名泡泡收起寫死 160ms，沒用 `glassMenuExitDuration`**：數值同玻璃選單，但寫死、註解卻說「同跳出的玻璃選單」（`chapter_scrollbar.dart:66-71`）。
   - **沒有記錄的理由**（各寫各的，值相同）。引入提交 `47442100`。
5. **選字選單展開 140ms、無曲線（linear）**：其他面板都用 `AppMotion` 的 token 與 easeOutCubic 或彈簧。
   - **沒有記錄的理由**。首次出現 `_expand = 140` 是提交 `722b9d71`（主要是加回風格，訊息沒提選字選單的時長）。
6. **玻璃按鈕按下 90ms、`easeOut`（寫死）；回彈用 `AppMotion.spring` 400ms**：`docs/design/motion.md`「按壓回饋」只寫回彈，沒寫按下時長。
   - **沒有記錄的理由**。首次出現字面量 90ms 是提交 `aed1da3d`。
7. **目錄面板 246ms＋彈簧 fling，玻璃選單 200ms＋彈簧**：兩種手感。
   - **刻意**。提交 `2ea9bffc`（目錄從 Scaffold 抽屜改成自己做的面板，註解「速度都照 Flutter 的 Scaffold 抽屜」，`reader_side_panel.dart:36-41`）。已核 Flutter 抽屜的 `_kBaseSettleDuration = 246ms`、`_kMinFlingVelocity = 365`（`packages/flutter/lib/src/material/drawer.dart:63-64`）。
8. **閱讀選單進 320ms、出 200ms，其他選單 200ms／160ms**：長度不同。
   - **刻意**。提交 `3542abe3`（進場改三塊錯開、比選單長）；`app_tokens.dart:237-240` 註解說明「蓋在正文上的大塊選單看得出從邊緣進來；收起比進場短」。

### 換頁

（七種換頁類型是 ADR 0020 刻意不同，不列為不一致。）

1. **分頁切換首次停 100ms、之後 0ms**：`main_page.dart:560`（`firstVisit ? AppMotion.stillGap : Duration.zero`）。
   - **刻意**。提交 `4f0a89d6`（#268，「點分頁的動畫不再頓：重工作移到畫面靜止時」）；首次進分頁要建頁，之後不用。
2. **拖曳返回收尾 50–200ms，換頁本身 150–500ms**：`back_swipe.dart:15-16`；換頁時長 `app_page_transition.dart:21-41`。
   - **刻意**。`docs/design/motion.md` 寫明照 Telegram（拖過門檻就送完，剩下距離除以速度）。
3. **系統收回（`_restoreIfUncovered`）用 `Curves.linear`，其餘放開都用 `BackSwipe.releaseCurve`**：`app_page_transition.dart:240-241`。
   - **刻意**。註解說「照路由開啟的速度等速收回整頁」（同一段函式的上方註解）。
4. **分頁列膠囊彈簧 400ms、分頁頁面用所選換頁的 280–500ms**：兩條時間線不同步。
   - **刻意**。`main_page.dart:235-237` 註解；`ADR 0020`（點分頁照選定的動畫）。

### 其他（不在兩類內，順手記）

- 漫畫點按捲動 `comic_strip_view.dart:833-834`：250ms、`easeOutCubic`（寫死）。**沒有記錄的理由**（提交 `af311975` 引入）。
- 漫畫雙擊縮放 200ms `decelerate`（`comic_strip_view.dart:133`、`:781-783`）、放大甩動 400ms `decelerate`（`:738`，註解「照 Mihon 的 zoomFling」）。**刻意**（註解有來源）。

## 拿不準

- 玻璃選單 `springCurve` 的理由：只追到 `aed1da3d` 引入，沒看到理由文字。
- 選字選單 `AnimatedSize` 的 linear：由 Flutter 預設推定，未實機確認。
- 提示框關閉時長：依 `PopupRoute` 預設（`routes.dart:148`）推定，沒逐行核 `DialogRoute`。
- 按壓 90ms 的來源：只追到 `aed1da3d`，訊息沒說理由。
- 覆蓋的 340ms 淡出（motion.md 寫淡 360ms）與展開的尾端淡出：只核了 `_expandTail`，沒逐行核覆蓋的淡出時長。
- 「對話框式整頁」在 repo 裡沒有獨立路由（搜尋 `fullscreenDialog`、`showGeneralDialog` 等皆無），是否有別的意思未確認。
