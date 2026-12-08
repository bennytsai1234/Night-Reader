# 動畫節奏

全 App 動畫的節奏：時長、動畫曲線、預留停頓、先後順序。前半是統一規則，後半是每一處現在的樣子；為什麼這樣定在 ADR 0095。動畫的外觀（誰動、誰淡）在 `motion.md`，載入與骨架的外觀在 `loading.md`，流暢策略在 ADR 0037。

表裡的時長與動畫曲線照程式現在寫的；「不一致」寫 ADR 0095 怎麼處理，改程式的提交會同步更新表。

## 統一節奏

數字都在 `lib/shared/theme/app_tokens.dart` 的 `AppMotion`，新動畫先從這裡挑，不自己寫數字。

| 常數 | 數字 | 用在 |
|---|---|---|
| `AppMotion.fade` + `fadeCurve`（easeInOut） | 250ms | 內容淡入淡出、換內容、玻璃與提示框的淡 |
| `AppMotion.menu` + `menuCurve`（easeOutCubic） | 200ms | 選單、面板、小元件滑入或放大 |
| `AppMotion.spring` + `springCurve` | 400ms | 選取指示、按壓回彈、書卡移位、分頁列膠囊 |
| `AppMotion.stillGap` | 100ms | 預留停頓 |
| `SkeletonReveal.defaultDuration` | 600ms | 骨架長出與骨架換場，由左而右 |
| `AppMotion.skeletonPulse` | 800ms | 骨架呼吸半輪，一輪 1.6 秒 |
| `AppMotion.themeReveal` + `themeRevealCurve`（easeInOutCubic） | 450ms | 深淺與風格的墨水暈開 |
| `AppMotion.scroll` + `Curves.easeOutCubic` | 260ms | 程式自己捲到某處 |

### 換頁

- 七種換頁照來源 App 的原始碼各用各的時長與動畫曲線，由使用者選（ADR 0020）；`AppPageTransition` 的 `duration` 是唯一的時長來源，分頁切換、開書、系統預測返回都用它。
- 拖曳返回：送完 0.05–0.2 秒（照放開速度）、彈回 0.1 秒，照 Telegram（`BackSwipe`）。
- 分頁切換第一次進這個分頁停 `AppMotion.stillGap`，之後不停（#268）；分頁列膠囊用 `AppMotion.spring`，和頁面各走各的時間線。
- 例外：無，上面每條都是照來源 App 或有記錄的刻意做法。

### 骨架

- 骨架長出與骨架換場一律 `SkeletonReveal.defaultDuration`（0.6 秒）、由左而右、每個位置套 `AppMotion.fadeCurve`（ADR 0024、0025）。
- 呼吸一輪 `Skeleton.breathCycle`（= `AppMotion.skeletonPulse` × 2 = 1.6 秒）；開 App 的書架只呼吸一口 `LaunchEntranceMotion.breath`（0.3 秒，ADR 0025）。
- 閱讀器紙上的骨架長完先停在最深 `LoadingVeilController.restBeforeBreath`（0.5 秒），正文在這段內排好就不呼吸（ADR 0037 補充）。
- 例外：清單項目的小切換只淡不掃，用 `AppMotion.fade`（ADR 0025）。

### 等資料

- 資料到了，內容先在骨架底下一幀一塊建好，再照骨架換場換上；一般頁面（書源管理、有聲書播放器、找書、書籍詳情、發現、分組清單）照呼吸當下的相位直接建、建好直接換場，不收住呼吸、不停 `AppMotion.stillGap`（ADR 0095）。
- 等封面：一般頁面最多等 `AppMotion.revealCoverWait`（0.3 秒）；開 App 的書架等手機裡已有的封面全部畫得出來（`CoverWait.onDevice`）；書籍詳情、有聲書、發現分類頁不等。
- 開 App 的書架與閱讀器掀紙，正文或書架準備好、畫完才隔 `AppMotion.stillGap` 換場（ADR 0031、0035、0037）。
- 例外：搜尋結果與搜尋進度各自以 100ms 合併、動畫播完下一幀才放入，不停 `AppMotion.stillGap`（ADR 0037 策略三）。

### 換場

- 原地換內容整片淡，用 `AppMotion.fade` + `AppMotion.fadeCurve`；角標、封面、空態、搜尋頁內容互換、多選工具列、更新檢查提示都是。
- 書架網格與列表互換、換排序：先停 `AppMotion.stillGap` 再淡 `AppMotion.fade`（ADR 0037 策略一）。
- 書卡移位用 `AppMotion.spring` + `springCurve`；搜尋結果移位用 `AppMotion.fade`，和新列的淡入同時完成（`motion.md`）。
- 深淺與風格的墨水暈開 `AppMotion.themeReveal`：圓要擴到螢幕最遠角，所以比 `fade` 長。

### 面板

