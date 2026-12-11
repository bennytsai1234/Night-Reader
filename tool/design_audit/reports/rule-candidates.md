# 規範違規候選（Haiku 唯讀探勘，2026-12-11，beta 5ca08142；主對話抽核 3 筆屬實）

## 摘要
- R1 置中轉圈／說明句：無整頁置中轉圈；拿不準 comic_chapter_transition.dart:265（換章分隔載入中置中轉圈，傾向違規）、cover_header.dart:76（書籍詳情初始化條狀進度，應是骨架）、explore_show_page.dart:256（預設大小轉圈）。說明句拿不準：association_dialog_helper.dart:192、local_book_sync_dialog.dart:148。
- R2 頁首：無 AppBar。違規候選 ai_find_page.dart:396-397（紀錄檢視時頁首右鈕整顆不畫）。
- R3 選單一律畫出：違規候選 reader_menu_pages.dart:132（設定編碼只在本地 TXT；docs/design/reader.md:35 寫只有本地 TXT → 規格與 ADR 0059 衝突）、ai_repair_settings_page.dart:248（同修書源只在 find）、search_page.dart:939-944（失敗書源面板頁首重試失敗只在有失敗時）。拿不準：search_page.dart:712-718、reader_chapters_drawer.dart:520-535（無書籤時分段列整列不畫、匯出鈕條件）、source_manager_dialogs.dart:40-50、502-516、change_source_sheet.dart:553、comic_page_view.dart:219-285。
- R4 換頁：全部走 AppPageTransitionsBuilder（custom_app_theme.dart:123），符合。
- R5 彈出層：全走共用；SnackBar 141 處各自 ScaffoldMessenger，無共用函式（拿不準）。
- R6 觸控範圍：reader_chapters_drawer.dart:499、:532 IconButton compact → 40；reader_highlight_sheet.dart:224 色票 30 無加大；change_source_sheet.dart:556-557 文字鈕 shrinkWrap。未讀 GestureDetector/InkWell：features 31、shared 16（改由元件數據量）。
- R7 框線：拿不準 comic_chapter_transition.dart:233（提示條 1px 框）、reader_settings_groups.dart:1140（九格中央框）、reader_settings_sheets.dart:237／reader_highlight_sheet.dart:233／reader_tts_sheet.dart:376／comic_paper_tint_row.dart:123（色票未選 1px 框；appearance.md:53 只說圓形色票）、selection_circle.dart 外框 1.5。例外：書架角標髮絲邊（screens.md:11）、風格卡選中框（appearance.md:53）。
- R8 字：違規候選 comic_reader_page.dart:1428（卡片外組標題「深色時的紙色」；comics.md:25 仍寫 → 規格與 ADR 0076 衝突）。拿不準：update_dialog.dart:225、book_detail_page.dart:1324/1336、download_manager_page.dart:447、comic_reader_page.dart:1231、reader_menu_sheet.dart:91、ai_replace_rule_sheet.dart:396。
- R9 同類多種寫法：書源列表骨架 3 份（source_list_skeleton.dart:87、explore_skeletons.dart:19、search_scope_sheet.dart:354）；書列骨架 2 份（explore_skeletons.dart:206、bookshelf_skeleton.dart:153）；錯誤狀態自製 4 處（comic_page_view.dart:219、comic_reader_page.dart:1204、comic_chapter_transition.dart:293、reader_source_remedy.dart:100；AppStateView 只 17 檔用）；空狀態自製 search_scope_sheet.dart:199；膠囊標籤自製 5 處（book_info_header.dart:314、explore_book_item.dart:215、source_item_tile.dart:458/645、search_page.dart:666）；勾選 Material Checkbox（ai_replace_rule_sheet.dart:299）對 SelectionCircle；下載頁圓形狀態圖示（download_manager_page.dart:905）對列首 29 方塊。

## 規格與 ADR 互相衝突（要使用者裁定）
1. 設定編碼只給本地 TXT：reader.md:35 vs ADR 0059。
2. 漫畫「深色時的紙色」卡片外組標題：comics.md:25 vs ADR 0076。
