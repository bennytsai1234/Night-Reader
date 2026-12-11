# 探勘報告：集中設定值 vs 寫死值（唯讀）

分支 `benny/centralized-style-audit`。只讀，未改檔、未跑測試或建置。方法：讀 `lib/shared/theme/` 全部檔、`docs/design/appearance.md`、`docs/design/components.md`、`DESIGN.md`、`CODING_STANDARDS.md`；用 rg 掃 `lib/shared/widgets` 與 `lib/features` 的視覺屬性字面量，去重後 737 行，排除骨架繪製 39、封面插畫 43、閱讀器非視覺 37，剩 618 行列在附錄 B。

## 摘要（事實，標「推測」者除外）

1. **集中值**：字階 19 個（`AppTextStyles`）、間距 7 階、圓角 6 階、分層常數 6 個、風格 6 組×淺深、強調色 12 色、玻璃強度 4 檔、分頁列 4 種樣子。
2. **字階 token 有 5 個完全沒用**：`display`、`title4Xl`、`title3Xl`、`title2Xl`、`bodyLg`（lib 與 test 皆 0 處）。
3. **字級集中但字重與行高沒集中**：`fontSize` 字面量只剩 3 處；`fontWeight` 字面量 47 處（w600 佔 38）；行高覆寫 86 處，`height: 1.3` 佔 50 處、分布 28 個檔案。
4. **圖示大小沒有 token**：`size:` 字面量約 63 處，以 22、20、18、16 為主。
5. **陰影與透明度沒有 token**：BoxShadow 8 處、blur 值 6 種；`alpha:` 字面量約 59 行，值從 0.06 到 0.96 十餘種。
6. **直接取色繞過配色**：`Colors.*` 直接用 37 處、`AppPalette.*` 直接用 39 處（features 與 widgets）。
7. **字級 15 號的舊別名仍大量在用**：`labelSm`（12 號，行高 1.2）用在 17 個檔案、19 處，規格寫 11、13、15；`labelXs`（11 號）17 處。
8. **規格與程式不符**：`appearance.md` 寫「UI 字距微緊」，程式的字階與共用元件沒有任何 `letterSpacing`。
9. **按壓縮放不一**：`PressScale` 預設 0.92（`glass.dart:350`），另有 8 處覆寫，值為 0.9、0.95、0.96、0.97（`search_app_bar.dart:228`、`glass.dart:712,865` 等）。
10. **觸控範圍不一**：數值步進列用 Flutter 的 `kMinInteractiveDimension`（48，本機 Flutter SDK 核對為 48.0，`number_stepper_row.dart:425`），其餘元件是 44，規格寫 44。
11. **標註色三處各自寫死**：`core/models/reading/highlight.dart` 的 `HighlightColor`（名稱「黃」）、`highlight_marks.dart:30-34`（紫色只在這裡）、`reader/features/settings/reader_highlight_style.dart:9-13`（名稱「琥珀」，灰色只在這裡）；四個色值重複，另有 `reader_text_view.dart:75` 預設色。
12. **把手尺寸兩套**：同一個 `app_bottom_sheet.dart` 內，`:105-106` 為 36×5，`:303` 預設 32×4（`dragHandleSize` 未設時）；另外 `reader_menu_sheet.dart:122-123`、`change_cover_sheet.dart:131-132` 各重複手寫 36×5。
13. **圓角與間距有非 token 值**：圓角 12（`comic_chapter_transition.dart:234`）、5（`book_kind_mark.dart:54`）、5.5（`explore_skeletons.dart:100`）；間距 8（`legado_explore_kind_flow.dart:23-24`）、2（SizedBox 約 17 處）、16、24、32 等。
14. **檔案集中度**：`default_book_cover.dart`（43，插畫配色）、`source_item_tile.dart`（26）、`glass.dart`（25）、`bookshelf_book_tiles.dart`（20）、`appearance_settings_page.dart`（18）。
15. **主題檔內的寫死值**：`custom_app_theme.dart:150-151` AppBar 標題寫死 18、w600（與 `titleSm` 同值但不同來源）；`:160` 卡片陰影色 `0x0A241C10` 寫死。
16. **與規格一致（已核對）**：頁首標題 18／w600、卡片圓角 14、列首圖示 29／7、開關 40×24、提示框寬 320、選單 250／列高 44、面板圓鈕 32、分頁列 52／64、封面圓角 4、遮罩 18%／40%、彈出選單遮罩 12%／27%、貼邊陰影 blur 3、12%／50%、層次 12／15／6／27。
17. **拿不準（推測）**：`app_bottom_sheet.dart:284-286` 在把手路徑用 Flutter 的 48 當頂部內距，與 `AppGlass.sheetHeaderHeight`（60）是否對應同一列，未核；附錄 B 的元件名稱依檔名與該行屬性推得，逐行讀過前後文的只有附錄 A 提到的共用元件。
18. **小問題**：`app_chrome.dart:283` 的註解（列首顏料色）錯放在 `GlassStrength` 上，實際屬於 `AppTint`（`:330`）。

重跑掃描的原始清單：`C:/Users/045650/AppData/Local/Temp/claude/b714d7b37ff9cf41/0f26868d-ed21-4e66-8fd9-be8ad1006a80/scratchpad/uniq_all.txt`

---

## 附錄 A：集中值全表

**A1 原色 `AppPalette`**（`app_tokens.dart:6-39`）
- 點色：cinnabar `7E2E2A`、cinnabarDark `D67B6E`、tea `8A6F3A`、teaDark `C7A867`、azurite `4B6E8C`、azuriteDark `8FB0C9`、rust `B0463A`、rustDark `D98B7E`、moss `5F7355`、mossDark `9DB38F`、gold `B6914A`、aubergine `6B5570`
- paper：50 `FFFBF2`、100 `FAF5E9`、200 `F4EFE3`、300 `ECE5D4`、400 `DCD2BD`
- ink：50 `F4EDD7`、100 `C8C0AC`、200 `8A8473`、300 `5F5A4D`、400 `3D392F`、500 `2A271E`、600 `1A1612`、700 `100D0A`、900 `060403`

**A2 間距、圓角、分組、玻璃幾何**
- `AppSpacing`（`app_tokens.dart:43-52`）：xs 4、sm 6、md 10、lg 14、xl 20、xxl 28、xxxl 40
- `AppRadius`（`:97-119`）：xs 4、sm 6、md 10、lg 14、xl 20、pill 999；頂部圓角 topSheetLg 14、topSheetXl 20
- `AppDisabled.opacity`（`:58-61`）：0.4
- `AppGrouped`（`:122-152`）：margin 16、rowPadding 16、rowMinHeight 44、rowTallMinHeight 60、sectionGap 14（=headerGap）、radius 14、iconTile 29、iconTileRadius 7、iconGap 14、separatorIndentWithIcon 59（=16+29+14）
- `AppGlass`（`:156-219`）：tabInnerInset 4、tabBarGap 8、toolbarHeight 44、tabBarBottomGap 8、buttonSize 44、headerGap 14、headerToolbarHeight 58、headerFadeHeight 14、tabBarFadeHeight 14、sheetHeaderHeight 60（=32+14×2）、hairline 0.5、shadowReach 50、menuWidth 250、menuRowHeight 44
- `AppGlass.statusBarSlack`：執行期設定，預設 0；`statusBarSlackOf(h)` = max(0, h/2−5)；`headerBottomOf(s)` = s − slack + 58 + 14

**A3 字階 `AppTextStyles`**（`app_text_styles.dart:19-88`；字重未指定者為 400；無 `letterSpacing`）
- display 88／行高 1.15／w700；title4Xl 64／1.15／w700；title3Xl 44／1.2／w700；title2Xl 32／1.25／w700
- titleXl 24／1.3／w600；titleLg 20／1.3／w600；titleMd 17／1.35／w600
- bodyLg 20／1.5；bodyMd 17／1.5；bodyBase 15／1.5；bodySm 13／1.45；bodyXs 11／1.45
- uiMd 15／1.3／w500；uiSm 13／1.3／w500；uiXs 11／1.3／w500
- labelXs 11／1.2（舊別名）；labelSm 12／1.2（舊別名）；micro 10／1.2；titleSm 18／1.3／w700（bold）

**A4 分層 `AppLayers`**（`app_layers.dart:11-33`）
- 頁面到卡片：淺 12、深 15；深色玻璃再亮 6；深色閱讀選單比紙亮 27；淺色閱讀選單比紙暗 12（取 cardGapLight）
- 對比字色最小差 45；淺色頁面彩度倍數 1.6
- 貼邊陰影（`contactShadow`）：blur 3、offset (0,1)、α 淺 0.12／深 0.5