- 小元件的放大與選單類的曲線用 `AppMotion.menu` + `AppMotion.menuCurve`；選字選單展開時長保留 0.14 秒（比選單短，改成 0.2 秒會變慢）、曲線用 `menuCurve`。
- 底部面板（含動作表、閱讀器的外觀與排版／朗讀／替換規則面板、有聲書定時面板，全部經 `pushAppSheet`）維持 Flutter 預設，開 0.25 秒 `legacyDecelerate`、收起 0.2 秒：比閱讀選單收起長，滑到位時畫面已靜止才建內容；改成 0.2 秒會讓建內容那一幀落在選單收起的最後一幀，動畫中單幀重建超過 CI 工作量上限（ADR 0095）。
- 玻璃選單類收起 `glassMenuExitDuration`（0.16 秒）：玻璃選單、章名泡泡；提示框與底部面板收起 0.2 秒。
- 例外：玻璃選單與章名泡泡開場用 `springCurve`（從錨點的角展開，`motion.md`）；目錄面板照 Flutter 的抽屜用 246ms 彈簧（`2ea9bffc`）；閱讀選單進 0.32 秒、出 0.2 秒、亮度條晚 60ms（`3542abe3`）；按壓 90ms 與淡墨 200ms 是按壓回饋，不在六類內。

### 捲動

- 程式自己捲到某處（不是接手指速度的甩動）一律 `AppMotion.scroll` + `Curves.easeOutCubic`：書籍詳情捲到目錄與定位目前章、發現展開書源、漫畫上下一屏、書源除錯捲到底。260ms 取自閱讀器翻頁速度「標準」與字定位已在用的 `_viewportMotionDuration`。
- 例外：閱讀器翻頁用使用者選的翻頁速度（快 160／標準 260／慢 400ms）；接手指速度的甩動照 Mihon 用 `Curves.decelerate`（拖曳溢出文字 300ms、漫畫放大甩動 400ms、漫畫縮放 200ms）；目錄捲軸停止捲動 1.5 秒後才淡出。

## 盤點

「開」是進場、「關」是退場。檔案:行號以改動前的程式為準。同一件事只在一類寫完整，另一類一句話指過去。

### 換頁

| 名稱 | 時長 | 動畫曲線 | 預留停頓 | 先後順序 | 檔案:行號 |
|---|---|---|---|---|---|
| 上浮 | 280ms，開關相同 | 開 easeOutCubic；關同一條從滿往下扣 | 第一、二幀停在起點（ADR 0018） | 與底頁變暗同步 | `app_page_transition.dart:21`、`transition_poses.dart:79` |
| 平移（預設，Telegram iOS） | 500ms | 開關 `telegramSpring` Cubic(0.23, 1.0, 0.32, 1.0)，關用 1−f(t) | 同上 | 底頁視差與陰影同步 | `app_page_transition.dart:25`、`transition_poses.dart:15`、`:82` |
| 滑入（Telegram Android） | 150ms | 開關 `_Decelerate(1.5)` | 同上 | 底頁不動 | `app_page_transition.dart:28`、`transition_poses.dart:18`、`:84` |
| 推進（Android 14） | 450ms | 開 `easeInOutCubicEmphasized`、關 `emphasizedDecelerate` | 同上 | 舊頁前 25% 時間淡掉 | `app_page_transition.dart:31`、`transition_poses.dart:22-23`、`:87` |
| 覆蓋（Legado MD3） | 位移 480ms、淡 360ms | 開 `fastOutSlowIn`、關 `legacyDecelerate` | 同上 | — | `app_page_transition.dart:35`、`transition_poses.dart:27-28`、`:98-100` |
| 縮放（共享 Z 軸） | 300ms | 同覆蓋 | 同上 | 先出後進 | `app_page_transition.dart:38`、`transition_poses.dart:111` |
| 展開（iOS 18 縮放） | 500ms | 開關 `telegramSpring`；尾端 12% 以 `fadeCurve` 淡掉 | 同上；沒有卡片時從手指按下處長出 | 起點那一列在結束前淡掉 | `app_page_transition.dart:41`、`transition_poses.dart:123`、`:165`、`:179` |
| 一般頁與開書的換頁 | 照所選換頁，開關相同 | 照所選換頁 | 第一幀不算 | 頁面被蓋住與露出時不整頁重建 | `app_page_transition.dart:78`、`:81`、`book_open_route.dart:19` |
| 左緣拖曳返回 | 送完 50–200ms（照放開速度）、彈回 100ms | `BackSwipe.releaseCurve`，從放開速度接著走 | 感應區 20 寬；放開門檻 20% 或 1000pt/s | 放開後才送完或彈回 | `back_swipe.dart:11-12`、`:15-17`、`:22`、`app_page_transition.dart:362` |
| 手勢途中被蓋住後補回 | 所選換頁時長 × (1 − 進度) | `Curves.linear` | 等一幀 | 蓋上來的頁返回播完才補 | `app_page_transition.dart:240-241` |
| 底部分頁切換 | 所選換頁時長 | 線性進度，形狀由所選換頁決定 | 第一次進這個分頁停 `stillGap`，之後 0 | 先拍快照、停、再播 | `main_page.dart:555`、`:560` |
| 主頁分頁的預測返回收尾 | 送完 `BackSwipe.finishDuration`、彈回 `cancelDuration` 100ms | `BackSwipe.releaseCurve` | — | 放開後 | `main_page.dart:756`、`:783` |
| 分頁列膠囊滑過去 | `AppMotion.spring` 400ms（直接換時 0） | `springCurve` | 無 | 頁面先走、膠囊用彈簧接 | `floating_tab_bar.dart:405-407` |
| 分頁列收起與顯示 | `AppMotion.menu` 200ms | 顯示 `menuCurve`、收起 `easeInCubic` | 無 | — | `floating_tab_bar.dart:76-77` |
| 分頁列項目按下縮放 | `AppMotion.menu` 200ms | `springCurve` | 無 | — | `floating_tab_bar.dart:421` |
| 開書：骨架淡出 | `AppMotion.fade` 250ms | `fadeCurve` | 等換頁播完才載入 | 與換頁同時開始 | `reader_page.dart:227-229` |

