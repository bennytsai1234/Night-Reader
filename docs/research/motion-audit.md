# 全 App 動畫曲線審查

2026-12-18。問題：動畫是不是因為曲線或接手的方式，看起來一格一格、忽快忽慢（「鋸齒」）？範圍從閱讀器擴到整個 App。

## 怎麼量

- **公式**：`tool/animation_survey/motion_curves.py` 照 Flutter 原始碼重現每一條曲線、彈簧與甩動，在 60、120Hz 的幀格上逐幀取值，換算成畫出的實體像素（照各處的取整方式），算每幀步幅、相鄰兩幀步幅的誤差、速度忽快忽慢的次數（減速曲線中途變快又變慢記一次）、動畫中途畫面不動的幀數。`--check` 拿 Dart 實際的曲線值比對（15 條、各 1001 點，最大差 0）；`--exact` 改用解到浮點精度的曲線，算修正後。
- **實機畫面的同一套時鐘**：`tool/animation_survey/motion_samples.dart` 在固定的測試時鐘下打開真的 App（393×852、dpr 3），對開書、選單、點擊翻頁、連點翻頁、拖動甩出、慢拖、自動捲動、目錄面板、返回書架，逐幀記兩組數字：程式裡未取整的值、畫出的實體像素位置。每段錄完就寫 JSON。
- 只用離線取樣與 widget 測試，不量真實時間（不跑 `test/frame_budget/`、不用模擬器與手機）。

```
python3 tool/animation_survey/motion_curves.py [--exact] [--check curves-dart.json]
MOTION_OUT=<輸出目錄> tool/flutter_test.sh tool/animation_survey/motion_samples.dart
```

判定分四類：**設計問題**（曲線或接手方式本身讓速度不連續）、**取整問題**（位置取整到實體像素後的階梯）、**幀數不足**（時長短、幀數少本來就看得出一格一格）、**刻意如此**（照來源 App 或使用者選定）。

## 結論

1. **曲線求值不準（設計問題，已修）**。Flutter 的 `Cubic` 對時間二分到誤差 0.001 就停，取到的點忽前忽後。整頁位移每一點最多偏 1–3 個實體像素，120Hz 時相鄰兩幀的步幅差到 8–12%，減速曲線中途變成「快、慢、快」。App 用到的 easeOutCubic、easeInOut、easeInCubic、easeInOutCubic、easeOut、fastOutSlowIn、legacyDecelerate／Accelerate、emphasized、emphasizedDecelerate、Telegram 的 (0.23, 1, 0.32, 1) 全部受影響。實機取樣的翻頁「慢」每幀步幅（邏輯像素）是 43.2、47.4、43.6、42.4、43.5、37.5、40.8、35.1…，修正後 45.1、44.8、44.1、43.1、41.8、40.2、38.4、36.4…；忽快忽慢 15 次降到 0 次。開書換頁從 −80、−90、−85、−74、−75 變成 −85、−84、−82、−78、−75。
2. **連點翻頁停一幀（設計問題，已修）**。第二下在點下去的當下換成新的捲動動畫，新動畫的計時器在兩幀之間啟動，第一幀的經過時間是 0，正文停住一幀，下一幀才衝出去。實機取樣（120Hz、翻頁「慢」）是 …13.5、11.7、**0**、49.2、54.0…；修正後是 …11.7、10.8、50.7、50.4…。
3. **連點翻頁第二下速度一幀內跳 4–5 倍（設計問題，交回決定）**。第二下從當下位置重新照 easeOutCubic 起步，easeOutCubic 起步就是最快，所以速度從 11 跳到 50（每幀邏輯像素）。這和第一下從靜止起步一樣是「一點就衝出去」，見「交回」。
4. **取整（取整問題，交回）**。正文捲動時畫出的位置取整到最近的實體像素（`RenderReaderPixelAlignment`），未取整的值是平順的，畫出來的步幅卻會跳：甩動時每幀在 ±1 實體像素間跳（例如 70、68、69、67）；自動捲動預設每幀 0.66 邏輯像素，在 dpr 2.625 的手機上是 1.73 實體像素，畫出 2、2、1、2… 的階梯，是最常被盯著看的動作。換頁「平移」「推進」的尾段每幀不到 1 實體像素，畫面停 1–2 幀再動一格（換頁的 `PixelTranslation` 取整是 #283 為了省字貼圖做的，`docs/research/pixel-snap-text.md`）。見「交回」。
5. **幀數不足（刻意如此）**：換頁「滑入」0.15 秒（照來源 App）、拖曳返回彈回 0.1 秒（照 Telegram）、玻璃按鈕按下 90ms（使用者選定）。60Hz 只有 6–9 幀，本來就看得出一格一格。
6. **框架行為，不改**：所有由點擊啟動的動畫，點下去後的第一幀都不動（Flutter 的計時器在兩幀之間啟動時，第一幀經過時間是 0）。這是起步晚一幀，不是中途跳動；App 每個動畫都一樣。