**A5 六個風格 `AppStyle` 配色**（`app_style.dart:20-236`，每行一個風格的淺或深）
- 素色·淺：底 DDDDDD｜面 FFFFFF｜列 FFFFFF｜字 111111｜次字 6B6B6B｜框 DADADA｜主 333333｜副 8E8E93｜紙 FFFFFF｜選單 DDDDDD｜紙字 1A1A1A｜紙資訊 636363｜高亮 FFC857
- 素色·深：底 000000｜面 262626｜列 323232｜字 EDEDED｜次字 999999｜框 363636｜主 D6D6D6｜副 8E8E93｜紙 000000｜選單 404040｜紙字 C4C4C4｜紙資訊 808080｜高亮 FFC857
- 紙墨·淺：底 DFD9CB｜面 FFFBF2｜列 FFFBF2｜字 100D0A｜次字 5F5A4D｜框 DCD2BD｜主 7E2E2A｜副 B6914A｜紙 FAF5E9｜選單 D8D3C8｜紙字 2A241C｜紙資訊 6D675E｜高亮 FFC857
- 紙墨·深：底 1A1612｜面 3A352F｜列 47433B｜字 F4EDD7｜次字 A19A87｜框 464239｜主 D67B6E｜副 B6914A｜紙 14110D｜選單 504B42｜紙字 CFC6B2｜紙資訊 938C7D｜高亮 FFC857
- 茶褐·淺：底 D8CCB1｜面 F6EEDD｜列 F6EEDD｜字 2C2014｜次字 6B5840｜框 D2C2A2｜主 7E5124｜副 B6914A｜紙 F0E4CA｜選單 CFC2AB｜紙字 33241A｜紙資訊 6A5945｜高亮 F5A742
- 茶褐·深：底 1B140D｜面 3B3329｜列 494135｜字 EDDFC5｜次字 AE9D7F｜框 474034｜主 D9A66B｜副 C7A867｜紙 18120B｜選單 574C3A｜紙字 CDB892｜紙資訊 938367｜高亮 F5A742
- 牛皮·淺：底 D7C59B｜面 F4E7CC｜列 F4E7CC｜字 2E2416｜次字 6F5D40｜框 DDD0B7｜主 86561C｜副 B6914A｜紙 DDC090｜選單 B8A077｜紙字 3E3422｜紙資訊 55462D｜高亮 F5A742
- 牛皮·深：底 1A140B｜面 3B3426｜列 494232｜字 EEDDBA｜次字 AE9C78｜框 4B4434｜主 DDA55C｜副 C7A867｜紙 19130A｜選單 594D37｜紙字 D6BF91｜紙資訊 958262｜高亮 F5A742
- 竹青·淺：底 D3D8CA｜面 F6F9F0｜列 F6F9F0｜字 1C2619｜次字 5A6854｜框 C9D4BC｜主 4A6B45｜副 A0844A｜紙 E4ECD6｜選單 C1CAB6｜紙字 202D21｜紙資訊 56664F｜高亮 E8C547
- 竹青·深：底 101713｜面 2F3730｜列 3C443D｜字 DCE8D6｜次字 94A48E｜框 404741｜主 8FB58A｜副 C7A867｜紙 0F1D19｜選單 475A50｜紙字 B9D7C2｜紙資訊 839B8C｜高亮 E8C547
- 豆綠·淺：底 C3D7C6｜面 EAF7EC｜列 EAF7EC｜字 112016｜次字 4E6354｜框 D3E0D6｜主 2F7445｜副 B6914A｜紙 C0EDC6｜選單 A4C9A9｜紙字 0B0B0B｜紙資訊 4A5A4C｜高亮 FFC857
- 豆綠·深：底 000000｜面 252625｜列 323332｜字 E6EDE7｜次字 929C94｜框 343534｜主 8CC79A｜副 C7A867｜紙 000000｜選單 404040｜紙字 ADADAD｜紙資訊 7A7A7A｜高亮 FFC857

**A6 強調色 `AppAccent`**（`app_style.dart:270-302`，淺／深；預設茶金）
- 朱紅 A8322B／E8806F；胭脂 B4446C／F08FB0；琥珀 B5530F／F59A4A；茶金 8F6A1E／D9B061（預設）；黃 8A6D00／E8C547；竹綠 3F7A34／8CC47E；青綠 12796F／5CC6B8；天藍 1F78B4／7CC3F0；石青 2F5F99／8AB4E8；藕荷 7446B8／BFA0F0；灰 666666／A6A6A6；墨 222222／E6E6E6

**A7 玻璃、分頁列、對比、列首色塊**
- `GlassStrength`（`app_chrome.dart:286-328`）：實色 blur 0、不透明 1／1（預設）；霧面 blur 12、0.84／0.82；通透 blur 20、0.68／0.62；玻璃 blur 28、0.5／0.44；測試用未指定＝霧面
- `TabBarLook`（`tab_bar_look.dart:12-59`）：撐滿 分頁 44、搜尋 52（列高 52）；置中 分頁 44、搜尋 52、單格寬 72（列高 52）；置中加大搜尋 分頁 44、搜尋 64（列高 64）；撐滿加高（預設）分頁 56、搜尋 64（列高 64）；分頁圖示 24（分頁 ≥56）否則 22；搜尋圖示 26（搜尋 ≥64）否則 24
- `AppContrast`（`app_style.dart:307-322`）：低 0.75、標準 1（預設）、高 1.25、更高 1.5
- `AppTint`（`app_chrome.dart:330-342`）：cinnabar `7E2E2A`、azurite `4B6E8C`、moss `5F7355`、tea `8A6F3A`、gold `9A7A3C`、aubergine `6B5570`、rust `B0463A`、ink `5F5A4D`

**A8 `AppChrome.derive` 的衍生值**（`app_chrome.dart:80-143`，淺／深）
- 遮罩 barrier：淺 字色 α.18、深 `66000000`（40%）
- 彈出選單遮罩 menuBarrier：淺 字色 α.12、深 `45000000`（27%）
- 分隔線 separator：淺 α.75、深 α.9
- 按下高亮 pressedHighlight：淺 α.06、深 α.08
- 玻璃陰影 glassShadow：淺 字色 α.1、深 `59000000`（約 35%）
- 選取膠囊 selectionLens：主色 α.12（淺）／α.18（深）疊在面 α.6 上
- 提示訊息 toast：淺 底＝字色、字＝底色、動作＝inversePrimary；深 底＝字色 α.1 疊在面上、字＝字色、動作＝主色往字色混 0.3
- 玻璃色 glassTint：列底色 α＝`glassStrength.opacity`；彈出層 popupTint：有模糊時用 opacity，實色為 1

**A9 `buildAppTheme` 的 ColorScheme 覆寫**（`custom_app_theme.dart:38-76`）
- primaryContainer＝主色 α.14（淺）／.24（深）疊面上；secondaryContainer α.13／.22；outlineVariant＝框 α.72
- error＝rust（淺）／rustDark（深）；onError＝paper50／ink700

**A10 共用元件尺寸常數**（逐元件，檔案:行）
- 導航頁首 `GlassNavHeader`（`glass.dart:979-1100`）：標題 NavHeaderTitle＝titleSm 18、w600（`:1261-1262`）；返回鈕圖示 20（`:1079`）；preferredSize＝工具列 58＋附加列＋淡出 14−slack
- 圓鈕 `GlassIconButton`（`:467-561`）：預設 44，圖示預設 22（`:516`）；面板內 `PanelButtons` 看得到 32、圖示 18（`:451-452`），觸控 44（`:660-664`）
- 文字鈕 `GlassTextButton`（`:564-639`）：高 44；左右內距 14（`:618`）；面板內 minHeight 32（`:609`）
- 純文字鈕 `PlainTextAction`（`:675-728`）：字 bodyBase 15、行高 1.2（`:702-704`）；small 字 uiSm 13、minHeight 28（`:716`）；大 minHeight 44；左右內距 4（`:720`）；按壓 0.95（`:712`）
- 膠囊 `GlassCapsule`（`:733-`）：高 34（`:750`）；上下內距 6（`:753`）；左右 12（`:818`）；前導圖示 15（`:826`）；尾圖示 16（`:852`）；字重 w500（`:846`）
- 按壓縮放 `PressScale`：預設 0.92（`:350`）
- 玻璃陰影 `GlassSurface`（`:91-146`）：漫射 blur 24、offset (0,6)（`:142-143`）；貼邊陰影見 A4
- 分段 `GlassSegmented`（`glass_segmented.dart`）：軌道高 36（`:39`）；thumb 內縮 2（`:105`）；圖示 16（`:353`）
- 選單 `showGlassMenu`（`glass_menu.dart`）：寬 250、列高 44（AppGlass）；背景模糊 sigma 8（`:370-371`）；陰影 blur 30、offset (0,10)（`:409-410`）；色點欄寬 26（`:548`）；圖示 18（`:552`）、20（`:594`）；字行高 1.25（`:568,580`）
- 搜尋框 `SearchField`（`lists/search_field.dart:27`）：高 36；字 15、行高 1.25（`:64-65`）；放大鏡 19（`:79`）；清除 17（`:107`）
- 分組列 `GroupedRow`（`lists/grouped_row.dart`）：主字與副字行高 1.3（`:113-117`）；副標間距 2（`:119`）；箭頭 22（`:120`）；列首圖示 18（`:365`）；勾號 22（`:524`）
- 開關 `GroupedSwitch`（`:377-380`）：軌道 40×24、滑塊 20、內縮 2；關閉軌道 α.3 淺／.4 深（`:399`）
- 選取圈 `SelectionCircle`（`lists/selection_circle.dart:14`）：22；框 1.5（`:68,78`）；勾號 16（`:84`）
- 滑動動作 `SwipeActions`（`lists/swipe_actions.dart:44-50`）：動作寬 74；甩動門檻 300 px/s；整滑比例 0.6；圖示 22（`:534`）
- 數值步進 `NumberStepperRow`（`lists/number_stepper_row.dart:422-433`）：控件高 36；數值最小寬 64；觸控＝`kMinInteractiveDimension`＝48（`:425`）；數值內距 md 10；數值外距 sm 6
- 底部面板 `AppBottomSheet`（`popups/app_bottom_sheet.dart`）：最大高 0.9（`:45`）；把手 36×5（`:48-49`）；頁首內縮 16−(44−32)/2＝10（`:53-54`）
- 提示框 `showAppAlert`（`popups/app_dialogs.dart:364`）：寬 320
- 封面 `BookCoverWidget`：預設圓角 `AppRadius.xs`（4）（`:187`）；陰影見附錄 B
- 角標 `BookKindMark`（`book/book_kind_mark.dart`）：位置 3、內距 3、底 α.55、圓角 5、圖示 13
- 快速捲軸 `ChapterScrollbar`（`book/chapter_scrollbar.dart:48-54`）：最少 4 個畫面；隱藏延遲 1.5 秒；拇指 44×6；觸控寬 32；章名泡泡最寬 min(260, 0.7×寬)
- 鎖章圖示 `LockedChapterIcon`（`book/locked_chapter_icon.dart:13`）：18
- 目錄分卷 `TocVolumeRow`（`book/toc_volume_row.dart:9`）：章縮排 15
- 狀態視圖 `AppStateView`（`app_state_view.dart`）：圖示 40；最寬 360；說明行高 1.45
- 清單頁預載畫面數 `GroupedListView`（`lists/grouped_list.dart:566`）：3（推測用途：預載）
- 頁首下淡出距離 `HeaderScrollFade`（`glass/header_scroll_fade.dart:18`）：24
- 清單 `GroupedListView` 的組距：`AppGrouped.sectionGap`（14）
- 面板 `PanelButtons`／`GlassIconButton` 同 A10 上方