不一致：

1. 分頁切換第一次停 100ms、之後 0：刻意（`4f0a89d6`、#268：重工作移到畫面靜止時；首次進分頁才要建頁）。ADR 0095：不改。
2. 拖曳返回收尾 50–200ms、換頁本身 150–500ms：刻意（照 Telegram，`motion.md`）。ADR 0095：不改。
3. 手勢途中被蓋住後補回用 `Curves.linear`、其他放開用 `releaseCurve`：刻意（照路由開啟的速度等速收回整頁，註解在 `app_page_transition.dart`）。ADR 0095：不改。
4. 分頁列膠囊用 400ms 彈簧、頁面用所選換頁的 150–500ms：刻意（`main_page.dart:248`、`:459-461` 註解、ADR 0020）。ADR 0095：不改。
5. 七種換頁各自的時長與動畫曲線：刻意（ADR 0020，照來源 App）。ADR 0095：不改。

### 骨架

| 名稱 | 時長 | 動畫曲線 | 預留停頓 | 先後順序 | 檔案:行號 |
|---|---|---|---|---|---|
| 開 App 骨架長出 | `SkeletonReveal.defaultDuration` 600ms | 由左而右，每個位置套 `fadeCurve` | 準備與畫完後隔 `LaunchEntranceMotion.idle`（= `stillGap`）100ms 才開始 | 長出 → 停 100ms → 呼吸（書沒讀到時） | `skeleton_reveal.dart:36`、`:47-55`、`launch_entrance.dart:144`、`:360` |
| 開 App 骨架呼吸 | 一口 `breath` 300ms、一輪 `breathCycle` 600ms | `fadeCurve`，最淺 0.55，由左而右 lag 0.5 | 呼完停 `pause`（= `breath`）300ms 再收住在最深 | 書沒讀到才呼吸；讀到收住後換場 | `launch_entrance.dart:131`、`:134`、`:138`、`skeleton.dart:49`、`:151`、`:624`、`:642` |
| 開 App 收住後的定格換場 | 600ms | 同長出 | 拍兩張定格圖後隔 `idle` 100ms | 骨架長完且書已讀到時不呼吸，直接拍圖換場 | `launch_entrance.dart:144`、`:243`、`snapshot_sweep.dart:283` |
| 閱讀器紙上的骨架長出 | 600ms | 由左而右 `SkeletonReveal` | 無；長出時不呼吸 | 紙蓋上 → 骨架長出 | `loading_veil.dart:163-168` |
| 閱讀器紙上的骨架長完停在最深 | 500ms（`restBeforeBreath`） | — | 500ms 內正文排好就不呼吸直接掀紙，超過才呼吸 | 長完 → 停 → 呼吸 | `loading_veil.dart:191`、`:196-205` |
| 閱讀器紙上的骨架呼吸 | 一輪 1600ms | `fadeCurve`，最淺 0.55 | 正文排好後等這一口呼完、停回最深才掀紙（ADR 0037 補充） | 呼吸中正文到 → 收住 → 掀紙 | `skeleton.dart:154`、`loading_veil.dart:204` |
| 閱讀器紙上的骨架淡掉（換章、紙留著） | 600ms 反向 | `fadeCurve` | 淡掉同時呼吸收住 | 淡掉 → 新骨架之後再長 | `loading_veil.dart:178-183` |
| 閱讀器掀紙 | 600ms（`reveal.duration`） | 強度套 `fadeCurve` | 正文畫好後停 `stillGap` 100ms | 排好正文 → 停 → 掀紙 | `loading_veil.dart:267-268`、`reader_text_view.dart:461-468` |
| 閱讀器紙淡入蓋住舊字 | `AppMotion.fade` 250ms | `fadeCurve` | 無 | 蓋滿才換內容 | `loading_veil.dart:31-37` |
| 一般頁面骨架重新載入（回來） | 600ms 反向 | 由左而右 | 無 | 載入中 → 骨架淡回 | `skeleton_switcher.dart:136`、`:263-264` |
| 一般頁面骨架呼吸 | 一輪 1600ms（`skeletonPulse` 800ms × 2） | `fadeCurve`，最淺 0.55 | 無；資料到了不收住 | 換場期間骨架照原相位繼續呼吸，播完才移除 | `skeleton.dart:134`、`:151`、`:154`、`skeleton_switcher.dart:307-316` |
| 一般頁面骨架換成內容（書源管理、有聲書播放器、發現、書籍詳情、分組清單） | 600ms | 由左而右 | 等封面後直接開始，不停 | 內容先在骨架底下建好 → 換場 | `skeleton_switcher.dart:188-199`、`:263`、`sliver_skeleton_switcher.dart:107`、`source_manager_page.dart:602`、`explore_page.dart:114`、`audiobook_page.dart:461` |
| 推入的分組清單頁 | 600ms | 由左而右 | 換頁播完（`TransitionSettled.entered`）才建內容 | 換頁播完 → 一幀一列建內容 → 換場 | `grouped_list.dart:213-219`、`:316` |
| 有聲書播放器 | 600ms | 由左而右 | 換頁播完才開始載入 | 換頁播完 → 載入 → 換場 | `audiobook_page.dart:231-233`、`:461-462` |
| 清單項目的小切換 | `AppMotion.fade` 250ms | `fadeCurve`，整片淡入、不掃 | 無 | 出現後淡入 | `sliver_skeleton_switcher.dart:467-476` |