## 全 App 清單

120Hz、dpr 2.625。「改前／改後」是相鄰兩幀步幅的最大誤差／速度忽快忽慢的次數。

| 動畫 | 位置 | 毫秒 | 曲線 | 幀 | 改前 | 改後 | 判定 |
|---|---|---|---|---|---|---|---|
| 換頁「平移」開啟 | `lib/shared/navigation/transition_poses.dart:83` | 500 | telegram | 60 | 9.1%／8 | 0.0%／0 | 設計問題（曲線求值），已修；尾段次像素停格屬取整 |
| 換頁「平移」返回 | `lib/shared/navigation/transition_poses.dart:83` | 500 | telegram | 60 | 9.1%／8 | 0.0%／0 | 設計問題（曲線求值），已修；尾段次像素停格屬取整 |
| 換頁「上浮」 | `lib/shared/navigation/transition_poses.dart:80` | 280 | easeOutCubic | 34 | 5.1%／1 | 0.0%／0 | 設計問題（曲線求值），已修；尾段次像素停格屬取整 |
| 換頁「滑入」 | `lib/shared/navigation/transition_poses.dart:85` | 150 | decel15 | 18 | 0.0%／0 | 0.0%／0 | 幀數不足（照來源 App 0.15 秒），刻意 |
| 換頁「推進」開啟 | `lib/shared/navigation/transition_poses.dart:88` | 450 | emphasized | 54 | 6.7%／0 | 0.0%／0 | 設計問題（曲線求值），已修；尾段次像素停格屬取整 |
| 換頁「推進」返回 | `lib/shared/navigation/transition_poses.dart:88` | 450 | emphasizedDecelerate | 54 | 7.1%／5 | 0.0%／0 | 設計問題（曲線求值），已修；尾段次像素停格屬取整 |
| 換頁「覆蓋」開啟 | `lib/shared/navigation/transition_poses.dart:100` | 480 | fastOutSlowIn | 58 | 9.4%／7 | 0.0%／0 | 設計問題（曲線求值），已修 |
| 換頁「覆蓋」返回（縮小） | `lib/shared/navigation/transition_poses.dart:100` | 480 | legacyDecelerate | 58 | 10.0%／10 | 0.0%／0 | 設計問題（曲線求值），已修 |
| 換頁「縮放」 | `lib/shared/navigation/transition_poses.dart:112` | 300 | fastOutSlowIn | 36 | 3.9%／0 | 0.0%／0 | 設計問題（曲線求值），已修 |
| 換頁「展開」 | `lib/shared/navigation/transition_poses.dart:125` | 500 | telegram | 60 | 11.2%／8 | 0.0%／0 | 設計問題（曲線求值），已修 |
| 拖曳返回放開後送完（0.2 秒、接手指速度） | `lib/shared/navigation/back_swipe.dart:53` | 200 | hermite1 | 24 | 0.0%／0 | 0.0%／0 | 無問題（接手指速度） |
| 拖曳返回彈回（0.1 秒） | `lib/shared/navigation/back_swipe.dart:53` | 100 | hermite0 | 12 | 0.0%／0 | 0.0%／0 | 幀數不足（照 Telegram 0.1 秒），刻意 |
| 閱讀器點擊翻頁「快」 | `lib/features/reader/text_view/view/viewport_commands.dart:448` | 160 | easeOutCubic | 20 | 1.8%／0 | 0.0%／0 | 求值誤差小，已一起改用精準曲線 |
| 閱讀器點擊翻頁「標準」 | `lib/features/reader/text_view/view/viewport_commands.dart:448` | 260 | easeOutCubic | 32 | 4.4%／0 | 0.0%／0 | 設計問題（曲線求值），已修 |
| 閱讀器點擊翻頁「慢」（預設） | `lib/features/reader/text_view/view/viewport_commands.dart:448` | 400 | easeOutCubic | 48 | 8.5%／8 | 0.0%／0 | 設計問題（曲線求值），已修 |
| 閱讀器把字捲進畫面 | `lib/features/reader/text_view/view/viewport_commands.dart:581` | 260 | easeOutCubic | 32 | 4.4%／0 | 0.0%／0 | 設計問題（曲線求值），已修 |
| 閱讀選單滑入 | `lib/features/reader/features/menu/reader_menu_entrance.dart:53` | 320 | easeOutCubic | 39 | 4.8%／1 | 0.0%／0 | 設計問題（曲線求值），已修 |
| 閱讀選單收起 | `lib/features/reader/features/menu/reader_menu_entrance.dart:56` | 200 | easeInCubic | 24 | 4.2%／1 | 0.0%／0 | 設計問題（曲線求值），已修 |
| 底部面板滑上來 | `lib/shared/widgets/popups/popup_routes.dart:138` | 250 | legacyDecelerate | 30 | 3.0%／0 | 0.0%／0 | 設計問題（曲線求值），已修 |
| 底部面板收下去 | `lib/shared/widgets/popups/popup_routes.dart:139` | 200 | legacyDecelerate | 24 | 4.1%／0 | 0.0%／0 | 設計問題（曲線求值），已修 |
| 玻璃彈出選單展開 | `lib/shared/widgets/glass/glass_menu.dart:337` | 200 | easeOutCubic | 24 | 3.3%／0 | 0.0%／0 | 設計問題（曲線求值），已修 |
| 玻璃彈出選單收起 | `lib/shared/widgets/glass/glass_menu.dart:338` | 200 | easeInCubic | 24 | 4.2%／1 | 0.0%／0 | 設計問題（曲線求值），已修 |
| 程式捲到某處（書籍詳情到目錄等） | `lib/shared/theme/app_tokens.dart:431` | 400 | easeOutCubic | 48 | 8.5%／8 | 0.0%／0 | 設計問題（曲線求值），已修 |
| 分頁選取指示、書卡移位（彈簧曲線） | `lib/shared/theme/app_tokens.dart:334` | 400 | appSpring | 48 | 0.0%／0 | 0.0%／0 | 無問題 |
| 玻璃按鈕按下縮小 | `lib/shared/widgets/glass/glass.dart:380` | 90 | easeOut | 11 | 0.4%／0 | 0.0%／0 | 幀數不足（使用者選定 90ms），刻意 |
| 玻璃按鈕放開回彈 | `lib/shared/widgets/glass/glass.dart:390` | 400 | appSpring | 48 | 0.0%／0 | 0.0%／0 | 無問題 |
| 深淺切換的圓暈開（半徑） | `lib/shared/theme/theme_reveal_scope.dart:84` | 450 | easeInOutCubic | 54 | 8.5%／2 | 0.0%／0 | 設計問題（曲線求值），已修 |
| 淡入淡出（內容、紙蓋上） | `lib/shared/theme/app_tokens.dart:330` | 250 | easeInOut | 30 | 3.3%／0 | 0.0%／0 | 設計問題（曲線求值），已修 |
| 骨架換場每個位置的淡換（420ms） | `lib/shared/widgets/skeleton/skeleton_reveal.dart:43` | 420 | easeInOut | 51 | 9.1%／9 | 0.0%／0 | 設計問題（曲線求值），已修 |
| 漫畫放大時左右甩動 | `lib/features/comic_reader/comic_strip_view.dart:742` | 400 | decelerate | 48 | 0.0%／0 | 0.0%／0 | 無問題 |
| 拖曳溢出文字放開後 | `lib/shared/widgets/text/drag_overflow_text.dart:415` | 300 | decelerate | 36 | 0.0%／0 | 0.0%／0 | 無問題 |