**A11 `custom_app_theme.dart` 的 Material 覆寫**（`buildAppTheme`，`:13-189`）
- snackBarTheme：浮動、elevation 0、圓角 lg、insetPadding (16, 6, 16, 10)，字 uiMd 加 w400
- appBarTheme：置中、elevation 0、titleTextStyle 寫死 fontSize 18、w600（`:149-153`）
- cardTheme：elevation 淺 1／深 0；圓角 lg；陰影色淺 `0A241C10`（`:160`）
- bottomSheetTheme：頂部圓角 xl（20）
- dividerTheme：粗 1、space 1
- outlinedButtonTheme：框線用主色
- inputDecorationTheme：填色、圓角 md、無框
- textTheme 對映：titleLarge→titleLg 20、titleMedium→titleMd 17、titleSmall→uiMd 15、bodyLarge→bodyMd 17、bodyMedium→bodyBase 15、bodySmall→bodySm 13、labelLarge→uiSm 13、labelMedium→labelSm 12、labelSmall→labelXs 11
- 水波：NoSplash；highlightColor＝pressedHighlight；hoverColor 透明；換頁轉場 `AppPageTransitionsBuilder`
- 本檔沒有覆寫 Switch、Slider、Checkbox、Dialog、PopupMenu 等（事實）

**A12 未列範圍**：`AppMotion` 動畫時長與曲線（`app_tokens.dart:242-459`）、`AppHaptics`（無數值）、閱讀器排版常數（`reader/layout/reader_layout_constants.dart`，例：`kReaderInfoFontSize`＝11，`:16`）。

---

## 附錄 B：寫死值全表（一行一筆，依檔案路徑排列，路徑相對於 `lib/`）

格式：檔案:行 ｜ 值 ｜ 元件（推測者標「推測」）。

**shared/widgets（非骨架、非封面）**

- shared/widgets/app_lock_scope.dart:122 ｜ size 40 ｜ 鎖定畫面圖示（推測）
- shared/widgets/app_state_view.dart:50 ｜ xxl×2＝56（衍生）｜ 狀態視圖垂直內距
- shared/widgets/app_state_view.dart:63 ｜ maxWidth 360 ｜ 狀態視圖最寬
- shared/widgets/app_state_view.dart:70 ｜ Icon 40 ｜ 狀態視圖圖示
- shared/widgets/app_state_view.dart:76 ｜ w600 ｜ 狀態視圖標題字重（推測）
- shared/widgets/app_state_view.dart:87 ｜ height 1.45 ｜ 狀態視圖說明行高
- shared/widgets/book/book_cover_widget.dart:208 ｜ 黑 α.45（暗）｜ 封面陰影色
- shared/widgets/book/book_cover_widget.dart:209 ｜ 0x1A241C10（亮）｜ 封面陰影色
- shared/widgets/book/book_cover_widget.dart:210 ｜ blur 5 ｜ 封面陰影
- shared/widgets/book/book_cover_widget.dart:211 ｜ offset (1,2) ｜ 封面陰影位移
- shared/widgets/book/book_cover_widget.dart:215 ｜ 黑 α.25（暗）｜ 封面第二層陰影色
- shared/widgets/book/book_cover_widget.dart:216 ｜ 0x0D000000（亮）｜ 封面第二層陰影色
- shared/widgets/book/book_cover_widget.dart:217 ｜ blur 2 ｜ 封面第二層陰影
- shared/widgets/book/book_cover_widget.dart:218 ｜ offset (0,1) ｜ 封面第二層陰影位移
- shared/widgets/book/book_kind_mark.dart:38 ｜ left 3、bottom 3 ｜ 角標位置
- shared/widgets/book/book_kind_mark.dart:51 ｜ padding 3 ｜ 角標內距
- shared/widgets/book/book_kind_mark.dart:53 ｜ 黑 α.55 ｜ 角標底色
- shared/widgets/book/book_kind_mark.dart:54 ｜ radius 5 ｜ 角標圓角
- shared/widgets/book/book_kind_mark.dart:56 ｜ Icon 13 ｜ 角標圖示
- shared/widgets/book/chapter_scrollbar.dart:232 ｜ (拇指高−44)/2（衍生）｜ 捲軸拇指位置
- shared/widgets/book/chapter_scrollbar.dart:236 ｜ maxWidth min(260, 0.7×寬) ｜ 章名泡泡最寬
- shared/widgets/book/chapter_scrollbar.dart:308 ｜ 拇指寬 6（拖曳 +2）｜ 捲軸拇指寬
- shared/widgets/book/chapter_scrollbar.dart:313 ｜ α.5 ｜ 捲軸拇指色
- shared/widgets/book/locked_chapter_icon.dart:28 ｜ α.6 ｜ 鎖章圖示色
- shared/widgets/book/toc_volume_row.dart:60 ｜ height 1.3 ｜ 卷名行高
- shared/widgets/book/toc_volume_row.dart:62 ｜ w600 ｜ 卷名字重
- shared/widgets/book/toc_volume_row.dart:73 ｜ Icon 22 ｜ 卷箭頭
- shared/widgets/glass/floating_tab_bar.dart:171 ｜ (列高−分頁列高)/2（衍生）｜ 分頁列位置
- shared/widgets/glass/floating_tab_bar.dart:530 ｜ SizedBox h2 ｜ 分頁項間距（推測）
- shared/widgets/glass/floating_tab_bar.dart:536 ｜ w600 ｜ 分頁字重（推測）
- shared/widgets/glass/glass.dart:142 ｜ blur 24 ｜ 玻璃漫射陰影
- shared/widgets/glass/glass.dart:143 ｜ offset (0,6) ｜ 玻璃漫射陰影位移
- shared/widgets/glass/glass.dart:452 ｜ Icon 18 ｜ 面板圓鈕圖示（同 A10）
- shared/widgets/glass/glass.dart:516 ｜ Icon 22（預設）｜ 圓鈕圖示預設值
- shared/widgets/glass/glass.dart:537 ｜ w600 ｜ 圓鈕文字字重
- shared/widgets/glass/glass.dart:704 ｜ height 1.2 ｜ 純文字鈕行高
- shared/widgets/glass/glass.dart:712 ｜ scale 0.95 ｜ 純文字鈕按壓縮放
- shared/widgets/glass/glass.dart:716 ｜ minHeight 28（小）／44 ｜ 純文字鈕高
- shared/widgets/glass/glass.dart:753 ｜ xs+2＝6（衍生）｜ 膠囊上下內距
- shared/widgets/glass/glass.dart:759 ｜ α.06 ｜ 膠囊選取淡主色
- shared/widgets/glass/glass.dart:818 ｜ md+2＝12（衍生）｜ 膠囊左右內距
- shared/widgets/glass/glass.dart:826 ｜ Icon 15 ｜ 膠囊前導圖示
- shared/widgets/glass/glass.dart:845 ｜ α.6 ｜ 膠囊數量字色
- shared/widgets/glass/glass.dart:846 ｜ w500 ｜ 膠囊字重
- shared/widgets/glass/glass.dart:851 ｜ SizedBox w2 ｜ 膠囊字與數量間距
- shared/widgets/glass/glass.dart:852 ｜ Icon 16 ｜ 膠囊尾圖示
- shared/widgets/glass/glass.dart:865 ｜ scale 0.95 ｜ 膠囊按壓縮放
- shared/widgets/glass/glass.dart:1079 ｜ Icon 20 ｜ 頁首返回鈕圖示
- shared/widgets/glass/glass.dart:1262 ｜ w600 ｜ 頁首標題字重（覆寫 titleSm 的 bold）
- shared/widgets/glass/glass.dart:1337 ｜ α.7（onSurfaceVariant）｜ 頁首流光顏色
- shared/widgets/glass/glass_menu.dart:370 ｜ sigma 8×淡入 ｜ 選單背景模糊
- shared/widgets/glass/glass_menu.dart:371 ｜ sigma 8×淡入 ｜ 選單背景模糊（Y 軸）
- shared/widgets/glass/glass_menu.dart:409 ｜ blur 30×浮起 ｜ 選單陰影
- shared/widgets/glass/glass_menu.dart:410 ｜ offset (0, 10×浮起) ｜ 選單陰影位移
- shared/widgets/glass/glass_menu.dart:502 ｜ α.5 ｜ 選單分隔線
- shared/widgets/glass/glass_menu.dart:548 ｜ width 26 ｜ 選單色點欄
- shared/widgets/glass/glass_menu.dart:552 ｜ Icon 18 ｜ 選單圖示
- shared/widgets/glass/glass_menu.dart:568 ｜ height 1.25 ｜ 選單主字行高
- shared/widgets/glass/glass_menu.dart:580 ｜ height 1.25 ｜ 選單副字行高
- shared/widgets/glass/glass_menu.dart:594 ｜ Icon 20 ｜ 選單箭頭（推測）
- shared/widgets/glass/glass_segmented.dart:248 ｜ α.14 ｜ 分段 thumb 暗色底（推測）
- shared/widgets/glass/glass_segmented.dart:353 ｜ Icon 16 ｜ 分段圖示
- shared/widgets/glass/glass_segmented.dart:453 ｜ blur 6 ｜ 分段 thumb 陰影
- shared/widgets/glass/glass_segmented.dart:454 ｜ offset (0,2) ｜ 分段 thumb 陰影位移
- shared/widgets/glass/tab_bar_look.dart:28 ｜ 分頁 56、搜尋 64 ｜ 預設分頁列樣子（同 A7）
- shared/widgets/glass/tab_bar_look.dart:47 ｜ 圖示 24／22 ｜ 分頁圖示（同 A7）
- shared/widgets/glass/tab_bar_look.dart:50 ｜ 圖示 26／24 ｜ 搜尋鈕圖示（同 A7）
- shared/widgets/glass/tab_bar_look.dart:56 ｜ 72 ｜ 置中分頁單格寬（同 A7）
- shared/widgets/glass/tab_bar_look.dart:59 ｜ tab+2×4（衍生）｜ 分頁列高
- shared/widgets/lists/group_filter_bar.dart:164 ｜ Icon 17 ｜ 篩選列格狀鈕圖示
- shared/widgets/lists/grouped_labeled_row.dart:26 ｜ 44−xs×2＝36（衍生）｜ 標籤列最小高
- shared/widgets/lists/grouped_labeled_row.dart:28 ｜ height 1.3 ｜ 標籤列字行高
- shared/widgets/lists/grouped_row.dart:114 ｜ height 1.3 ｜ 列主字行高
- shared/widgets/lists/grouped_row.dart:117 ｜ height 1.3 ｜ 列副字行高
- shared/widgets/lists/grouped_row.dart:317 ｜ α.6 ｜ 列箭頭色
- shared/widgets/lists/grouped_row.dart:365 ｜ Icon 18（紙白）｜ 列首圖示
- shared/widgets/lists/grouped_row.dart:399 ｜ α.3 淺／.4 深 ｜ 開關關閉軌道色
- shared/widgets/lists/grouped_text_field_row.dart:68 ｜ height 1.3 ｜ 輸入列字行高
- shared/widgets/lists/grouped_text_field_row.dart:72 ｜ height 1.3 ｜ 輸入列字行高
- shared/widgets/lists/grouped_text_field_row.dart:179 ｜ height 1.3 ｜ 輸入列字行高
- shared/widgets/lists/grouped_text_field_row.dart:200 ｜ α.7 ｜ 輸入列提示色
- shared/widgets/lists/grouped_text_field_row.dart:432 ｜ Icon 18 ｜ 輸入列圖示（同 A10）
- shared/widgets/lists/number_stepper_row.dart:67 ｜ height 1.3 ｜ 步進數值行高
- shared/widgets/lists/number_stepper_row.dart:370 ｜ α.1 ｜ 步進鈕高亮
- shared/widgets/lists/number_stepper_row.dart:381 ｜ Icon 18 ｜ 步進 +／− 圖示
- shared/widgets/lists/number_stepper_row.dart:437 ｜ α.07 ｜ 步進值底色
- shared/widgets/lists/search_field.dart:65 ｜ height 1.25 ｜ 搜尋字行高
- shared/widgets/lists/search_field.dart:79 ｜ Icon 19 ｜ 放大鏡
- shared/widgets/lists/search_field.dart:84 ｜ height 1.25 ｜ 搜尋提示行高
- shared/widgets/lists/search_field.dart:85 ｜ α.8 ｜ 搜尋提示字色
- shared/widgets/lists/search_field.dart:107 ｜ Icon 17 ｜ 清除鈕
- shared/widgets/lists/selection_circle.dart:68 ｜ border 1.5 ｜ 選取圈框（未選）
- shared/widgets/lists/selection_circle.dart:78 ｜ border 1.5 ｜ 選取圈框（已選）
- shared/widgets/lists/selection_circle.dart:84 ｜ Icon 16 ｜ 勾號
- shared/widgets/lists/swipe_actions.dart:534 ｜ Icon 22 ｜ 滑動動作圖示
- shared/widgets/popups/app_bottom_sheet.dart:45 ｜ maxHeightFactor 0.9 ｜ 底部面板最大高
- shared/widgets/popups/app_bottom_sheet.dart:108 ｜ α.35 ｜ 面板把手色
- shared/widgets/popups/app_bottom_sheet.dart:303 ｜ Size 32×4 ｜ 把手預設（`dragHandleSize` 未設時）
- shared/widgets/popups/app_dialogs.dart:401 ｜ height 1.2 ｜ 提示框字行高（推測）
- shared/widgets/popups/app_dialogs.dart:541 ｜ w600 ｜ 提示框標題字重（推測）
- shared/widgets/popups/app_dialogs.dart:626 ｜ height 1.3 ｜ 提示框標題行高
- shared/widgets/popups/app_dialogs.dart:636 ｜ height 1.3 ｜ 提示框說明行高
- shared/widgets/popups/app_dialogs.dart:637 ｜ α.7 ｜ 提示框說明色
- shared/widgets/popups/app_dialogs.dart:641 ｜ height 1.3 ｜ 提示框字行高
- shared/widgets/popups/app_dialogs.dart:773 ｜ w600 ｜ 對話框字重（推測）
- shared/widgets/popups/app_dialogs.dart:806 ｜ Icon 22 ｜ 對話框圖示（推測）
- shared/widgets/popups/app_dialogs.dart:813 ｜ α.8 ｜ 對話框字色（推測）
- shared/widgets/popups/app_dialogs.dart:817 ｜ width 22 ｜ 對話框圖示欄（推測）
- shared/widgets/popups/app_dialogs.dart:821 ｜ Icon 22 ｜ 對話框圖示（推測）
- shared/widgets/popups/app_dialogs.dart:852 ｜ w600 ｜ 對話框字重（推測）