開 App 的定格換場與閱讀器掀紙屬於換場，只在這裡寫；「換場」那節指到這裡。

不一致：

1. 呼吸一輪長度：開 App 600ms、其他 1600ms。刻意（使用者 2026-10-24 定，ADR 0025 第 7 條，`launch_entrance.dart:121-129` 註解）。ADR 0095：不改。
2. 資料到時骨架的呼吸處理：開 App 收住到最深才建（ADR 0031、0035）；閱讀器停 0.5 秒在最深（ADR 0037 補充）；一般頁面照相位直接建、不收住。一般頁面這樣做有記錄（#749 試過收住，換場晚約 1.7 秒、單幀反而變多，`f9ec50ab` 的提交訊息「試過沒收的」），但 ADR 0031、0037 沒寫這個例外。ADR 0095：不改，ADR 0031、0037 補上例外；進書源管理、有聲書播放器與找書時骨架換成內容前那一下頓不頓，列進手機驗收。
3. 換場前的預留停頓：開 App 與閱讀器 100ms、一般頁面沒有。沒有記錄的理由。ADR 0095：不改。呼吸中畫面本來就在動，沒有靜止的畫面可停；要停就得先收住呼吸，等於 #749 試過的做法。
4. 骨架換場時長：一律 600ms，清單項目小切換與閱讀器紙淡入 250ms。刻意（ADR 0025，小切換整片淡入、不掃，使用者 2026-10-17 選定）。ADR 0095：不改。
5. 閱讀器骨架長完先停 0.5 秒、其他地方停 0.1 秒：刻意（0.5 秒讓正文在這段內排好，ADR 0037 補充、`reader.md`；漫畫同，`comics.md`）。ADR 0095：不改。

### 等資料

| 名稱 | 時長 | 動畫曲線 | 預留停頓 | 先後順序 | 檔案:行號 |
|---|---|---|---|---|---|
| 等封面（一般，`CoverWait.brief`） | 最多 `AppMotion.revealCoverWait` 300ms，逾時的換場後各自淡入 | — | 排隊的塊不算在內 | 內容建完 → 等封面 → 換場 | `cover_reveal.dart:112-116`、`app_tokens.dart:232` |
| 等封面（開 App 書架，`CoverWait.onDevice`） | 不設上限，手機裡已有的封面全部畫得出來才換 | — | 收住呼吸、畫面靜止後才建 | 靜止時一次建好 | `cover_reveal.dart:112-114`、`bookshelf_page.dart:667` |
| 不等封面（書籍詳情、有聲書、發現分類頁） | 無 | — | 無 | 資料到 → 直接換 | `skeleton_switcher.dart:188`、`audiobook_page.dart:461-462`、`explore_page.dart:114` |
| 排隊建內容（一般頁面） | 無時長，一塊一幀 | — | 無 | 資料到 → 一塊一幀 | `cover_reveal.dart:85-92`、`skeleton_switcher.dart:170` |
| 換場前靜止再放（開 App 書架） | `stillGap` 100ms | — | 拍好兩張定格圖後停 | 靜止 → 換場 | `launch_entrance.dart:144`、`snapshot_sweep.dart:311` |
| 掀紙前的停頓（閱讀器） | `stillGap` 100ms | — | 正文畫好後停 | 建正文 → 畫好 → 停 → 掀紙 | `reader_text_view.dart:461-468` |
| 搜尋結果陸續到時排隊 | 合併 `_publishDelay` 100ms | — | 動畫在播時排隊；播完下一幀放入，不停 | 結果回來 → 合併 → 動畫中排隊 → 放入 | `search_model.dart:553`、`:562`、`search_page.dart:281-290` |
| 搜尋進度通知合併 | `_progressNotifyDelay` 100ms | — | 無 | 進度更新合併 | `search_provider.dart:173`、`:181` |
| 首頁啟動工作依序開始 | `_launchWorkGap` 16ms | — | 每件之間隔一幀（ADR 0029） | 進場播完 → 逐件開始 | `main_page.dart:337`、`:357` |
| 分頁切換首次停頓 | `stillGap` 100ms（之後 0） | — | 先拍快照、停、再播 | 見「換頁」 | `main_page.dart:555-566` |
| 閱讀選單從別頁回來才顯示 | — | — | 先隱藏、等一幀後開別頁、開完才顯示 | 先收 → 開頁 → 再顯示 | `reader_menu_panel.dart:20` |