清單的涵蓋方式：`AppMotion` 每一組「時長 + 曲線」、七種換頁與拖曳返回、照來源 App 的甩動各列一列。共用同一組的其他用處，步幅只差一個比例（移動距離），判定相同：選字選單展開（140ms，`menuCurve`）同「玻璃彈出選單展開」；書架網格與列表互換、書卡移位的淡入（`fadeCurve` 加 `Interval`）同「淡入淡出」；骨架呼吸與開 App 的骨架呼吸（`fadeCurve` 往返）同「淡入淡出」；漫畫放大時縮放 200ms（`Curves.decelerate`，多項式，沒有求值誤差）同「漫畫放大時左右甩動」。

60Hz 的判定和 120Hz 相同，只是程度輕：每幀步幅大一倍，求值誤差佔步幅的比例小一半（最多 4.4%），速度忽快忽慢在 60Hz 幾乎都是 0 次；連點翻頁停一幀在 60Hz 一樣會發生（改前實機取樣 26.4、**0**、104.5；改後 26.5、22.5、101.1）。

實機取樣只錄了閱讀器裡的動作與預設的換頁「平移」；其他六種換頁、底部面板、玻璃選單、深淺切換、骨架換場只用公式分析（公式與實際曲線值已比對一致）。

不在表上、照物理模擬走的動畫，用實機取樣判斷：