**features/reader（視覺相關；非視覺的 37 行不列）**

- features/reader/features/brightness/reader_brightness_bar.dart:97 ｜ Icon 22 ｜ 亮度條圖示
- features/reader/features/brightness/reader_brightness_bar.dart:137 ｜ α.3（自動）／.85（手動）｜ 亮度條填色
- features/reader/features/brightness/reader_brightness_bar.dart:180 ｜ height 2 ｜ 亮度條刻度（推測）
- features/reader/features/brightness/reader_brightness_bar.dart:183 ｜ α.6 ｜ 亮度條字色
- features/reader/features/highlight/reader_highlight_sheet.dart:88 ｜ maxHeightFactor 0.7 ｜ 標註面板最大高
- features/reader/features/highlight/reader_highlight_sheet.dart:237 ｜ 框寬 2.5（選中）／1 ｜ 標註色票框
- features/reader/features/highlight/reader_highlight_sheet.dart:243 ｜ Icon 18 ｜ 色票勾號（推測）
- features/reader/features/highlight/reader_highlight_sheet.dart:244 ｜ 黑 α.7 ｜ 勾號色
- features/reader/features/menu/reader_bottom_menu.dart:97 ｜ thumbRadius 13 ｜ 底部選單滑桿拇指
- features/reader/features/menu/reader_bottom_menu.dart:265 ｜ α.24 ｜ 滑桿軌道
- features/reader/features/menu/reader_bottom_menu.dart:272 ｜ elevation 2 ｜ 滑桿陰影（推測）
- features/reader/features/menu/reader_bottom_menu.dart:486 ｜ Icon 24 ｜ 底部選單圖示
- features/reader/features/menu/reader_menu_sheet.dart:113 ｜ maxHeightFactor 0.9 ｜ 閱讀選單面板最大高
- features/reader/features/menu/reader_menu_sheet.dart:144 ｜ α.35 ｜ 面板把手色
- features/reader/features/menu/reader_menu_sheet.dart:234 ｜ Icon 18 ｜ 面板圖示（推測）
- features/reader/features/menu/reader_menu_style.dart:56 ｜ α.96 ｜ 閱讀選單底色不透明度
- features/reader/features/menu/reader_menu_style.dart:91 ｜ α.18 ｜ 強調淡底
- features/reader/features/menu/reader_menu_style.dart:92 ｜ Colors.black54 ｜ 閱讀選單遮罩（scrim）
- features/reader/features/menu/reader_menu_style.dart:117 ｜ α.32 ｜ 閱讀選單淡字（推測）
- features/reader/features/menu/reader_top_menu.dart:87 ｜ iconSize 20 ｜ 頂部選單圖示
- features/reader/features/menu/reader_top_menu.dart:110 ｜ w600 ｜ 頂部選單字重（推測）
- features/reader/features/menu/reader_top_menu.dart:166 ｜ maxWidth 140 ｜ 頂部選單標籤最寬（推測）
- features/reader/features/menu/reader_top_menu.dart:185 ｜ w600 ｜ 頂部選單字重（推測）
- features/reader/features/replace_rule/reader_replace_rule_page.dart:668 ｜ vertical 2 ｜ 規則列內距
- features/reader/features/replace_rule/reader_replace_rule_page.dart:671 ｜ height 1.3 ｜ 規則列字行高
- features/reader/features/replace_rule/reader_replace_rule_page.dart:674 ｜ height 1.3 ｜ 規則列字行高
- features/reader/features/replace_rule/reader_replace_rule_page.dart:678 ｜ height 1.15 ｜ 規則列小字行高
- features/reader/features/replace_rule/reader_replace_rule_page.dart:778 ｜ α.06 ｜ 規則列選取底
- features/reader/features/replace_rule/reader_replace_rule_page.dart:838 ｜ α.1 ｜ 規則列底（推測）
- features/reader/features/settings/comic_paper_tint.dart:7 ｜ C9C1B3 ｜ 漫畫紙色票（暖灰）
- features/reader/features/settings/comic_paper_tint.dart:8 ｜ D8CCAE ｜ 漫畫紙色票（宣紙）
- features/reader/features/settings/comic_paper_tint.dart:9 ｜ A39C90 ｜ 漫畫紙色票（深灰）
- features/reader/features/settings/reader_highlight_style.dart:9 ｜ FFC857 ｜ 朗讀與選字色票（琥珀，與 highlight_marks 重複）
- features/reader/features/settings/reader_highlight_style.dart:10 ｜ 5AA9FF ｜ 色票（藍，重複）
- features/reader/features/settings/reader_highlight_style.dart:11 ｜ 6CCB7A ｜ 色票（綠，重複）
- features/reader/features/settings/reader_highlight_style.dart:12 ｜ FF7FAF ｜ 色票（粉，重複）
- features/reader/features/settings/reader_highlight_style.dart:13 ｜ 9E9E9E ｜ 色票（灰，只在這裡）
- features/reader/features/settings/reader_prefs_repository.dart:240 ｜ letterSpacing 預設 0.2 ｜ 閱讀字距預設值
- features/reader/features/settings/reader_prefs_repository.dart:291 ｜ paddingBottom 預設 4.0 ｜ 頁底內距預設值
- features/reader/features/settings/reader_settings_groups.dart:277 ｜ _paddingStep 2.0 ｜ 內距步進（推測）
- features/reader/features/settings/reader_settings_groups.dart:1138 ｜ α.12（主色）／α.05（字色）｜ 色票選中底
- features/reader/features/settings/reader_settings_groups.dart:1144 ｜ α.6 ｜ 色票框色（推測）
- features/reader/features/settings/reader_settings_groups.dart:1145 ｜ hairline×2＝1.0（衍生）｜ 色票框寬
- features/reader/features/settings/reader_settings_sheets.dart:64 ｜ maxHeightFactor 0.6 ｜ 設定面板最大高
- features/reader/features/settings/reader_settings_sheets.dart:239 ｜ 框寬 3（選中）／1 ｜ 字型或色票框
- features/reader/features/settings/reader_settings_sheets.dart:250 ｜ fontSize 20 ｜ 色票中字（推測）
- features/reader/features/settings/reader_settings_sheets.dart:253 ｜ height 1.1 ｜ 色票中字行高
- features/reader/features/tts/reader_tts_sheet.dart:299 ｜ fontSize 17、height 1.6 ｜ 朗讀範例文字
- features/reader/features/tts/reader_tts_sheet.dart:380 ｜ 框寬 2.5（選中）／1 ｜ 朗讀色票框
- features/reader/features/tts/reader_tts_sheet.dart:388 ｜ Icon 18、黑 α.7 ｜ 色票勾號
- features/reader/features/tts/reader_tts_sheet.dart:394 ｜ Icon 16 ｜ 勾號（推測）
- features/reader/features/tts/reader_tts_sheet.dart:395 ｜ 黑 α.55 ｜ 勾號色（推測）
- features/reader/layout 無（本附錄不掃；見 A12）
- features/reader/screen/reader_battery_glyph.dart:35 ｜ stroke＝fontSize/11 ｜ 電量圖示線寬（推測）
- features/reader/screen/reader_battery_glyph.dart:36 ｜ nub＝fontSize×0.14 ｜ 電量圖示凸頭（推測）
- features/reader/screen/reader_battery_glyph.dart:40 ｜ height＝fontSize×0.8 ｜ 電量圖示高（推測）
- features/reader/screen/reader_battery_glyph.dart:41 ｜ 寬＝height×1.9＋nub ｜ 電量圖示寬（推測）
- features/reader/screen/reader_battery_glyph.dart:45 ｜ fontSize×0.3＋stroke ｜ 電量文字位置（推測）
- features/reader/screen/reader_battery_glyph.dart:47 ｜ fontSize×0.3＋stroke＋nub ｜ 電量文字位置（推測）
- features/reader/screen/reader_battery_glyph.dart:52 ｜ fontSize×0.88、height 1.2 ｜ 電量文字（推測）
- features/reader/screen/reader_battery_glyph.dart:73 ｜ Icon fontSize×0.95 ｜ 充電閃電圖示（推測）
- features/reader/screen/reader_battery_glyph.dart:98 ｜ radius＝height×0.22 ｜ 電量外框圓角（推測）
- features/reader/screen/reader_battery_glyph.dart:133 ｜ radius＝inner.height×0.18 ｜ 電量內格圓角（推測）
- features/reader/screen/reader_chapters_drawer.dart:274 ｜ Icon 20 ｜ 目錄勾號
- features/reader/screen/reader_chapters_drawer.dart:292 ｜ height 1.3 ｜ 章名行高
- features/reader/screen/reader_chapters_drawer.dart:502 ｜ Icon 20 ｜ 目錄工具列圖示
- features/reader/screen/reader_chapters_drawer.dart:533 ｜ Icon 20 ｜ 分享鈕圖示
- features/reader/screen/reader_page.dart:814 ｜ EdgeInsets.all 24 ｜ 閱讀器安全區最小內距（推測）
- features/reader/screen/reader_page_shell.dart:806 ｜ α.88 ｜ 頁首遮罩底色
- features/reader/screen/reader_page_shell.dart:1082 ｜ fontSize ?? 14 ｜ 頁首字級回退值
- features/reader/screen/reader_page_shell.dart:1218 ｜ width＝fontSize×0.25（衍生）｜ 頁首間距
- features/reader/screen/reader_page_shell.dart:1425 ｜ 13×fontSize/11 ｜ 頁首資訊圖示大小
- features/reader/text_view/overlay/bookmark_marks.dart:75 ｜ radius＝_width/2（衍生）｜ 書籤記號圓角
- features/reader/text_view/overlay/highlight_marks.dart:30 ｜ 同 HighlightColorValue，`FFC857`／`6CCB7A`／`5AA9FF`／`FF7FAF`／`B38CFF`（30–34 行）｜ 標註色（第一處，與 reader_highlight_style 重複）
- features/reader/text_view/overlay/highlight_marks.dart:65 ｜ fillAlpha 0.32 ｜ 標註底色
- features/reader/text_view/overlay/highlight_marks.dart:66 ｜ underlineAlpha 0.9 ｜ 標註底線
- features/reader/text_view/overlay/highlight_marks.dart:67 ｜ underlineWidth 2 ｜ 標註底線粗
- features/reader/text_view/overlay/highlight_marks.dart:68 ｜ Radius 4 ｜ 標註底圓角
- features/reader/text_view/overlay/highlight_marks.dart:72 ｜ 左右外擴 2 ｜ 標註底外擴
- features/reader/text_view/overlay/highlight_marks.dart:92 ｜ 底線位置 height×0.12 ｜ 底線位置
- features/reader/text_view/overlay/highlight_marks.dart:148 ｜ 寬 4、高 28、圓角 2 ｜ 標註清單列首色條（3 個數字同一元件，合併一行）
- features/reader/text_view/overlay/reader_text_selection_layer.dart:850 ｜ horizontal 16 ｜ 選字工具列內距
- features/reader/text_view/overlay/reader_unavailable_message.dart:21 ｜ padding 24 ｜ 不可用訊息內距
- features/reader/text_view/overlay/reader_unavailable_message.dart:27 ｜ α.72 ｜ 不可用訊息字色
- features/reader/text_view/overlay/reader_unavailable_message.dart:29 ｜ SizedBox h10 ｜ 不可用訊息間距
- features/reader/text_view/overlay/tts_highlight_overlay.dart:40 ｜ Radius 4 ｜ 朗讀高亮圓角
- features/reader/text_view/reader_text_view.dart:75 ｜ FFC857（預設）｜ 標註與朗讀預設色（第三處）

