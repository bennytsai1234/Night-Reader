# 動畫節奏

全 App 動畫的快慢、曲線、預留停頓，與延後回收記憶體的靜止時間，都集中在 `lib/shared/theme/app_tokens.dart` 的 `AppMotion`，這份文件說明那張表。數字以表為準；畫面只引用表上的名字，不自己寫（守門測試 `test/shared/theme/app_motion_guard_test.dart` 擋）。節奏由使用者挑定，為什麼這樣定在 ADR 0095。動畫的外觀（誰動、誰淡）在 `motion.md`，載入與骨架的外觀在 `loading.md`，流暢策略在 ADR 0037。

## 怎麼改

- 要改快慢或曲線，先畫候選或用 `tool/frame_budget_compare.sh` 錄改前改後給使用者選；使用者選定才改，agent 不自行改動畫節奏。
- 改的時候只動 `AppMotion` 上的數字或曲線，並同步改 `test/shared/theme/app_motion_test.dart`（逐格核對數字與長短關係）與這份文件。畫面程式不必動。
- 三次貝茲曲線一律從 `AppCurves` 取（和 Flutter 同名曲線同一條，改用 `AppCubic` 解到浮點精度）。Flutter 的 `Cubic` 只解到 0.001，120Hz 時相鄰兩幀的步幅會差到一成、減速中途忽快忽慢（`docs/research/motion-audit.md`）；`test/shared/theme/app_curve_precision_test.dart` 逐點核對。
- 新動畫先從表上挑；沒有合用的，先在表上照用途加一格（加在對應的類別、寫明用在哪、和哪一格有長短關係），再引用。
- 守門測試掃 `lib/` 的動畫參數（`duration`、`curve`、`transitionDuration` 這類）與曲線，直接寫 `Duration(`、`Curves.`、`AppCurves.`、`AppCubic(` 這類值就失敗；不是動畫的等待（`Timer`、`Future.delayed`、逾時、防抖、重試、提示停留秒數）不在範圍。刻意照來源 App 的檔案列在測試的 `_exceptions`（見「例外」）。

## 換頁

- 七種換頁的時長與曲線各照來源 App，由使用者選（ADR 0020）：`AppPageTransition` 的 `duration` 是唯一的時長來源，分頁切換、開書、系統預測返回都用它。
- 拖曳返回送完 0.05–0.2 秒（照放開速度）、彈回 0.1 秒，照 Telegram（`BackSwipe`）。
- 分頁切換：發現在開 App 的進場播完就預先建好、畫過一幀，第一次切過去也不停；其他分頁（和預先建好之前就切過去的發現）第一次進先停 `stillGap`、之後不停（#268）；分頁列膠囊用 `spring`，和頁面各走各的時間線。

## 骨架

| 名字 | 數值 | 用在 |
|---|---|---|
| `skeletonReveal` | 600ms，由左而右、每個位置套 `fadeCurve` | 骨架長出與骨架換場：開 App 的定格換場、閱讀器掀紙、一般頁面骨架換成內容 |
| `skeletonSweepLag` | 總長的 30%（180ms） | 骨架長出與換成內容時右緣都比左緣晚 180ms 開始，每個位置淡換 420ms |
| `skeletonPulse` | 800ms | 骨架呼吸由深到淺一次；一般頁面與漫畫閱讀器紙上的骨架（文字閱讀器的紙不呼吸，ADR 0097） |
| `skeletonBreathCycle` | 1600ms（= `skeletonPulse` × 2） | 上述骨架呼吸一輪 |
| `launchBreath` | 300ms | 開 App 的骨架呼吸由深到淺一次 |
| `launchBreathCycle` | 600ms（= `launchBreath` × 2） | 開 App 的骨架呼吸一輪 |
| `launchBreathPause` | 300ms（= `launchBreath`） | 開 App 開始呼吸後多久收住，每個位置剛好呼一口 |
| `readerVeilRest` | 500ms | 會呼吸的紙（漫畫閱讀器）上的骨架長完先停在最深多久；內容在這段內好就不呼吸、直接掀紙，超過才呼吸 |

- 長短關係：`readerVeilRest` 比 `stillGap` 長，讓內容有時間好（ADR 0037 補充）。
- 清單項目的小切換只淡不掃，用 `fade`（ADR 0025）。
- 一般頁面（書源管理、有聲書播放器、找書、書籍詳情、發現、分組清單）資料到了，照呼吸當下的相位在骨架底下建內容、建好直接換場：不收住呼吸，換場期間骨架照原相位繼續呼吸，播完才移除。開 App 與閱讀器才收住呼吸（ADR 0031、0035、0037）。

## 等資料