不一致：

1. 等封面上限：書架無上限（ADR 0031）、一般頁面 300ms（ADR 0029）、書籍詳情／有聲書／發現分類頁不等。前兩者刻意；後者沒有記錄的理由。ADR 0095：不改，這幾頁等封面會讓內容晚出現。
2. 搜尋結果動畫播完下一幀就放入、不停 0.1 秒，ADR 0037 策略三寫「做完隔 0.1 秒」。沒有記錄的理由。ADR 0095：不改，停 0.1 秒會讓結果更晚出現。
3. 搜尋合併 100ms 與 `stillGap` 同值：數字相同但用途不同（合併是避免上百個書源陸續回來時逐一重建，`search_model.dart:546-552` 註解）。ADR 0095：不改。
4. 啟動工作間隔 16ms、不是 `stillGap`：刻意（一件一幀，ADR 0029，`main_page.dart:331-334` 註解）。ADR 0095：不改。
5. 一般頁面資料到了不收住呼吸、不停 `stillGap`：見「骨架」不一致 2、3。

### 換場

骨架換場、開 App 定格換場與閱讀器掀紙見「骨架」；閱讀選單進場退場與選字選單展開見「面板」。

| 名稱 | 時長 | 動畫曲線 | 預留停頓 | 先後順序 | 檔案:行號 |
|---|---|---|---|---|---|
| 深淺與風格的墨水暈開 | `AppMotion.themeReveal` 450ms | `themeRevealCurve`（easeInOutCubic） | 換色重建的下一幀才開始暈開（ADR 0018） | 拍舊畫面 → 換設定 → 暈開；暈開中再切換排隊 | `app_tokens.dart:256-257`、`theme_reveal_scope.dart:80`、`:86` |
| 書架網格↔列表、換排序的整頁交叉淡化 | 總長 `fade + stillGap` 350ms：前 100ms 靜止、淡 250ms | `fadeCurve`（`Interval`） | 排序選單收起 `glassMenuExitDuration` 160ms + `stillGap` 100ms；新清單先建好 | 選單收起 → 靜止 → 建新清單 → 交叉淡化 | `bookshelf_page.dart:548`、`:802-817` |
| 書架空態切換 | `AppMotion.fade` 250ms | `fadeCurve` | 無 | — | `bookshelf_page.dart:763-765` |
| 書卡移位（重排、移入、移出） | 彈簧 `AppMotion.spring` 400ms；移出淡出 `fade` 250ms | 位移 `springCurve`；淡入 `Interval(0, 250/400)` 套 `fadeCurve` | 排序前的交叉淡化已停 | 移出的先淡出，其他書卡再滑過去；新書淡入與移動同時完成 | `bookshelf_motion.dart:28`、`:30`、`:125-126`、`:133` |
| 搜尋結果串流淡入 | `AppMotion.fade` 250ms | `fadeCurve` | 等畫面靜止才放入（ADR 0037 策略三） | 資料到 → 排隊 → 靜止時放 → 淡入 | `search_page.dart:1629-1643` |
| 搜尋結果重新排序（列移位） | `AppMotion.fade` 250ms | `fadeCurve` | 無 | 與新列淡入同時完成（`motion.md`） | `search_page.dart:1394-1403` |
| 搜尋頁內容互換 | `AppMotion.fade` 250ms（系統關動畫時 0） | `fadeCurve` | 無 | — | `search_page.dart:1345-1361` |
| 封面淡入 | `AppMotion.fade` 250ms（已解碼的即時圖 0） | `fadeCurve` | 無 | 圖解碼好才淡入 | `book_cover_widget.dart:543-548` |
| 更新檢查提示文字替換 | `AppMotion.fade` 250ms | `fadeCurve` | 無 | 回來時換字、不收起再開 | `bookshelf_page.dart:1456-1462` |
| 書架勾選圈 | `AppMotion.menu` 200ms | `menuCurve` | 無 | — | `bookshelf_book_tiles.dart:69-74` |
| 書卡角標出現、消失、換字 | `AppMotion.fade` 250ms | `fadeCurve` | 無 | 同一膠囊換字時寬度跟著淡換 | `bookshelf_book_tiles.dart:175-177` |
| 書架多選工具列（忙碌↔按鈕） | `AppMotion.fade` 250ms | `fadeCurve` | 無 | — | `bookshelf_book_tiles.dart:1014-1016` |
| 書籍詳情定位目前章（遠，要蓋住） | 頁底色蓋上 `fade` 250ms、掀開 250ms；跳轉無動畫 | `fadeCurve` | 蓋滿後等一幀再換清單跳轉 | 蓋 → 跳 → 掀開（ADR 0037 場景表） | `book_detail_page.dart:170-174`、`:1166-1175`、`:1209` |
| 書籍詳情封面背景淡入 | `AppMotion.fade` 250ms | `fadeCurve` | 無 | — | `book_cover_ambience.dart:109-110` |
| 分段控制選取指示滑動 | `AppMotion.spring` 400ms | `springCurve` | 無 | — | `glass_segmented.dart:161-164` |
| 列滑出動作滑開、收回 | `AppMotion.spring` 400ms；帶時長時 `menu` 200ms | `springCurve`；帶時長時 `menuCurve` | 無 | — | `swipe_actions.dart:214-217` |