**features（其他資料夾）**

- features/source_manager/source_manager_page.dart:430 ｜ minHeight 2 ｜ 進度條高
- features/source_manager/source_manager_page.dart:818 ｜ blur 16、offset (0,4) ｜ 批次列陰影（推測）
- features/source_manager/source_manager_page.dart:913 ｜ Icon 22 ｜ 管理頁圖示（推測）
- features/source_manager/source_debug_page.dart:161 ｜ minHeight 2 ｜ 除錯頁進度條
- features/source_manager/source_debug_page.dart:226 ｜ vertical 2 ｜ 日誌列內距
- features/source_manager/source_manager_dialogs.dart:85 ｜ height 0.45 ｜ 對話框高
- features/source_manager/source_manager_dialogs.dart:114 ｜ height 1.45 ｜ 對話框說明行高
- features/source_manager/ai_repair/source_repair_page.dart:643 ｜ Icon 22 ｜ 修復步驟圖示
- features/source_manager/ai_repair/source_repair_page.dart:672 ｜ Icon 22 ｜ 修復步驟圖示
- features/source_manager/ai_repair/source_repair_page.dart:679 ｜ Icon 22 ｜ 修復步驟圖示
- features/source_manager/ai_repair/source_repair_page.dart:684 ｜ Icon 22 ｜ 修復步驟圖示
- features/source_manager/ai_repair/source_repair_page.dart:688 ｜ width 22 ｜ 進度圈
- features/source_manager/ai_repair/source_repair_page.dart:689 ｜ height 22 ｜ 進度圈
- features/source_manager/ai_repair/source_repair_page.dart:691 ｜ strokeWidth 2 ｜ 進度圈粗細
- features/source_manager/ai_repair/source_repair_page.dart:697 ｜ Icon 22 ｜ 修復步驟圖示
- features/source_manager/widgets/source_item_tile.dart:130 ｜ margin×2＝32（衍生）｜ 書源列寬扣邊
- features/source_manager/widgets/source_item_tile.dart:373 ｜ height 1.3 ｜ 書源名行高
- features/source_manager/widgets/source_item_tile.dart:374 ｜ w500 ｜ 書源名字重（推測）
- features/source_manager/widgets/source_item_tile.dart:395 ｜ SizedBox h2 ｜ 書源列間距
- features/source_manager/widgets/source_item_tile.dart:401 ｜ height 1.3 ｜ 網址行高
- features/source_manager/widgets/source_item_tile.dart:430 ｜ α.06 ｜ 選取底
- features/source_manager/widgets/source_item_tile.dart:458 ｜ vertical 2 ｜ 標記內距
- features/source_manager/widgets/source_item_tile.dart:461 ｜ α.12 ｜ 標記底色
- features/source_manager/widgets/source_item_tile.dart:467 ｜ height 1.15 ｜ 標記字行高
- features/source_manager/widgets/source_item_tile.dart:469 ｜ w600 ｜ 標記字重
- features/source_manager/widgets/source_item_tile.dart:490 ｜ size 8 ｜ 狀態點（推測）
- features/source_manager/widgets/source_item_tile.dart:515 ｜ vertical 2 ｜ 標籤內距
- features/source_manager/widgets/source_item_tile.dart:518 ｜ α.1 ｜ 標籤底色
- features/source_manager/widgets/source_item_tile.dart:525 ｜ height 1.15 ｜ 標籤字行高
- features/source_manager/widgets/source_item_tile.dart:568 ｜ height 1.3 ｜ 錯誤字行高（推測）
- features/source_manager/widgets/source_item_tile.dart:590 ｜ EdgeInsets.only(top 2) ｜ 圖示內距
- features/source_manager/widgets/source_item_tile.dart:596 ｜ Icon 14 ｜ 狀態圖示（推測）
- features/source_manager/widgets/source_item_tile.dart:600 ｜ width 12 ｜ 小轉圈
- features/source_manager/widgets/source_item_tile.dart:601 ｜ height 12 ｜ 小轉圈
- features/source_manager/widgets/source_item_tile.dart:603 ｜ strokeWidth 2 ｜ 小轉圈
- features/source_manager/widgets/source_item_tile.dart:613 ｜ height 1.3 ｜ 字行高
- features/source_manager/widgets/source_item_tile.dart:639 ｜ maxWidth 120 ｜ 標記最寬（推測）
- features/source_manager/widgets/source_item_tile.dart:643 ｜ vertical 2 ｜ 膠囊內距
- features/source_manager/widgets/source_item_tile.dart:646 ｜ α.1 ｜ 膠囊底色
- features/source_manager/widgets/source_item_tile.dart:655 ｜ height 1.15 ｜ 膠囊字行高
- features/source_manager/widgets/source_list_skeleton.dart:105 ｜ 行高×1.3 ｜ 骨架高（推測）
- features/source_manager/widgets/source_list_skeleton.dart:107 ｜ 行高×1.3 ｜ 骨架高（推測）
- features/source_manager/widgets/source_list_skeleton.dart:124 ｜ margin×2（衍生）｜ 骨架寬扣邊
- features/source_manager/widgets/source_list_skeleton.dart:191 ｜ height 1.3 ｜ 骨架字行高
- features/source_manager/widgets/source_list_skeleton.dart:192 ｜ w500 ｜ 骨架字重
- features/source_manager/widgets/source_list_skeleton.dart:194 ｜ height 1.3 ｜ 骨架網址行高
- features/source_manager/widgets/source_list_skeleton.dart:195 ｜ height 1.15 ｜ 骨架標籤行高
- features/source_manager/widgets/source_list_skeleton.dart:196 ｜ height 1.3 ｜ 骨架錯誤字行高
- features/source_manager/widgets/source_list_skeleton.dart:241 ｜ shape.height+4 ｜ 骨架標籤高
- features/source_manager/widgets/source_list_skeleton.dart:254 ｜ w600 ｜ 骨架標籤字重
- features/source_manager/widgets/source_list_skeleton.dart:305 ｜ radius 4 ｜ 骨架圓角
- features/source_manager/widgets/source_check_status_bar.dart:74 ｜ width 16 ｜ 校驗圈
- features/source_manager/widgets/source_check_status_bar.dart:75 ｜ height 16 ｜ 校驗圈
- features/source_manager/widgets/source_check_status_bar.dart:78 ｜ strokeWidth 2 ｜ 校驗圈
- features/source_manager/widgets/source_check_status_bar.dart:84 ｜ Icon 16 ｜ 校驗圖示
- features/source_manager/widgets/source_check_status_bar.dart:89 ｜ Icon 16 ｜ 校驗圖示
- features/source_manager/widgets/source_check_status_bar.dart:114 ｜ Icon 18 ｜ 校驗圖示
- features/source_manager/widgets/source_check_status_bar.dart:135 ｜ 寬 0.5、高 16 ｜ 分隔線
- features/source_manager/widgets/source_check_status_bar.dart:175 ｜ w600 ｜ 校驗字重
- features/source_manager/widgets/rule_text_field.dart:35 ｜ w400 ｜ 規則欄字重
- features/source_manager/widgets/rule_text_field.dart:41 ｜ Size(rowMinHeight, 36) ｜ 規則欄輔助鈕高
- features/source_manager/widgets/rule_text_field.dart:80 ｜ radius＝_helperIconSize/4（衍生）｜ 輔助圖示圓角
- features/source_manager/widgets/rule_text_field.dart:118 ｜ α.7 ｜ 規則欄字色
- features/source_manager/widgets/select_action_bar.dart:127 ｜ Icon 22 ｜ 多選工具列圖示
- features/book_detail/book_detail_page.dart:613 ｜ size 44 ｜ 書籍詳情圖示（推測）
- features/book_detail/book_detail_page.dart:1276 ｜ Colors.black ｜ 全螢幕封面底色（推測）
- features/book_detail/book_detail_page.dart:1280 ｜ Colors.black ｜ 全螢幕封面底色（推測）
- features/book_detail/book_detail_page.dart:1281 ｜ Colors.white ｜ 全螢幕封面前景（推測）
- features/book_detail/change_cover_sheet.dart:105 ｜ height 0.8 ｜ 換封面面板高
- features/book_detail/change_cover_sheet.dart:131 ｜ width 36 ｜ 把手（與 AppBottomSheet 重複手寫）
- features/book_detail/change_cover_sheet.dart:132 ｜ height 5 ｜ 把手（重複）
- features/book_detail/change_cover_sheet.dart:134 ｜ α.35 ｜ 把手色
- features/book_detail/widgets/book_cover_ambience.dart:51 ｜ blurSigma 36 ｜ 封面氛圍模糊
- features/book_detail/widgets/book_cover_ambience.dart:54 ｜ fadeLength＝36×2.5（衍生）｜ 氛圍淡出長度
- features/book_detail/widgets/book_detail_change_source_item.dart:42 ｜ height 1.35 ｜ 換源列行高
- features/book_detail/widgets/book_detail_change_source_item.dart:74 ｜ height 1.3 ｜ 換源列字行高
- features/book_detail/widgets/book_detail_change_source_item.dart:76 ｜ w600 ｜ 換源列名字重
- features/book_detail/widgets/book_detail_change_source_item.dart:87 ｜ Icon 18 ｜ 換源列圖示
- features/book_detail/widgets/book_detail_change_source_item.dart:94 ｜ SizedBox h2 ｜ 換源列間距
- features/book_detail/widgets/book_detail_change_source_item.dart:104 ｜ SizedBox h2 ｜ 換源列間距
- features/book_detail/widgets/book_detail_change_source_item.dart:127 ｜ height 1.3 ｜ 換源列字行高
- features/book_detail/widgets/book_detail_change_source_item.dart:129 ｜ w600 ｜ 換源列字重
- features/book_detail/widgets/book_detail_skeleton.dart:49 ｜ height 1.3 ｜ 骨架字行高
- features/book_detail/widgets/book_detail_skeleton.dart:52 ｜ w600 ｜ 骨架字重
- features/book_detail/widgets/book_detail_skeleton.dart:53 ｜ height 1.3 ｜ 骨架字行高
- features/book_detail/widgets/book_detail_skeleton.dart:56 ｜ height 1.6 ｜ 骨架簡介行高
- features/book_detail/widgets/book_detail_skeleton.dart:106 ｜ width 36 ｜ 骨架按鈕寬
- features/book_detail/widgets/book_detail_skeleton.dart:107 ｜ height 18 ｜ 骨架按鈕高
- features/book_detail/widgets/book_detail_skeleton.dart:110 ｜ Colors.black ｜ 骨架色（推測）
- features/book_detail/widgets/book_info_header.dart:110 ｜ SizedBox h2 ｜ 資訊區間距
- features/book_detail/widgets/book_info_header.dart:210 ｜ scale 0.95 ｜ 資訊區按壓縮放
- features/book_detail/widgets/book_info_header.dart:223 ｜ Icon 22 ｜ 資訊格圖示
- features/book_detail/widgets/book_info_header.dart:224 ｜ SizedBox h3 ｜ 資訊格間距
- features/book_detail/widgets/book_info_header.dart:276 ｜ vertical 2 ｜ 膠囊內距
- features/book_detail/widgets/book_info_header.dart:279 ｜ height 1.3 ｜ 膠囊字行高
- features/book_detail/widgets/book_info_header.dart:280 ｜ w600 ｜ 膠囊字重
- features/book_detail/widgets/book_info_header.dart:317 ｜ α.12 ｜ 膠囊底色
- features/book_detail/widgets/book_info_intro.dart:136 ｜ height 1.6 ｜ 簡介行高
- features/book_detail/widgets/book_info_toc_bar.dart:46 ｜ iconSize 18 ｜ 目錄列圖示
- features/book_detail/widgets/book_info_toc_bar.dart:72 ｜ w600 ｜ 目錄列字重
- features/book_detail/widgets/book_info_toc_bar.dart:73 ｜ height 1.3 ｜ 目錄列字行高
- features/book_detail/widgets/book_read_capsule.dart:84 ｜ scale 0.97 ｜ 開始閱讀膠囊按壓
- features/book_detail/widgets/book_read_capsule.dart:94 ｜ Icon 22 ｜ 膠囊圖示
- features/book_detail/widgets/book_read_capsule.dart:99 ｜ w600 ｜ 膠囊字重
- features/book_detail/widgets/book_toc_chapter_row.dart:87 ｜ height 1.3 ｜ 章節列行高
- features/book_detail/widgets/change_source_sheet.dart:279 ｜ height 0.75 ｜ 換源面板高
- features/book_detail/widgets/change_source_sheet.dart:294 ｜ height 2 ｜ 進度條高
- features/book_detail/widgets/change_source_sheet.dart:296 ｜ minHeight 2 ｜ 進度條
- features/book_detail/widgets/change_source_sheet.dart:456 ｜ strokeWidth 2 ｜ 轉圈
- features/book_detail/widgets/change_source_sheet.dart:462 ｜ iconSize 20 ｜ 換源鈕圖示
- features/book_detail/widgets/change_source_sheet.dart:539 ｜ w600 ｜ 換源字重
- features/book_detail/widgets/change_source_sheet.dart:540 ｜ height 1.3 ｜ 換源字行高
- features/book_detail/widgets/change_source_sheet.dart:571 ｜ height 0.75 ｜ 換源面板高（第二處）
- features/book_detail/widgets/change_source_sheet.dart:584 ｜ iconSize 20 ｜ 換源鈕圖示
- features/book_detail/widgets/change_source_sheet.dart:597 ｜ height 2 ｜ 進度條高
- features/book_detail/widgets/change_source_sheet.dart:599 ｜ minHeight 2 ｜ 進度條
- features/book_detail/widgets/cover/cover_grid_item.dart:24 ｜ scale 0.95 ｜ 封面格按壓
- features/book_detail/widgets/cover/cover_grid_item.dart:38 ｜ α.1 ｜ 封面格遮罩
- features/book_detail/widgets/cover/cover_grid_item.dart:43 ｜ Icon 32 ｜ 封面格圖示
- features/book_detail/widgets/cover/cover_grid_item.dart:61 ｜ SizedBox h4 ｜ 封面格間距
- features/book_detail/widgets/cover/cover_header.dart:36 ｜ iconSize 20 ｜ 封面頁首鈕
- features/book_detail/widgets/cover/cover_header.dart:44 ｜ iconSize 20 ｜ 封面頁首鈕
- features/book_detail/widgets/cover/cover_header.dart:77 ｜ minHeight 3 ｜ 封面頂部進度條
- features/book_detail/widgets/cover/cover_manual_input.dart:61 ｜ iconSize 20 ｜ 手動輸入鈕
- features/source_login/source_browser_page.dart:246 ｜ minHeight 2 ｜ 網頁登入進度條
- features/source_login/source_login_form.dart:99 ｜ w500 ｜ 表單字重
- features/source_login/source_login_form.dart:211 ｜ height 1.3 ｜ 表單字行高
- features/source_login/source_login_page.dart:564 ｜ height 64 ｜ 登入區塊高（推測）
- features/source_login/source_login_page.dart:567 ｜ height 64 ｜ 登入區塊高（推測）
- features/search/ai_find/ai_find_page.dart:679 ｜ Icon 22 ｜ AI 找書圖示
- features/search/ai_find/ai_find_page.dart:743 ｜ height 1.3 ｜ 說明字行高
- features/search/ai_find/ai_find_page.dart:745 ｜ w600 ｜ 說明字重
- features/search/ai_find/ai_find_page.dart:757 ｜ height 1.35 ｜ 說明字行高
- features/search/ai_find/ai_find_page.dart:764 ｜ height 1.45 ｜ 說明行高
- features/search/search_page.dart:475 ｜ top padding−2 ｜ 頁首位置微調（推測）
- features/search/search_page.dart:487 ｜ minHeight 2 ｜ 搜尋進度條
- features/search/search_page.dart:491 ｜ SizedBox h2 ｜ 搜尋進度條佔位
- features/search/search_page.dart:669 ｜ α.1 ｜ 膠囊底色
- features/search/search_page.dart:679 ｜ Icon 16 ｜ 膠囊圖示
- features/search/search_page.dart:685 ｜ height 1.3 ｜ 膠囊字行高
- features/search/search_page.dart:798 ｜ height 1.3 ｜ 字行高
- features/search/search_page.dart:931 ｜ maxHeight 0.7 ｜ 搜尋範圍面板
- features/search/search_page.dart:1022 ｜ maxHeight 0.85 ｜ 面板
- features/search/search_page.dart:1097 ｜ width 22 ｜ 勾號欄
- features/search/search_page.dart:1104 ｜ Icon 22 ｜ 勾號
- features/search/search_page.dart:1601 ｜ w600 ｜ 結果字重（推測）
- features/search/search_page.dart:1602 ｜ height 1.3 ｜ 結果字行高
- features/search/widgets/search_app_bar.dart:105 ｜ iconSize 20 ｜ 搜尋頁鈕
- features/search/widgets/search_app_bar.dart:121 ｜ iconSize 24 ｜ 搜尋頁鈕
- features/search/widgets/search_app_bar.dart:228 ｜ scale 0.9 ｜ 搜尋頁按壓（與預設 0.92 不同）
- features/search/widgets/search_history_view.dart:68 ｜ Icon 20 ｜ 紀錄圖示
- features/search/widgets/search_history_view.dart:93 ｜ Icon 20 ｜ 紀錄圖示
- features/search/widgets/search_history_view.dart:106 ｜ Icon 20 ｜ 紀錄圖示
- features/search/widgets/search_history_view.dart:119 ｜ top 80 ｜ 空狀態頂距
- features/search/widgets/search_history_view.dart:123 ｜ Icon 64 ｜ 空狀態圖示
- features/search/widgets/search_history_view.dart:124 ｜ α.35 ｜ 空狀態圖示色
- features/search/widgets/search_result_item.dart:137 ｜ height 1.35 ｜ 結果字行高
- features/search/widgets/search_result_item.dart:185 ｜ height 1.3 ｜ 結果字行高
- features/search/widgets/search_result_item.dart:187 ｜ w600 ｜ 結果書名字重
- features/search/widgets/search_result_item.dart:199 ｜ SizedBox h2 ｜ 結果間距
- features/search/widgets/search_result_item.dart:208 ｜ SizedBox h2 ｜ 結果間距
- features/search/widgets/search_scope_sheet.dart:248 ｜ width 22 ｜ 勾號欄
- features/search/widgets/search_scope_sheet.dart:250 ｜ Icon 22 ｜ 勾號
- features/search/widgets/search_suggestion_view.dart:53 ｜ Icon 20 ｜ 建議圖示
- features/explore/explore_page.dart:648 ｜ height 1.3 ｜ 發現列字行高
- features/explore/explore_page.dart:659 ｜ strokeWidth 2 ｜ 轉圈
- features/explore/explore_page.dart:672 ｜ Icon 22 ｜ 發現列圖示
- features/explore/explore_page.dart:673 ｜ α.6 ｜ 發現列圖示色
- features/explore/widgets/explore_book_item.dart:56 ｜ height 1.35 ｜ 書項說明行高
- features/explore/widgets/explore_book_item.dart:105 ｜ height 1.3 ｜ 書項字行高
- features/explore/widgets/explore_book_item.dart:107 ｜ w600 ｜ 書名字重
- features/explore/widgets/explore_book_item.dart:119 ｜ SizedBox h2 ｜ 書項間距
- features/explore/widgets/explore_book_item.dart:136 ｜ SizedBox h2 ｜ 書項間距
- features/explore/widgets/explore_book_item.dart:215 ｜ vertical 2 ｜ 標記內距
- features/explore/widgets/explore_book_item.dart:218 ｜ α.12 ｜ 標記底色
- features/explore/widgets/explore_book_item.dart:224 ｜ height 1.3 ｜ 標記字行高
- features/explore/widgets/explore_book_item.dart:226 ｜ w600 ｜ 標記字重
- features/explore/widgets/explore_skeletons.dart:78 ｜ height 1.3 ｜ 骨架字行高
- features/explore/widgets/explore_skeletons.dart:91 ｜ height 1.3 ｜ 骨架字行高
- features/explore/widgets/explore_skeletons.dart:98 ｜ width 22 ｜ 骨架圖示寬
- features/explore/widgets/explore_skeletons.dart:99 ｜ height 22 ｜ 骨架圖示高
- features/explore/widgets/explore_skeletons.dart:100 ｜ radius 5.5 ｜ 骨架圖示圓角（非 token）
- features/explore/widgets/explore_skeletons.dart:139 ｜ height 1.3 ｜ 骨架字行高
- features/explore/widgets/explore_skeletons.dart:140 ｜ w600 ｜ 骨架字重
- features/explore/widgets/explore_skeletons.dart:142 ｜ height 1.35 ｜ 骨架說明行高
- features/explore/widgets/explore_skeletons.dart:145 ｜ margin×2（衍生）｜ 骨架寬扣邊
- features/explore/widgets/explore_skeletons.dart:215 ｜ height 1.3 ｜ 骨架字行高
- features/explore/widgets/explore_skeletons.dart:216 ｜ w600 ｜ 骨架字重
- features/explore/widgets/explore_skeletons.dart:218 ｜ height 1.35 ｜ 骨架說明行高
- features/explore/widgets/explore_skeletons.dart:260 ｜ SizedBox h2 ｜ 骨架間距
- features/explore/widgets/explore_skeletons.dart:271 ｜ SizedBox h2 ｜ 骨架間距
- features/explore/widgets/explore_skeletons.dart:324 ｜ height 1.3 ｜ 骨架字行高
- features/explore/widgets/explore_skeletons.dart:325 ｜ w600 ｜ 骨架字重
- features/explore/widgets/explore_skeletons.dart:339 ｜ label.height+4（衍生）｜ 骨架標籤高
- features/explore/widgets/legado_explore_kind_flow.dart:23 ｜ horizontalSpacing 8 ｜ 發現分類流排水平間距（非 token）
- features/explore/widgets/legado_explore_kind_flow.dart:24 ｜ verticalSpacing 8 ｜ 發現分類流排垂直間距（非 token）
- features/bookshelf/widgets/bookshelf_book_tiles.dart:111 ｜ α.22（ink700）｜ 書卡選取底
- features/bookshelf/widgets/bookshelf_book_tiles.dart:116 ｜ α.55 ｜ 選取圈框色
- features/bookshelf/widgets/bookshelf_book_tiles.dart:117 ｜ width 1.5 ｜ 選取圈框寬
- features/bookshelf/widgets/bookshelf_book_tiles.dart:133 ｜ width 1.5 ｜ 選取圈框寬（已選）
- features/bookshelf/widgets/bookshelf_book_tiles.dart:137 ｜ Icon 16 ｜ 勾號
- features/bookshelf/widgets/bookshelf_book_tiles.dart:165 ｜ α.25（ink700）｜ 書卡邊線（推測）
- features/bookshelf/widgets/bookshelf_book_tiles.dart:166 ｜ width 0.5 ｜ 書卡邊線粗（推測）
- features/bookshelf/widgets/bookshelf_book_tiles.dart:280 ｜ α.5 ｜ 書架分隔線
- features/bookshelf/widgets/bookshelf_book_tiles.dart:337 ｜ height 1.3 ｜ 書卡字行高
- features/bookshelf/widgets/bookshelf_book_tiles.dart:338 ｜ w600 ｜ 書卡字重
- features/bookshelf/widgets/bookshelf_book_tiles.dart:341 ｜ height 1.3 ｜ 書卡字行高
- features/bookshelf/widgets/bookshelf_book_tiles.dart:451 ｜ SizedBox h2 ｜ 書卡間距
- features/bookshelf/widgets/bookshelf_book_tiles.dart:491 ｜ α.06 ｜ 書卡選取底
- features/bookshelf/widgets/bookshelf_book_tiles.dart:711 ｜ minWidth 130 ｜ 書卡網格最小寬
- features/bookshelf/widgets/bookshelf_book_tiles.dart:733 ｜ w600 ｜ 書卡字重
- features/bookshelf/widgets/bookshelf_book_tiles.dart:778 ｜ scale 0.96 ｜ 書卡按壓縮放
- features/bookshelf/widgets/bookshelf_book_tiles.dart:955 ｜ Icon 22 ｜ 書卡圖示（推測）
- features/bookshelf/widgets/bookshelf_book_tiles.dart:961 ｜ SizedBox h2 ｜ 書卡間距
- features/bookshelf/widgets/bookshelf_book_tiles.dart:994 ｜ strokeWidth 2 ｜ 轉圈
- features/bookshelf/widgets/bookshelf_group_sheets.dart:101 ｜ Icon 20 ｜ 分組面板圖示
- features/bookshelf/widgets/bookshelf_skeleton.dart:195 ｜ SizedBox h2 ｜ 骨架間距
- features/bookshelf/widgets/bookshelf_skeleton.dart:207 ｜ SizedBox h2 ｜ 骨架間距
- features/comic_reader/comic_chapter_transition.dart:74 ｜ paddingVertical 128 ｜ 換章分隔上下內距
- features/comic_reader/comic_chapter_transition.dart:75 ｜ paddingHorizontal 32 ｜ 換章分隔左右內距
- features/comic_reader/comic_chapter_transition.dart:233 ｜ α.24 ｜ 換章框色
- features/comic_reader/comic_chapter_transition.dart:234 ｜ radius 12 ｜ 換章框圓角（非 token）
- features/comic_reader/comic_chapter_transition.dart:265 ｜ strokeWidth 2.5 ｜ 轉圈
- features/comic_reader/comic_chapter_transition.dart:279 ｜ α.7 ｜ 換章字色
- features/comic_reader/comic_page_view.dart:245 ｜ Icon 40 ｜ 破圖圖示
- features/comic_reader/comic_page_view.dart:258 ｜ α.7 ｜ 破圖字色
- features/comic_reader/comic_paper_tint_row.dart:121 ｜ Colors.white ｜ 紙色票預設色
- features/comic_reader/comic_paper_tint_row.dart:130 ｜ 框寬 3（選中）／1 ｜ 紙色票框
- features/comic_reader/comic_paper_tint_row.dart:139 ｜ fontSize 20 ｜ 色票中字
- features/comic_reader/comic_paper_tint_row.dart:140 ｜ Colors.black ｜ 色票中字色
- features/comic_reader/comic_paper_tint_row.dart:141 ｜ w600 ｜ 色票中字重
- features/comic_reader/comic_paper_tint_row.dart:142 ｜ height 1.1 ｜ 色票中字行高
- features/comic_reader/comic_reader_page.dart:1224 ｜ EdgeInsets.all 32 ｜ 漫畫頁內距（推測）
- features/comic_reader/comic_reader_page.dart:1233 ｜ SizedBox h16 ｜ 漫畫頁間距
- features/audiobook/audiobook_mini_button.dart:240 ｜ height inner×7/5 ｜ 圓鈕光環（推測）
- features/audiobook/audiobook_mini_button.dart:251 ｜ height inner×7/5 ｜ 圓鈕光環（推測）
- features/audiobook/audiobook_mini_button.dart:268 ｜ Color 66000000 ｜ 圓鈕底（黑 40%）
- features/audiobook/audiobook_mini_button.dart:275 ｜ Icon 26 ｜ 圓鈕圖示
- features/audiobook/audiobook_mini_button.dart:276 ｜ Colors.white ｜ 圓鈕圖示色
- features/audiobook/audiobook_mini_button.dart:291 ｜ α.12 ｜ 圓鈕軌道色
- features/audiobook/audiobook_page.dart:778 ｜ SizedBox h2 ｜ 播放器間距
- features/audiobook/audiobook_page.dart:895 ｜ Icon 20 ｜ 播放器圖示
- features/audiobook/audiobook_page.dart:941 ｜ Icon 18 ｜ 播放器圖示
- features/audiobook/audiobook_page.dart:983 ｜ α.16 ｜ 播放器淡主色
- features/audiobook/audiobook_page.dart:1045 ｜ w600 ｜ 播放器字重
- features/audiobook/audiobook_page.dart:1164 ｜ enabledThumbRadius 8 ｜ 進度滑桿拇指
- features/audiobook/audiobook_page.dart:1165 ｜ disabledThumbRadius 8 ｜ 進度滑桿拇指（停用）
- features/audiobook/audiobook_page.dart:1170 ｜ α.24 ｜ 進度滑桿軌道
- features/audiobook/audiobook_page.dart:1175 ｜ height 28 ｜ 播放器列高（推測）
- features/audiobook/audiobook_page.dart:1231 ｜ Icon 28 ｜ 播放器按鈕
- features/audiobook/audiobook_page.dart:1268 ｜ padding 15 ｜ 轉圈容器
- features/audiobook/audiobook_page.dart:1270 ｜ strokeWidth 2.5 ｜ 轉圈
- features/audiobook/audiobook_page.dart:1278 ｜ size 32 ｜ 播放器按鈕（推測）
- features/about/about_page.dart:519 ｜ _iconSize 80 ｜ 關於頁 App 圖示
- features/about/about_page.dart:524 ｜ height 1.4 ｜ 關於頁說明行高
- features/about/check_update_row.dart:31 ｜ strokeWidth 2 ｜ 檢查更新轉圈
- features/about/licenses_page.dart:181 ｜ height 1.5 ｜ 授權文字行高
- features/about/log_page.dart:302 ｜ height 1.45 ｜ 日誌行高
- features/about/privacy_pages.dart:201 ｜ Icon 24 ｜ 權限圖示
- features/about/privacy_pages.dart:210 ｜ Icon 24 ｜ 權限圖示
- features/about/privacy_pages.dart:215 ｜ maxWidth 112 ｜ 權限文字最寬
- features/about/privacy_pages.dart:220 ｜ height 1.3 ｜ 權限文字行高
- features/about/privacy_pages.dart:222 ｜ w600 ｜ 權限字重
- features/about/privacy_pages.dart:296 ｜ height 1.55 ｜ 隱私說明行高
- features/about/release_notes_page.dart:132 ｜ height 1.5 ｜ 更新紀錄行高
- features/about/release_notes_page.dart:157 ｜ height 1.5 ｜ 更新紀錄行高
- features/about/update_dialog.dart:225 ｜ height 1.5 ｜ 更新說明行高
- features/about/update_dialog.dart:259 ｜ minHeight 4 ｜ 更新進度條
- features/downloads/download_manager_page.dart:446 ｜ width 80 ｜ 下載項目寬（推測）
- features/downloads/download_manager_page.dart:670 ｜ height 1.3 ｜ 下載字行高
- features/downloads/download_manager_page.dart:671 ｜ w500 ｜ 下載字重
- features/downloads/download_manager_page.dart:674 ｜ height 1.3 ｜ 下載字行高
- features/downloads/download_manager_page.dart:873 ｜ radius＝_circle/2（衍生）｜ 圓鈕圓角
- features/downloads/download_manager_page.dart:909 ｜ α.12 ｜ 狀態圖示底
- features/downloads/download_manager_page.dart:911 ｜ Icon 20 ｜ 狀態圖示
- features/home/main_page.dart:87 ｜ Color 00000000 ｜ 換頁過渡透明色（非視覺）
- features/home/main_page.dart:88 ｜ Color 00000000 ｜ 換頁過渡透明色（非視覺）
- features/home/startup_failure_panel.dart:91 ｜ height 1.45 ｜ 啟動失敗訊息行高
- features/replace_rule/widgets/replace_edit_form.dart:82 ｜ height 1.3 ｜ 替換規則字行高
- features/replace_rule/widgets/replace_edit_test_panel.dart:50 ｜ height 1.3 ｜ 測試面板字行高
- features/settings/appearance_settings_page.dart:363 ｜ radius 6 ｜ 風格卡紙面圓角（推測）
- features/settings/appearance_settings_page.dart:451 ｜ fromLTRB(7, 4, 7, 0) ｜ 風格卡字內距（推測）
- features/settings/appearance_settings_page.dart:461 ｜ w600 ｜ 風格卡字重
- features/settings/appearance_settings_page.dart:462 ｜ height 1.1 ｜ 風格卡字行高
- features/settings/appearance_settings_page.dart:475 ｜ scale 0.96 ｜ 風格卡按壓縮放
- features/settings/appearance_settings_page.dart:498 ｜ elevation 1+3t ｜ 風格卡選中陰影（推測）
- features/settings/appearance_settings_page.dart:547 ｜ spineRadius 4 ｜ 書頁脊圓角（推測）
- features/settings/appearance_settings_page.dart:548 ｜ edgeRadius 7 ｜ 書頁邊圓角（推測）
- features/settings/appearance_settings_page.dart:582 ｜ Colors.black、elevation ｜ 書頁陰影（推測）
- features/settings/appearance_settings_page.dart:588 ｜ thickness 3 ｜ 書頁摺線粗（推測）
- features/settings/appearance_settings_page.dart:590 ｜ α.85 ｜ 書頁字條色（與規格一致）
- features/settings/appearance_settings_page.dart:594 ｜ size.height−4 ｜ 書頁內縮（推測）
- features/settings/appearance_settings_page.dart:624 ｜ Colors.black、elevation 1.5 ｜ 書頁摺角陰影（推測）
- features/settings/backup_sync_page.dart:261 ｜ strokeWidth 2 ｜ 轉圈
- features/settings/launch_screen_theme_sync.dart:24 ｜ Color FF000000 ｜ 啟動畫面底色（平台同步）
- features/settings/sync_status_text.dart:78 ｜ minHeight 4 ｜ 同步進度條