- **正文拖動後甩出**（Android 的 `ClampingScrollSimulation`）：甩出從放手的速度接著走（拖動每幀 25、甩出第一幀 24.86），一路平順減速到 0。取樣裡放手事件單獨落在一幀、那一幀沒有移動，正文停一幀；手機上最後一次移動和放手通常在同一幀送到，少見，記錄不修。
- **慢拖放手**：低於甩動門檻時直接減速停下，平順。
- **目錄面板**（臨界阻尼彈簧，`AnimationController.fling`）：從靜止起步加速再減速，約 0.3 秒，平順。開啟前停 `stillGap` 是預留停頓（ADR 0037）。
- **自動捲動**：每幀依經過時間走，未取整的值每幀相同；畫出的階梯見結論第 4 條。
- **返回書架**：取樣裡點返回後約 9 幀才開始動，是等資料庫回應（另一個 isolate，測試裡是真實時間），離線取樣不判斷。

## 修了什麼

### 曲線本身

共用曲線解到浮點精度：`lib/shared/theme/app_tokens.dart` 新增 `AppCubic`、`AppThreePointCubic`（對時間固定二分 52 次，解到浮點精度；步數固定，輸入越大結果一定不會變小）與 `AppCurves`（和 Flutter 同名曲線同一條）。`AppMotion` 每一條三次貝茲曲線、`transition_poses.dart` 七種換頁的曲線都改從這裡取。守門測試把 `AppCurves.`、`AppCubic(` 也算成寫死的值，畫面程式仍只能引用 `AppMotion`。測試：`test/shared/theme/app_curve_precision_test.dart`（改前 15 項全紅，最大差 0.0017；改後全過）。

### 連點翻頁

連點翻頁不停一幀：`ReaderScrollPosition.animatePageTo`（`lib/features/reader/text_view/view/reader_scroll_controller.dart`）在翻頁進行中改目標時，不在點下去的當下換，留到下一幀開頭、原本的翻頁走完這一幀才換；新動畫的計時器從那一幀起算，下一幀就有經過時間。換之前又點的只留最後一個目標；這一幀之前手指拖動接手或程式跳到別處，就不再捲。測試在 `reader_text_view_interaction_test.dart`：「a second page tap keeps the text moving through the tap」（改前：第二下之後第 1 幀走 0；改後通過）；「a second page tap on the last frames of a turn still counts」（第二下落在翻頁最後幾幀、剛好停下那一幀與之後一幀，都翻滿兩頁）；「a jump before the next frame drops a chained page turn」（點第二下後、下一幀前程式跳到第一下的目標，不再續翻）。連點的翻頁因此晚一幀走完。