| 名字 | 數值 | 用在 |
|---|---|---|
| `revealCoverWait` | 最多 300ms | 一般頁面換場前最多等封面解碼多久（`CoverWait.brief`）；逾時的封面換場後各自淡入。開 App 的書架不設上限（`CoverWait.onDevice`，ADR 0031） |
| `stillGap` | 100ms | 預留停頓：重工作在靜止的畫面上做完後，隔這麼久才播下一段動畫（ADR 0037 策略一）。用在開 App 的定格換場前、漫畫閱讀器掀紙前（文字閱讀器掀紙前停的是 `readerOpening.framesBeforeReveal` 幀，ADR 0097）、分頁第一次切換（還沒預先建好的）、書架換排序、目錄面板開啟那一幀太重時、玻璃按鈕按下那一幀太重時、迷你播放鈕與漫畫選單進場前 |

- 長短關係：`stillGap` 比 `latencySettle` 短，兩段動畫之間的停頓不能讓動畫中不回收記憶體的開關放開。
- 一般頁面與搜尋結果換上內容前沒有預留停頓：呼吸中的畫面本來就在動，沒有靜止的畫面可停；搜尋結果動畫播完下一幀就放入。
- 書籍詳情的文字好了不等封面，封面網路慢，換場後才出現；有聲書、發現分類頁同。

## 動畫中不回收記憶體

畫面在動的時候 Dart 先不做舊生區的記憶體回收，畫面靜止後才補做，回收的一次停頓就不會落在動畫裡（`AnimationLatency`，ADR 0036）。畫面在動是指有動畫在播，或手指按著移動過（拖著捲清單、拖閱讀器正文、返回手勢拖動時沒有動畫在跑）。全 App 只有這一個開關，開 App 的進場也經它；別處直接要求由守門測試擋。

| 名字 | 數值 | 用在 |
|---|---|---|
| `latencySettle` | 500ms | 畫面靜止多久才放開，放開後 Dart 補做延後的回收 |

長拖、滑行和循環動畫都等停穩才放開。切到背景或系統通知記憶體不足時立即放開，記憶體不足時等畫面靜止過才再開。

## 換場

| 名字 | 數值 | 用在 |
|---|---|---|
| `fade` + `fadeCurve`（easeInOut） | 250ms | 內容、封面、角標、空態、搜尋結果、多選工具列、提示文字的淡入淡出；玻璃與提示框的淡；原地換內容整片淡 |
| `spring` + `springCurve`（帶輕微回彈） | 400ms | 分頁選取指示與分頁列膠囊、分段控制選取指示、按壓放開的回彈、書卡移位、列滑出動作 |
| `cardShiftFadeCurve` | 前 `fade / spring` 比例走完 `fadeCurve` | 書卡移位時新書的淡入，和移位同時到位 |
| `viewSwitchFade` | 350ms（= `fade` + `stillGap`） | 書架網格與列表互換、換排序的整頁交叉淡化：前 100ms 靜止讓新清單建好，淡的部分仍是 `fade` |
| `viewSwitchInCurve`、`viewSwitchOutCurve` | 都等前面那段靜止過了才淡 | 上述交叉淡化兩邊的曲線 |
| `viewSwitchWait` | 300ms（= `glassMenuExit` + `stillGap`） | 玻璃選單選了換排序後，等選單收完再靜止，才開始換內容 |
| `themeReveal` + `themeRevealCurve`（easeInOutCubic） | 450ms | 深淺與風格切換時新配色從觸發點暈開 |

- 長短關係：`fade` 不比 `spring` 長（書卡淡入在移位前段完成）；`themeReveal` 比 `spring` 長——圓要擴到螢幕最遠角，400ms 以內在大螢幕上急、超過 500ms 又要等太久。
- 搜尋結果移位用 `fade`，和新列淡入同時完成（`motion.md`）。
- 書籍詳情定位目前章要蓋住時，頁底色蓋上、掀開各 `fade`，跳轉不帶動畫（ADR 0037 場景表）。

## 面板

| 名字 | 數值 | 用在 |
|---|---|---|
| `menu` + `menuCurve`（easeOutCubic） | 200ms | 玻璃彈出選單與章名泡泡打開（不帶彈性）、提示框、分頁列顯示、迷你播放鈕與閱讀按鈕滑入、章名拖曳鈕放大縮小、勾選圈、列滑出動作（帶時長時）、選字選單展開的曲線 |
| `exitCurve`（easeInCubic）、`exitReverseCurve` | 收起、退場的加速曲線 | 分頁列、迷你播放鈕、閱讀按鈕、多選工具列滑出；玻璃彈出選單、章名泡泡、閱讀選單收起（`exitReverseCurve` 給「控制器倒著播」的元件） |
| `glassMenuExit` | 200ms | 玻璃彈出選單與章名泡泡收起 |
| `readerMenuIn`、`readerMenuOut` | 進 320ms、出 200ms | 閱讀選單（上、下、亮度條）；進場只滑入、出場用 `exitReverseCurve` |
| `readerMenuStagger`、`readerMenuInCurve(delay)` | 亮度條晚 60ms | 三塊錯開進場，晚出發的那塊前段不動、之後照 `menuCurve`；收起三塊同時 |
| `sheetIn`、`sheetOut`、`sheetCurve`（`Easing.legacyDecelerate`） | 開 250ms、收 200ms | 底部面板（`pushAppSheet`，含動作表、閱讀器的外觀與排版／朗讀／替換規則面板、有聲書定時面板）；數字與曲線同 Flutter 預設 |
| `selectionMenuExpand` | 140ms，曲線 `menuCurve` | 選字選單「⋮」展開（工具列寬度變化） |
| `sidePanelSettle` | 246ms，彈簧收放、沒有曲線 | 目錄面板（`ReaderSidePanel`）控制器的基準時間，照 Flutter 抽屜的 `_kBaseSettleDuration`；開合實際由彈簧決定，從靜止開或關約 0.3 秒 |