---

## 排除清單（不逐行列，可重跑掃描核對）

- shared/widgets/skeleton/：39 行（skeleton_text 12、grouped_list_skeleton 11、snapshot_sweep 4、sliver_skeleton_switcher 4、skeleton_shapes 4、skeleton.dart 2、skeleton_reveal 1、launch_entrance 1）。繪製內部：`fontSize ?? 14` 回退、Offset／Rect 與快照透明度運算，不是設計值。
- shared/widgets/book/default_book_cover.dart：43 行，插畫配色與幾何比例。配色約 30 色，依段：月光 `F4E3B5`、日光 `FFF7E0`；夜空 `7A3B5E` `5E3572` `3B326E` `233C63` `17414F` `0F2C35`；白天 `A3C9EA` `C3DCEC` `E2E8CF` `F6E9A6` `F9DE6E`；墨色與山色 `2E4A6B` `6E6A3C` `3E648C` `5F7F4A`；另有混色係數與半徑比（0.12、2.4、3）。
- features/reader 非視覺 37 行：content_re_segmenter（雜湊、位元運算）、metrics_disk_cache（二進位格式）、text_view/layout 與 paragraph 的測量寬度與預設黑色、viewport_commands（捲動距離 220、0.46）、session/reader_location（上下文半徑 48）、text_touch（字元邊界 ±2）、chapter_text_window、tts segmenter、selection_source_text、text_geometry。
- 未掃描：`reader/layout/reader_layout_constants.dart` 以外的閱讀器排版常數、`AppMotion` 動畫數值。
- 限制：只抓同一行有字面量的寫法；多行 `EdgeInsets.fromLTRB(` 的數字若分行，可能漏抓。

**拿不準（需另查）**：`app_bottom_sheet.dart:284-286` 用 Flutter 的 48 當頂部內距，與 `AppGlass.sheetHeaderHeight`（60）是否對應同一列。附錄 B 的元件名稱大多依檔名與該行屬性推得，「推測」已標出。