## 交回

- **連點翻頁的速度銜接（待使用者決定）**。可以讓第二下從正文當下的速度接著走（起點斜率等於當下速度、終點停住的三次曲線，拖曳返回放開後已經這樣做），速度就不會一幀內跳 4–5 倍。代價是第二下點得晚時起步慢：翻頁「慢」0.4 秒、第一下走到 75% 時點第二下，點完 100ms 只走 0.19 頁，現在是 0.59 頁；走到 50% 時是 0.28 頁比 0.65 頁。這改了連點的手感，沒有做。
- **甩出放手那一幀**：放手事件單獨落在一幀時停一幀，根源是放手時才建甩出動畫、計時器同樣在兩幀之間啟動。要修得在 `reader_scroll_view.dart` 的捲動物理裡處理（本分支不動），手機上少見，建議先不修。
- **正文捲動取整（取整問題）**。根源：`reader_scroll_view.dart` 的 `RenderReaderPixelAlignment` 在繪製時把捲動位置取整到最近的實體像素，每幀移動量不是整數實體像素時就畫成階梯。可選做法：
  - 自動捲動的每幀前進量取整數實體像素（依螢幕更新率換算，例如 120Hz、dpr 2.625 的預設速度改成每幀 2 實體像素），步幅完全一致，代價是速度檔位和現在差一成多（`reader_auto_page_controller.dart`）。
  - 捲動中不取整、停下才對齊：直向平移不會多建字貼圖（`docs/research/pixel-snap-text.md`），但字在動的時候落在次像素上，邊緣可能略糊；要在手機上看過才知道。
  - 維持現狀。
  這兩處都會改變捲動的外觀，沒有做；`reader_scroll_view.dart` 也不在本分支能改的範圍。
- **看過程式、沒有重現的兩處**：
  - 自動捲動在上一步還在等正文時（`_stepping`），這幾幀只更新時鐘、不補走等待的距離，正文會停住；兩幀間隔超過 0.08 秒時只走 0.08 秒的距離（`maxFrameSeconds`）。兩者都是刻意的（不讓正文一口氣跳一段），離線取樣裡沒有等正文的情況，每幀步幅一致。
  - 拖曳返回放手後的收尾、目錄面板放手後的彈簧，和正文甩出一樣在放手時才建動畫；放手事件單獨落在一幀時，那一幀停住。取樣只在正文甩出時重現。

## `jump_exempt.json`

唯一一項 `sources02`（書源列表第一次打開的收尾跳變）仍成立：沒有存過上次的列時，骨架照一般書源列的預覽畫（`source_list_skeleton.dart`），讀到後換成真的列；第二次打開照上次的列畫，不跳。

## `rhythm.md` 對照

數字與曲線都和 `AppMotion` 一致。過時的說法已改：

- `skeletonPulse`、`readerVeilRest` 寫成「閱讀器紙上」，實際只有漫畫閱讀器的紙會呼吸（文字閱讀器的紙不呼吸，ADR 0097）。
- `stillGap` 的用途寫了「閱讀器掀紙前」，文字閱讀器掀紙前停的是 `readerOpening.framesBeforeReveal` 幀，漫畫閱讀器才是 `stillGap`。
- `sidePanelSettle` 是控制器的基準時間，面板開合實際由彈簧決定，約 0.3 秒。

沒有改、只記錄：`springCurve` 寫「帶輕微回彈」，實際超過終點 0.22%（移動 100 邏輯像素時多 0.2 像素），看不出回彈。這是使用者選的節奏（ADR 0095），不動。

## 沒有涵蓋

- Flutter 元件內建、App 沒有傳入曲線的動畫（例如開關、水波紋）仍用 Flutter 的 `Cubic`。
- 改用精準曲線後每次求值固定二分 52 次（Flutter 的 `Cubic` 約 10 次），沒有量工作量（不跑量真實時間的工具）。
- 手機上的實際觀感沒有驗；測試裡斷言動畫中途確切位置的測試，只跑了受影響的那幾份，其餘交給 CI。
