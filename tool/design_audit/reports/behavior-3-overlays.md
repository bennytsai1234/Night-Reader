# 行為盤點 3：彈出層與面板（Haiku，ab827341；主對話抽核 C-09、C-07、C-11 屬實）

## 候選
- C-01 通用統一｜未存改動時返回／拖／點遮罩：書源編輯問「放棄？」（source_editor_page.dart:102-118）；編輯書籍資訊擋拖與點外、返回直接丟（book_detail_page.dart:1413-1420、1472）；分組加入移出（bookshelf_group_sheets.dart:38-44）、替換規則編輯（reader_replace_rule_editor_sheet.dart:46-56）、搜尋範圍（search_scope_sheet.dart:336-349）直接丟。
- C-02 缺規範｜「完成才套用」與「改了就存」並存無規則：完成才套用（搜尋範圍、分組加入移出、書籍資訊、替換規則編輯、AI 替換規則）；即時（搜尋結果篩選 search_page.dart:1056-1074、分組管理 bookshelf_group_sheets.dart:121-150、倍速、標註、外觀與排版）；搜尋範圍「全部書源」同一面板立即套用（search_scope_sheet.dart:157-159）。
- C-03 缺規範｜列裡選一個：外觀設定、AI 模型用彈出選單（appearance_settings_page.dart:265-285；ai_repair_settings_page.dart:155-171）；閱讀器頁首頁尾項目、點擊功能、設定編碼、字型用動作表（reader_settings_groups.dart:1065-1070、1180-1182；reader_menu_pages.dart:349-353；app_font_picker_row.dart:58-60）。
- C-04 缺規範｜「更多」：閱讀器、漫畫、下載音訊用動作表（reader_menu_pages.dart:89；comic_reader_page.dart:800；book_detail_page.dart:997）；有聲書、書籍詳情、書源編輯、書源管理、下載管理用彈出選單（audiobook_page.dart:308；book_detail_page.dart:739；source_editor_page.dart:542）。
- C-05 通用統一｜第二層返回鍵：選字「⋮」返回先回第一層（reader_text_view.dart:1302-1311）；彈出選單第二層返回直接全收（bookshelf_page.dart:535-575；glass_menu.dart:189-236）。
- C-06 通用統一｜「更多」去詳情：文字先滑出選單、返回滑回（reader_menu_pages.dart:449-486，reader.md:35 已拍板）；漫畫直接收、返回不回來（comic_reader_page.dart:835、841-849、982-1000）。
- C-07 通用統一｜開目錄：文字不收選單（reader_page.dart:827；reader_bottom_menu.dart:431-434）；漫畫收（comic_reader_page.dart:621-624）。
- C-08 通用統一｜選單開著滑正文：文字收選單（reader_page_shell.dart:1376-1385）；漫畫不收（comic_strip_view.dart:654-669、758-764）。
- C-09 通用統一｜空白送出：靜默關閉（貼上書的網址 bookshelf_page.dart:986；從網址匯入 :1020）；欄位下提示（分組名、書源匯入、除錯、AI 數量、數字輸入）；框內文字（下載範圍 book_detail_page.dart:1134）；不檢查（不想看的、模型名）。
- C-10 拿不準｜不想看的「修改成空＝刪掉」無確認（ai_find_avoid_page.dart:33-60）。
- C-11 通用統一｜鍵盤完成鍵：原生輸入框送出（bookshelf_page.dart:966-976；number_stepper_row.dart:561-565）；提示框 AlertTextField 沒有 onSubmitted，只收鍵盤（app_dialogs.dart:588-608）。
- C-12 拿不準｜書源匯入提示框不自動開鍵盤（source_manager_page.dart:1371-1378）。
- C-13 缺規範｜進度框能否取消：同步可；設定編碼、本地書匯入、本地漫畫匯入不行（reader_menu_pages.dart:368-376；bookshelf_page.dart:918-935、1585-1600）。
- C-14 遺留修正｜showAppDialog 用 Flutter DialogRoute 預設 150ms easeOut 整塊淡（popup_routes.dart:242-282），其他提示框 200ms（app_dialogs.dart:218-225）；不在 AppMotion 表。
- C-15 缺規範｜底部面板拖收門檻用 Flutter 預設（一半或 700px/s），換頁返回用 Telegram 20%。
- C-16 遺留修正（拿不準）｜搜尋範圍是唯一可拖展開、沒把手、自排標題的面板（search_scope_sheet.dart:46-50、144-149）。
- C-17 通用統一｜面板避鍵盤四種寫法（app_bottom_sheet.dart:70-76；reader_highlight_sheet.dart:81-86；search_page.dart:1017-1019；ReaderSheetScaffold 不避）。
- C-18 缺規範｜選單勾選項點了就收、面板開關不收：程式一致但沒寫。
- C-19 遺留修正（文件與 ADR）｜設定編碼只給本地 TXT（同設計盤點已知衝突）。
- C-20 拿不準｜面板裡錯誤用 SnackBar 可能被蓋住（reader_replace_rule_editor_sheet.dart:198-216 vs book_detail_page.dart:1103 註解）。
- C-21 拿不準｜文字閱讀器音量鍵攔截沒看紙（reader_page.dart:676-683），漫畫有（comic_reader_page.dart:1177-1185）。
- C-22 通用統一｜彈出選單遮罩讀屏名寫死「關閉選單」不轉簡體（glass_menu.dart:219）。
- C-23 通用統一（結構）｜ReaderSheetScaffold 與 AppBottomSheet 兩套面板骨架。

## 拿不準（需實機）
U-1 搜尋範圍拖到 50% 以下；U-2 漫畫更多→詳情是否疊動畫；U-3 文字目錄開著時選單是否可見；U-4 紙蓋著按音量鍵；U-8 showAppDialog 模糊時序；U-9 面板拖收門檻要不要照 Telegram；U-10 本地匯入要不要能取消。

## 已拍板（摘）
ADR 0059、0020（面板不套換頁）、0022、0095／rhythm.md:77-82（面板開收時長）、components.md:81（第二層同處開）、:90（動作表取消卡）、:82、86、89；reader.md:34、35、45、46、50、59、40；screens.md:157-159；comics.md:11；玻璃預設實色 components.md:9。