不一致：

1. 網格↔列表交叉淡化總長 350ms、其他 250ms：刻意（前 100ms 讓新清單建好，淡化本身仍是 250ms，ADR 0037 策略一，`bookshelf_page.dart:798-801` 註解）。ADR 0095：不改。
2. 墨水暈開 450ms、骨架換場 600ms：刻意（圓要擴到最遠角，`app_tokens.dart:253-255` 註解；骨架換場 ADR 0024）。ADR 0095：不改。
3. 書卡移位用 400ms 彈簧、搜尋結果移位用 250ms（`AppMotion.fade`）：`motion.md` 兩邊都寫了做法，沒寫為什麼時長不同，沒有記錄的理由。ADR 0095：不改，搜尋結果的移位要和新列的淡入同時完成（`motion.md`）；改成 400ms 會讓結果更晚到位。
4. 骨架換場與小切換 600ms／250ms：見「骨架」不一致 4。

### 面板

| 名稱 | 時長 | 動畫曲線 | 預留停頓 | 先後順序 | 檔案:行號 |
|---|---|---|---|---|---|
| 底部面板（`pushAppSheet`，含動作表、有聲書定時、漫畫「更多」、閱讀器的外觀與排版／朗讀／替換規則面板） | 開 250ms、關 200ms（Flutter 預設，App 沒傳 `sheetAnimationStyle`） | 開關 `Easing.legacyDecelerate`（Flutter 預設） | 無 | 遮罩隨面板淡 | `popup_routes.dart:111`、`:159-200`、`app_dialogs.dart:683-693`、`audiobook_page.dart:1101-1111`、`comic_reader_page.dart:795-799`；Flutter 預設 `material/bottom_sheet.dart:27-29` |
| 提示框（`showAppAlert`、`showStatefulAppAlert`、`showAppConfirm`） | 開 `AppMotion.menu` 200ms、關沿用 200ms | 開關 `fadeCurve`，只淡不縮放 | 無 | 玻璃與模糊一起淡 | `app_dialogs.dart:218`、`:223` |
| 玻璃彈出選單（`showGlassMenu`）與長按預覽 | 開 `AppMotion.menu` 200ms、關 `glassMenuExitDuration` 160ms | 開 `springCurve`（從錨點的角展開）、關 `easeInCubic.flipped`；內容淡用 `fadeCurve` | 無；選了項目後等收完才做重的工作（ADR 0037 策略一） | 預覽框從錨點放大、抬起陰影 | `glass_menu.dart:191`、`:226`、`:229`、`:331-336` |
| 閱讀選單（上、下、亮度條）進場與收起 | 進 `readerMenuIn` 320ms（亮度條另加 `readerMenuStagger` 60ms）、出 `readerMenuOut` 200ms | 進 `Interval` 套 `easeOutCubic`、出 `easeInCubic.flipped` | 亮度條晚 60ms | 進場三塊錯開；收起三塊同時 | `app_tokens.dart:241-243`、`reader_menu_entrance.dart:46-56`、`reader_menu_layout.dart:48`、`comic_reader_menu.dart:89` |
| 漫畫閱讀選單進場 | 同閱讀選單 | 同 | 漫畫內容先畫好、停 `stillGap` 才掀開 | 同 | `comic_reader_page.dart:430-448` |
| 閱讀選單拖動章節的「本章 n/10」泡泡文字 | `AppMotion.fade` 250ms（靜止時 0） | `fadeCurve` | 無 | 按下淡入、放開淡出 | `reader_bottom_menu.dart:336-337` |
| 閱讀選單從別頁回來時才顯示 | — | — | 見「等資料」 | — | `reader_menu_panel.dart:20` |
| 目錄面板（`ReaderSidePanel`） | 基準 `_settleDuration` 246ms，開關都用彈簧 `fling`；最低甩速 365 | Flutter 彈簧，沒有曲線參數 | 先放在畫面外建好；那一幀超過 `_heavyFrame` 16ms 就停 `stillGap` 100ms 再滑 | 準備 → 視情況停 → 滑 | `reader_side_panel.dart:73-74`、`:79`、`:83`、`:180-208`、`:229`、`:235`、`:282` |
| 章名泡泡（目錄拖曳鈕旁） | 開 `AppMotion.menu` 200ms、關 `glassMenuExitDuration` 160ms | 開 `springCurve`、關 `easeInCubic.flipped` | 無；縮完才拿掉 | 按下從靠拖曳鈕那一側長大 | `chapter_scrollbar.dart:67-80` |
| 章名拖曳鈕淡入淡出 | `AppMotion.fade` 250ms；停止捲動 1500ms 後才淡出 | `fadeCurve` | 停 `_hideDelay` 1.5 秒 | — | `chapter_scrollbar.dart:51`、`:203-204` |
| 章名拖曳鈕放大縮小 | `AppMotion.menu` 200ms | `menuCurve` | 無 | — | `chapter_scrollbar.dart:306-307` |
| 選字選單展開 | `_expand` 140ms | `menuCurve` | 無 | 工具列寬度變化，收起沒有獨立時長 | `reader_text_selection_layer.dart:766`、`:936-940` |
| 玻璃按鈕按下與回彈 | 按下寫死 90ms；回彈 `AppMotion.spring` 400ms | 按下 `Curves.easeOut`；回彈 `springCurve` | 按下那一幀超過 `_heavyTapFrame` 16ms 就停 `stillGap` 才回彈（ADR 0037 策略一） | 點擊那一幀畫完才回彈 | `glass.dart:372`、`:407`、`:435-437` |
| 有聲書迷你播放鈕進場與收起 | 進 `AppMotion.menu` 200ms；收起同 controller | 進 `menuCurve`、收起 `easeInCubic` | 換頁完全被蓋住（`TransitionSettled.uncovered`）後停 `stillGap` | 換頁結束 → 停 → 滑進 | `audiobook_mini_button.dart:72`、`:124`、`:132-139` |
| 漫畫紙色列（選單裡的色票列） | `AppMotion.menu` 200ms | 未逐行核 | 無 | — | `comic_paper_tint_row.dart:116` |