- 長短關係：
  - 收起統一 0.2 秒：`glassMenuExit`、`readerMenuOut`、`sheetOut` 同值。收起比進場短、改用加速曲線。
  - `sheetIn`（250ms）比 `readerMenuOut` 長：閱讀器的外觀與排版、替換規則面板滑到位再隔一幀才在骨架底下逐列建內容，面板滑到位時閱讀選單已收完、畫面靜止；改成 200ms 兩者同時結束，建內容那一幀落在選單收起的最後一幀，動畫中單幀重建數會多上百個（量測的 `FRAME_WORK` 那行看得到）。
  - `readerMenuIn` 比 `menu` 長：蓋在正文上的大塊選單要看得出從邊緣進來。
  - `selectionMenuExpand` 比 `menu` 短：改成 200ms 會變慢。
  - `glassMenuExit`：選了項目後，畫面要等選單收完才做會重建內容的工作，工作不疊在收起動畫上（ADR 0037 策略一）。
- 提示框只淡不縮放：開關都用 `menu` 與 `fadeCurve`，玻璃與模糊一起淡。
- 分頁列膠囊與按下縮放用 `spring`／`springCurve`，見「換場」。

## 捲動

| 名字 | 數值 | 用在 |
|---|---|---|
| `scroll` + `scrollCurve`（easeOutCubic） | 400ms | 程式自己捲到某處（不是接手指速度的甩動）：書籍詳情捲到目錄與定位目前章、發現展開書源、分組列捲到選中項、漫畫上下一屏、書源除錯捲到底 |
| `readerPageTurnNormal` + `readerPageTurnCurve`（easeOutCubic） | 260ms | 閱讀器翻頁速度「標準」；「快」0.16、「慢」0.4 是讀者選項，留在 `reader_page_turn_speed.dart`；翻頁中途再點，下一幀開頭才從當下位置照同一條曲線翻向新目標，點下去那一幀照原本的翻頁繼續走、不停住 |
| `readerLocate` + `readerLocateCurve` | 260ms，同翻頁速度「標準」 | 閱讀器把某個字或選取範圍捲進可見區；自己一格，不跟 `scroll` 走 |

- 目錄捲軸停止捲動 1.5 秒後才淡出：是停多久，不是動畫時長，不在表上。

## 按下回饋

| 名字 | 數值 | 用在 |
|---|---|---|
| `pressDown` + `pressDownCurve`（easeOut） | 90ms | 玻璃按鈕按下縮小；放開的回彈用 `spring` + `springCurve` |
| `inkFade` | 200ms | 列按下的淡墨（`PressInk`）淡掉 |

## 例外

下面這些刻意照來源 App、不放進表（改它們要改各自的檔案）；守門測試的 `_exceptions` 列的是其中還直接寫著動畫值的檔案，清單上的檔案若已經沒有寫死的值，測試會要求刪掉那一項。

| 項目 | 原因 | 位置（`lib/` 下） |
|---|---|---|
| 七種換頁的時長與曲線 | 照來源 App（ADR 0020） | `shared/navigation/app_page_transition.dart`、`transition_poses.dart` |
| 拖曳返回送完與彈回 | 照 Telegram | `shared/navigation/back_swipe.dart` |
| 閱讀器翻頁的「快」「慢」 | 讀者選的翻頁速度 | `features/reader/features/settings/reader_page_turn_speed.dart` |
| 漫畫放大時左右甩動 400ms、縮放 200ms | 照 Mihon，跟著手指速度，曲線 `Curves.decelerate` | `features/comic_reader/comic_strip_view.dart` |
| 拖曳溢出文字放開後甩動 300ms | 同上 | `shared/widgets/text/drag_overflow_text.dart` |

漫畫自動捲動與選字拖到邊緣的自動捲動沒有固定時長，每幀依經過時間走，停穩後才放開延後回收的要求。
