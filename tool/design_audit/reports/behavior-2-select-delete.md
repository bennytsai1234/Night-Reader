# 行為盤點 2：選取、排序、刪除、取消與確認框（Haiku，ab827341；主對話抽核 C1、C5 屬實）

## 候選
- C1 通用統一｜移出書架與刪除 N 本書同一件事：單本「把《書名》移出書架？」按「移出」只本地書標無法復原（bookshelf_page.dart:1527-1535；book_detail_page.dart:866-874）；批次「刪除 N 本書？」按「刪除」一律標無法復原（bookshelf_page.dart:1665-1676）。
- C2 通用統一｜列表＋自訂排序時長按書卡沒有選單（拖曳取代），移出書架、加入分組、詳情都進不去；網格照開選單（bookshelf_page.dart:1200、1254 vs 1338-1341）；DESIGN.md:56 要求移出走長按選單。
- C3 缺規範｜滑動刪除沒判準：先問（替換規則 reader_replace_rule_page.dart:529-541、595-606；書源 source_manager_page.dart:1005-1008、1188-1201；分組 source_group_manage_page.dart:92-95）、立即刪加復原（書籤標註，已拍板 ADR 0044）、立即刪不復原（下載任務 download_manager_page.dart:310-322；不想看的 ai_find_avoid_page.dart:76-87；登入標頭 source_login_page.dart:652-659）。
- C4 通用統一｜單本刪完沒提示（書源 source_manager_page.dart:1200；替換規則 reader_replace_rule_page.dart:198-206；分組 bookshelf_group_sheets.dart:216-221；發現 explore_page.dart:562-568；搜尋紀錄 search_history_view.dart:135-142），批次有提示，書架單本有「已移出書架」。
- C5 遺留修正｜「刪除 N 個書源？」修復結果頁刪除在左、取消在右且自組提示框（source_repair_page.dart:571-580），書源管理取消在左（source_manager_page.dart:1210-1216）。
- C6 通用統一｜登入頁「刪除登入標頭」立即刪、「清除登入資料」先問，兩者都清 Cookie（source_login_page.dart:652-667）；編輯器「清除 Cookie」不問（source_editor_page.dart:417-424）。
- C7 缺規範｜按鈕順序通則沒寫：確認框取消在左、選項型提示框取消在最後（app_dialogs.dart:295-325；各處見原報告）。
- C8 通用統一｜結果提示收尾字「關閉」8、「知道了」3、「好」1；同檔混用 book_detail_page.dart:1343 vs 1466。
- C9 缺規範＋通用統一｜停到一半：背景工作「結束→正在結束…」（background_work.dart:14-17）vs 前景進度框「取消→正在停下…」（full_sync_dialog.dart:30；local_book_sync_dialog.dart:80；bookshelf_import_flow.dart:44）；components.md:80 與 screens.md:159 各寫一種。
- C10 缺規範｜書源管理頁首「全選／全不選」與底部「全選→反選」並存（select_action_bar.dart:91-99），screens.md:57 寫底部是全選。
- C11 通用統一｜零選取頁首：書架「已選 0 本」（bookshelf_page.dart:401）、書源「選取書源」（source_manager_page.dart:453）、替換規則「選取規則」（reader_replace_rule_page.dart:410）；「已選擇 N 本」（bookshelf_page.dart:1128）與「已選 N 本」並存。
- C12 通用統一（方向待定）｜批次完成：書架離開多選（bookshelf_page.dart:1097、1682），書源與替換規則留著（source_manager_page.dart:242、464；reader_replace_rule_page.dart:620-626）。
- C13 缺規範｜排序記法：書架存偏好並同步（bookshelf_logic_mixin.dart:32-37、302-311），書源管理與搜尋結果只在記憶體（source_manager_provider.dart:388-390、891-893；search_provider.dart:143）。
- C14 缺規範（書架拖曳可能是特色）｜改順序四種做法：書架長按拖曳（只列表，bookshelf_page.dart:1143-1152）、書源多選把手拖曳＋置頂置底、替換規則只置頂置底、分組與下載上移下移（bookshelf_group_sheets.dart:137-145；download_manager_page.dart:355-363）。
- C15 缺規範＋通用統一｜未存改動離開：書源編輯器問（source_editor_page.dart:104-115）、替換規則編輯與書籍資訊編輯直接丟（reader_replace_rule_editor_sheet.dart:44-60；book_detail_page.dart:1415-1420、1472）、登入表單自動存（source_login_page.dart:359-377）。
- C16 通用統一｜「清空」（search_history_view.dart:162）vs「清除」（其他）。
- C17 遺留修正（文件）｜ADR 0030:64 寫排序 5 種，程式與 screens.md:7 是 6 種（bookshelf_provider_base.dart:17-25）。

## 拿不準
N1 兩種找書進度框取消行為不同（association_dialog_helper.dart:44-72 vs bookshelf_import_flow.dart:27-44）；N2 同步本地書會刪雲端卻不標危險（local_book_sync_dialog.dart:49-54、147-160）；N3 還原備份覆蓋不標無法復原、覆蓋書源卻標；N4 反選保留與否；N5 網格自訂排序沒拖曳入口（bookshelf_page.dart:1300-1310）；N6 清除選中書源的校驗標記不問；N7 書架批次檢查更新不能取消；N8 App 更新取消下載未查；N9 書源多選兩個數字；N10 下載「清除已完成」不問不提示；N11 書籍資訊編輯面板下拉能否關。

## 已拍板（摘）
提示框結構 components.md:82-84；無法復原名單 components.md:85；返回跳出的再按返回離開 components.md:86；選單灰掉 ADR 0059；多選頁首 components.md:44、50；書籤標註立即刪加復原 ADR 0044；刪書源不復原 ADR 0069；結束不問留已做 ADR 0058、0070；同步可取消 ADR 0046、0039；清快取 ADR 0090；篩選分組不存 screens.md:7；移出走長按選單 DESIGN.md:56；登入標頭照 Legado ADR 0038；選項型取消最後 screens.md:86、98、107、125、reader.md:40。共 28 項，全文在子對話。