不一致：

1. **底部面板開場 250ms `legacyDecelerate`（Flutter 預設），沒走 `AppMotion`**：有量到的理由。閱讀器的外觀與排版、替換規則面板「滑到位再隔一幀才在骨架底下逐列建內容」（`grouped_list.dart`，`TransitionSettled.entered` + `endOfFrame`）；面板開 250ms 比閱讀選單收起 200ms 長，滑到位時選單已收完、畫面靜止。改成 200ms 兩者同時結束，建內容那一幀落在選單收起的最後一幀，動畫中單幀重建 56→84、60→88，超過 CI 工作量上限 70、75。ADR 0095：不改，維持 Flutter 預設。
2. **章名泡泡收起寫死 160ms**，註解說「同跳出的玻璃選單」卻沒用 `glassMenuExitDuration`：沒有記錄的理由（值相同，各寫各的，`47442100`）。ADR 0095：對齊，改用 `glassMenuExitDuration`。
3. **選字選單展開 140ms、沒寫曲線（線性）**：時長沒有記錄的理由（`722b9d71`），但改成 0.2 秒會變慢。ADR 0095：時長保留 140ms，曲線對齊 `menuCurve`（多數元件用它）。
4. 玻璃選單開場用 `springCurve`、分頁列收起與章名拖曳鈕等 200ms 的元件用 `menuCurve`：沒有記錄的理由（`aed1da3d`）。ADR 0095：不改，玻璃選單從錨點的角展開要帶一點彈性，`motion.md` 已寫。
5. 收起時長 160ms 與 200ms 兩種：玻璃選單類 160ms 是刻意（`d8073ebb`，ADR 0037 策略一）；提示框與底部面板 200ms 沒有記錄的理由。ADR 0095：不改，各自一組，統一會讓其中一組變慢或變急。
6. 目錄面板 246ms 彈簧、玻璃選單 200ms 彈簧：刻意（`2ea9bffc`，照 Flutter 的抽屜 `_kBaseSettleDuration` 246ms、`_kMinFlingVelocity` 365）。ADR 0095：不改。
7. 閱讀選單進 320ms、出 200ms：刻意（`3542abe3`，蓋在正文上的大塊選單看得出從邊緣進來，`app_tokens.dart:237-240` 註解）。ADR 0095：不改。
8. 按壓 90ms 與淡墨 200ms 寫死：沒有記錄的理由（`aed1da3d`）。ADR 0095：不改，按壓回饋不在六類內，沒有多數可對齊。

### 捲動

程式自己捲到某處與甩動、翻頁都列在這裡。

| 名稱 | 時長 | 動畫曲線 | 預留停頓 | 先後順序 | 檔案:行號 |
|---|---|---|---|---|---|
| 閱讀器翻頁（點擊、音量鍵、選單的上下一屏） | 使用者選：快 160／標準 260／慢 400ms，預設慢 | `easeOutCubic` | 無 | 先確認排版窗口就緒；連點時從當下改捲到新目標 | `reader_page_turn_speed.dart:3-5`、`viewport_commands.dart:351`、`:352`、`:434`、`:435` |
| 閱讀器把某字或選取範圍捲進可見區 | `_viewportMotionDuration` 260ms | `easeOutCubic` | 無 | 排版窗口就緒 → 捲 → 收尾 | `viewport_commands.dart:131`、`:565-568` |
| 閱讀器文字翻頁時長的建構預設 | 260ms，實際由設定覆蓋 | — | — | — | `reader_text_view.dart:84` |
| 書籍詳情捲到目錄 | `AppMotion.spring` 400ms | `easeOutCubic` | 無 | — | `book_detail_page.dart:851-854` |
| 書籍詳情定位目前章（近，不蓋） | 寫死 320ms | `easeOutCubic` | 開始前等一幀 | — | `book_detail_page.dart:1158`、`:1258-1259` |
| 發現展開書源捲到頁首下方 | `AppMotion.fade` 250ms | `easeOutCubic` | 無 | — | `explore_page.dart:608-611` |
| 漫畫上下一屏（點擊區、音量鍵） | 寫死 250ms | `easeOutCubic` | 無 | 目標夾在捲動範圍內 | `comic_strip_view.dart:833-834` |
| 書源除錯捲到底 | 寫死 200ms | `easeOut` | 無 | — | `source_debug_page.dart:46-47` |
| 拖曳溢出文字放開後甩動 | 300ms | `Curves.decelerate` | 低於 `kMinFlingVelocity` 不動 | 放開 → 交接手勢 → 甩動 | `drag_overflow_text.dart:289`、`:296-297` |
| 漫畫放大時左右甩 | 400ms（照 Mihon 的 zoomFling） | `Curves.decelerate` | 無 | — | `comic_strip_view.dart:738`、`:742` |
| 漫畫縮放（雙擊等） | `zoomDuration` 200ms | `Curves.decelerate` | 無 | — | `comic_strip_view.dart:133`、`:781-783` |
| 漫畫自動捲動 | 無固定時長，每幀依經過時間 | — | 一直在播的動畫最多開 5 秒（ADR 0036） | — | `comic_strip_view.dart:845-870` |
| 選字拖到邊緣自動捲動 | 每幀依經過時間 | — | 無 | — | `reader_text_selection_layer.dart:465-490` |
| 目錄捲軸拖曳鈕淡入淡出、放大、章名泡泡 | 見「面板」 | | | | `chapter_scrollbar.dart:51`、`:67-80`、`:203-204`、`:306-307` |
| 目錄面板抽屜開合與甩動 | 見「面板」 | | | | `reader_side_panel.dart:73-84` |
| 返回手勢放開後完成或取消 | 見「換頁」 | | | | `main_page.dart:756`、`:783` |

不一致：

1. **程式捲到某處的時長各自定，沒有共用常數**：字定位 260、目錄定位 320、捲到目錄 400（誤用 `AppMotion.spring` 當時長）、展開書源 250（誤用 `AppMotion.fade`）、漫畫上下一屏 250、書源除錯 200。沒有記錄的理由（多數是最初提交時寫死的：`5a4c55ee`、`af311975`）。ADR 0095：對齊成新常數 `AppMotion.scroll` 260ms + `easeOutCubic`，數字取自閱讀器已在用的 `_viewportMotionDuration` 與翻頁速度「標準」，不是新數字；適用書籍詳情捲到目錄、書籍詳情定位目前章、發現展開書源、漫畫上下一屏、書源除錯捲到底。
2. **曲線混用**：`easeOutCubic`、`decelerate`、`easeOut`。書源除錯的 `easeOut` 沒有記錄的理由，ADR 0095：隨第 1 條改 `easeOutCubic`；拖曳溢出與漫畫甩動、縮放的 `decelerate` 照 Mihon 刻意（`comic_strip_view.dart:733` 註解）。
3. **閱讀器翻頁三段（160／260／400）、漫畫上下一屏 250、字定位 260**：閱讀器三段是使用者選的設定；漫畫上下一屏隨第 1 條對齊成 260ms。ADR 0095：翻頁速度不改。
4. **接手指速度的甩動 300／400／200ms**：刻意（照 Mihon，不是程式自己捲）。ADR 0095：不改。
5. **目錄捲軸停止捲動 1.5 秒才淡出**：這是停多久才收起，不是動畫時長，沒有多數可對齊。ADR 0095：不改。
