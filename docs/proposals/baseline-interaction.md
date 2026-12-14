# 產品基線盤點：操作與元件行為

同一個意圖（點、長按、滑、拖、返回、選取、排序、刪除、取消、確認、提示、載入、載入中再按）在各頁怎麼操作、給什麼回饋，各頁之間一不一樣。只看行為；長相（顏色、字級、圓角、間距）歸設計語言盤點的看板。只列不修，每一筆由使用者分類後才動。

## 檔頭

- **讀的版本**：`beta` 的 `ab827341`，下面的「檔案:行號」都是這個提交、相對於 `lib/`。
- **怎麼查的**：四份唯讀探勘各查一塊（手勢與返回；選取、排序、刪除、取消與確認框；彈出層與面板；提示、載入、錯誤與重複按），主對話每份抽核 2–3 筆對過原始碼。行為只讀程式推得，沒有上機；要上機才分得出的列在「拿不準」。
- **分類**：每筆給一個建議分類，使用者在看板上改。
  - **特色保留**：夜讀刻意、獨有的做法。
  - **通用統一**：成熟的通用做法，全 App 應該一致。
  - **遺留修正**：同一件事好幾種做法、又沒有紀錄說為什麼。
  - **缺規範補上**：程式在做、`docs/design/` 與 ADR 沒寫。
- 已有 ADR、寫在 `DESIGN.md`「否決過的方向」或 `docs/design/` 的標「已拍板」，不列成候選，只在最後一節列出處。出現次數多不等於特色。

## 最值得先定的六件

1. **左滑刪除的後果沒有判準**：同一個手勢，有的先問且不能復原、有的立即刪加「復原」、有的立即刪加提示、有的立即刪什麼都不說（「刪除」第 1 筆）。
2. **改到一半離開會怎樣**：書源編輯問「放棄？」，編輯書籍資訊擋點外與下拉卻放返回，替換規則編輯、分組勾選、搜尋範圍直接丟（「確認與離開」第 1 筆）。
3. **同一件事兩種說法**：單本「移出書架」與批次「刪除 N 本書」是同一段刪除，字、按鈕與「無法復原」標示都不同（「刪除」第 2 筆）。
4. **文字閱讀器與漫畫閱讀器的選單行為不同**：開目錄收不收選單、滑動收不收、「更多」去詳情回來後選單回不回來（「閱讀器」三筆）。
5. **提示訊息排隊**：大多數底部提示不先收舊的，新的要等舊的收掉（最多 4 秒）；進行中到結果，規格要淡換，只有書架單本檢查更新照做（「提示」前兩筆）。
6. **觸感與規格不符**：列的長按先發系統震動再發 App 的觸感，可能連震兩次；多選勾選與書源拖曳排序沒有規格要的觸感（「程式偏離已拍板規格」）。

## 刪除

- **通用統一**｜左滑刪除四種後果：先問、不能復原（替換規則 `features/reader/features/replace_rule/reader_replace_rule_page.dart:529-541、595-606`；書源 `features/source_manager/source_manager_page.dart:1005-1008、1188-1201`；書源分組 `features/source_manager/source_group_manage_page.dart:92-95、248`）；立即刪加復原（書籤、標註，已拍板）；立即刪加提示、不能復原（下載任務 `features/downloads/download_manager_page.dart:310-322、411-428`）；立即刪、無提示（不想看的 `features/search/ai_find/ai_find_avoid_page.dart:76-87`；登入標頭 `features/source_login/source_login_page.dart:652-659`）。可選的原則：能復原的一律立即刪加「復原」，不能復原的一律先問。
- **通用統一**｜移出書架與刪除 N 本書：單本「把《書名》移出書架？」按「移出」，只有本地書標無法復原（`features/bookshelf/bookshelf_page.dart:1527-1535`；`features/book_detail/book_detail_page.dart:866-874`）；批次「刪除 N 本書？」按「刪除」，一律標無法復原、網路書也標（`bookshelf_page.dart:1665-1676`）；兩者走同一段刪除。
- **通用統一**｜刪完的提示：單筆刪書源、替換規則、分組、發現頁書源、搜尋紀錄沒有提示（`source_manager_page.dart:1200`；`reader_replace_rule_page.dart:198-206`；`features/bookshelf/widgets/bookshelf_group_sheets.dart:216-221`；`features/explore/explore_page.dart:562-568`；`features/search/widgets/search_history_view.dart:135-142`），批次都有「已刪除 N 個」；單本移出書架有「已移出書架」但不帶書名，同頁的開關提示帶書名（`bookshelf_page.dart:1515、1542`）。
- **通用統一**｜登入頁兩個紅字清除都清網站 Cookie，「刪除登入標頭」不問、「清除登入資料」先問（`source_login_page.dart:652-667`）；書源編輯的「清除 Cookie」也不問（`features/source_manager/source_editor_page.dart:417-424`）。
- **遺留修正**｜「刪除 N 個書源？」兩處排法不同：修復結果頁刪除在左、取消在右，自己組提示框（`features/source_manager/ai_repair/source_repair_page.dart:571-580`）；書源管理取消在左（`source_manager_page.dart:1210-1216`）。
- **通用統一**｜「全部清掉」的動詞：搜尋紀錄用「清空」（`search_history_view.dart:162`），其他都用「清除」。
- **缺規範補上**｜搜尋歷史長按直接跳刪除確認（`search_history_view.dart:101、131-141`），規格只寫了過去的找書。

## 選取與排序

- **通用統一**｜零選取的頁首：書架「已選 0 本」（`bookshelf_page.dart:401`）、書源「選取書源」（`source_manager_page.dart:453`）、替換規則「選取規則」（`reader_replace_rule_page.dart:410`）；書架批次時另有「已選擇 N 本」（`bookshelf_page.dart:1128`）。
- **通用統一**（方向待定）｜批次做完：書架離開多選（`bookshelf_page.dart:1097、1682`），書源與替換規則留在多選（`source_manager_page.dart:242、464`；`reader_replace_rule_page.dart:620-626`）。
- **缺規範補上**｜書源管理頁首「全選／全不選」與底部「全選→反選」並存（`features/source_manager/widgets/select_action_bar.dart:91-99`），`docs/design/screens.md` 寫底部是全選；反選照 Legado。
- **缺規範補上**｜排序記不記：書架存偏好並同步（`features/bookshelf/provider/bookshelf_logic_mixin.dart:32-37、302-311`），書源管理與搜尋結果只在這次（`features/source_manager/source_manager_provider.dart:388-390、891-893`；`features/search/search_provider.dart:143`）；規格只寫了書架的篩選與分組。
- **缺規範補上**（書架拖曳可能是特色）｜改順序四種做法：書架長按整卡拖（只有列表，`bookshelf_page.dart:1143-1152`）、書源多選時拖把手加置頂置底、替換規則只有置頂置底、分組與下載上移下移（`bookshelf_group_sheets.dart:137-145`；`download_manager_page.dart:355-363`）。
- **通用統一**｜列表加自訂排序時長按書卡不開選單（拖曳取代），移出書架、加入分組、書籍詳情都進不去；網格照開選單但不能拖（`bookshelf_page.dart:1200、1254、1300-1310、1338-1341`）；`DESIGN.md` 要求移出書架走長按選單。

## 確認與離開

- **通用統一**｜改到一半離開：書源編輯問「放棄這次的修改？」（`source_editor_page.dart:102-118、524-527`）；編輯書籍資訊點外與下拉不關、返回直接丟，和它自己的註解矛盾（`book_detail_page.dart:1413-1420、1472`）；替換規則編輯、分組加入移出、搜尋範圍直接丟（`features/reader/features/replace_rule/reader_replace_rule_editor_sheet.dart:46-56`；`bookshelf_group_sheets.dart:38-44`；`features/search/widgets/search_scope_sheet.dart:336-349`）；登入表單離開就存（已拍板）。
- **缺規範補上**｜按完成才套用與改了就存並存，規格沒寫哪一類用哪種：完成才套用（搜尋範圍、分組加入移出、書籍資訊、替換規則編輯、AI 替換規則）；即時（搜尋結果篩選 `features/search/search_page.dart:1056-1074`、分組管理 `bookshelf_group_sheets.dart:121-150`、倍速、標註、外觀與排版）；搜尋範圍的「全部書源」在同一個面板裡立即套用（`search_scope_sheet.dart:157-159`）。
- **缺規範補上**｜按鈕順序沒有通則：確認框取消在左、選項型提示框取消在最後（`shared/widgets/popups/app_dialogs.dart:295-325`），規格只在個別畫面寫了。
- **通用統一**｜只告知結果的提示框收尾字：「關閉」8 處、「知道了」3 處、「好」1 處，同一檔也混用（`book_detail_page.dart:1343` 對 `:1466`）。
- **通用統一**｜返回被擋時：備份頁跳「處理中，完成後才能離開」（`features/settings/backup_sync_page.dart:70-77`）；進度框與書籍資訊儲存中完全不理（`features/settings/full_sync_dialog.dart:18-20`；`bookshelf_page.dart:920-922`；`book_detail_page.dart:1471-1472`）。
- **缺規範補上**｜進度框能不能取消：同步可以；設定編碼、本地書匯入、本地漫畫匯入不行（`features/reader/screen/reader_menu_pages.dart:368-376`；`bookshelf_page.dart:918-935、1585-1600`）。
- **缺規範補上**（並通用統一）｜停到一半的字：背景工作「結束→正在結束…」（`core/background_work/background_work.dart:14-17`），前景進度框「取消→正在停下…」（`full_sync_dialog.dart:30`；`features/settings/local_book_sync_dialog.dart:80`；`features/bookshelf/bookshelf_import_flow.dart:44`）；`components.md` 與 `screens.md` 各寫一種。

## 輸入框

- **通用統一**｜空白送出：「貼上書的網址」「從網址匯入書架」直接關、沒有回饋（`bookshelf_page.dart:986、1020`）；分組名、書源匯入、除錯、AI 數量、數字輸入在欄位下提示不關；下載範圍寫在框內（`book_detail_page.dart:1134`）；不想看的、模型名不檢查。
- **通用統一**｜鍵盤完成鍵：一般輸入框按了會送出（`bookshelf_page.dart:966-976`；`shared/widgets/lists/number_stepper_row.dart:561-565`），提示框裡的輸入框只收鍵盤（`app_dialogs.dart:588-608` 沒有送出參數）。
- **拿不準**｜不想看的「改成空＝刪掉」不問（`ai_find_avoid_page.dart:33-60`）；書源匯入提示框不自動開鍵盤，可能是多行貼上刻意的（`source_manager_page.dart:1371-1378`）。

## 彈出層與面板

- **缺規範補上**｜從一組選項挑一個：外觀設定、AI 模型用彈出選單（`features/settings/appearance_settings_page.dart:265-285`；`features/source_manager/ai_repair/ai_repair_settings_page.dart:155-171`），閱讀器頁首頁尾項目、點擊功能、設定編碼、字型用動作表（`features/reader/features/settings/reader_settings_groups.dart:1065-1070、1180-1182`；`shared/widgets/lists/app_font_picker_row.dart:58-60`）。
- **缺規範補上**｜「更多」：閱讀器、漫畫用動作表（`reader_menu_pages.dart:89`；`features/comic_reader/comic_reader_page.dart:800`），有聲書、書籍詳情、書源編輯、書源管理、下載管理用彈出選單（`features/audiobook/audiobook_page.dart:308`；`book_detail_page.dart:739`；`source_editor_page.dart:542`）；規格只寫了閱讀器。
- **通用統一**｜第二層的返回：選字「⋮」按返回先回第一層（`features/reader/text_view/reader_text_view.dart:1302-1311`），彈出選單的第二層按返回整組收起（`bookshelf_page.dart:535-575`；`shared/widgets/glass/glass_menu.dart:189-236`）。
- **缺規範補上**｜選單裡的勾選項點了就收、面板裡的開關不收：程式一致，規格沒寫。
- **缺規範補上**｜底部面板往下拖收起的門檻用 Flutter 預設（剩不到一半或甩 700 px/s），拖曳返回用 Telegram 的 20%。
- **遺留修正**｜數字輸入與更新提示的淡入是 Flutter 預設 150ms，其他提示框 200ms，不在動畫節奏表上（`shared/widgets/popups/popup_routes.dart:242-282`；`app_dialogs.dart:218-225`）。
- **遺留修正**（拿不準）｜搜尋範圍是唯一能往上拖展開、沒有把手、自己排標題的面板（`search_scope_sheet.dart:46-50、144-149`）。
- **通用統一**｜面板讓鍵盤四種寫法（`shared/widgets/popups/app_bottom_sheet.dart:70-76`；`features/reader/features/highlight/reader_highlight_sheet.dart:81-86`；`search_page.dart:1017-1019`；閱讀器面板不讓）；閱讀器面板與一般面板是兩套骨架。
- **通用統一**｜彈出選單遮罩的讀屏名稱寫死「關閉選單」，簡體介面時不轉（`glass_menu.dart:219`）。

## 閱讀器

- **通用統一**｜開目錄：文字閱讀器不收選單（`features/reader/screen/reader_page.dart:827`），漫畫收（`comic_reader_page.dart:621-624`）。
- **通用統一**｜選單開著時滑動：文字閱讀器收選單（`features/reader/screen/reader_page_shell.dart:1376-1385`），漫畫不收（`features/comic_reader/comic_strip_view.dart:654-669、758-764`）。
- **通用統一**｜「更多」去詳情或設定：文字閱讀器先滑出選單、返回後滑回（已拍板），漫畫直接收、回來不回來（`comic_reader_page.dart:835、841-849、982-1000`）。
- **缺規範補上**｜閱讀器與漫畫的左緣右拖是拉出目錄（`features/reader/screen/reader_side_panel.dart:75、245、315-337`；`comic_reader_page.dart:1303`），其他頁是返回；規格只寫了不能右滑返回。
- **拿不準**｜系統返回先收目錄、選字、選單，頁首返回鈕直接離開（`features/reader/features/menu/reader_top_menu.dart:86-91`）；有聲書離開不問「加入書架？」，文字與漫畫會問（`features/reader/use_cases/coordinators/reader_page_exit_coordinator.dart:71-90`）。

## 手勢

- **通用統一**｜往右滑：書源列是編輯（已拍板），書源分組列是分享（`source_group_manage_page.dart:71-81`）。
- **通用統一**｜看大圖：封面大圖不能縮放、不能下拉關（`book_detail_page.dart:1270-1295`），插圖大圖可以（`features/reader/features/illustration/reader_illustration_viewer.dart:47-73`）。
- **通用統一**｜下拉重新整理：書架在背景檢查、不轉圈，標題保持靜止（已拍板）；發現的書單一般轉圈（`features/explore/explore_show_page.dart:190-193`）；其他列表沒有下拉。
- **缺規範補上**｜書架第一層按返回「再按一次退出」（`features/home/main_page.dart:917-928`）；書架分頁 300ms 內點兩下重讀書架（`main_page.dart:480-483、846-851`）。
- **拿不準**｜被擋的頁左緣拖曳完全不動，系統預測返回仍會跳提示（推測）；列按下有 Android 的點擊音、格沒有（`shared/widgets/lists/press_ink.dart:79`）；書源列在校驗或匯入中點、長按、滑都沒反應，列也沒灰（`source_manager_page.dart:953、985-995`）。

## 提示、載入與錯誤

- **遺留修正**｜進行中到結果：規格要同一條提示淡換，只有書架單本檢查更新照做（`bookshelf_page.dart:1443-1480`）；閱讀器「重新取得本章」收起再開（`features/reader/screen/reader_source_remedy.dart:366-370`）；批次與書籍詳情用工具列字或按鈕字，結果另跳一條。
- **遺留修正**｜提示排隊：大多數底部提示不先收舊的，新的排在後面等舊的收掉（`bookshelf_page.dart` 19 次只收 2 次；`reader_replace_rule_page.dart`、`source_manager_dialogs.dart`、`association_dialog_helper.dart` 等都沒收）；只有少數先收舊的。
- **遺留修正**｜失敗提示沒照「某某失敗：白話原因」或沒寫日誌：「建立備份失敗」（`backup_sync_page.dart:202`）、「儲存失敗，請稍後再試」（`source_editor_page.dart:374`）、朗讀設定（`features/settings/tts_settings_page.dart:114、140、236`）、「設定編碼失敗」（`reader_menu_pages.dart:402`）、「複製連結失敗」（`features/about/external_url_launcher.dart:51`）；書源管理的匯入、分組排序失敗同格式但不寫日誌（`source_manager_page.dart:1426、1483`）。
- **遺留修正**｜開源許可證載入失敗沒有重試、沒有原因（`features/about/licenses_page.dart:66-70`），ADR 0009 要求留重試。
- **通用統一**｜錯誤畫面的主按鈕：9 處「重試」、閱讀統計「重新載入」（`features/bookmarks/reading_stats_view.dart:205`）；按了寫「重新載入中…」只有兩處。錯誤畫面有 4 處沒走共用的狀態畫面（`features/comic_reader/comic_page_view.dart:219`、`comic_reader_page.dart:1204`、`features/comic_reader/comic_chapter_transition.dart:293`、`reader_source_remedy.dart:100`）。
- **通用統一**｜成功與複製的用詞：「已複製至剪貼簿」「已複製連結」「已複製錯誤詳情」「已複製完整日誌至剪貼簿」「已複製校驗診斷」「已複製音訊網址」；匯出「書架已匯出」與「已建立匯出檔案」。
- **缺規範補上**｜「跳過去」的提示三處都 6 秒（`reader_page.dart:342`；`comic_reader_page.dart:698`；`audiobook_page.dart:131`），規格寫預設 4 秒、沒寫例外。
- **缺規範補上**｜另一件事在跑時再按：按鈕停用 12 處、靜默不理 11 處、跳「正在換源，請稍候」（`features/book_detail/book_detail_provider.dart:874、930`）；送出鈕換「儲存中…」這類字只在部分頁面。
- **缺規範補上**｜開頁入口（書卡、繼續閱讀、發現分類、搜尋結果）沒有防連點（`bookshelf_page.dart:1649`；`book_detail_page.dart:1369`；`explore_page.dart:435`；`features/search/widgets/search_result_item.dart:85`），會不會推兩頁要上機看。
- **缺規範補上**｜權限被拒只有封面選圖一處提示、沒有去設定的路（`features/book_detail/change_cover_sheet.dart:77`）。
- **通用統一**｜同一個「檢查更新」三種進行中：書架單本用提示、批次用工具列字、書籍詳情用按鈕字（`bookshelf_page.dart:1450、1125-1127`；`book_detail_page.dart:746`），範圍不同可能是刻意的。

## 已知、沿用設計語言盤點的

- 選單或頁首的鈕條件不符時整個藏起來、不是灰掉（`search_page.dart:939-944`；`features/search/ai_find/ai_find_page.dart:396`；`ai_repair_settings_page.dart:248`；`reader_menu_pages.dart:132`）。其中「設定編碼只給本地 TXT」是 `docs/design/reader.md` 與 ADR 0059 互相衝突，要使用者裁定。
- 底部提示 141 處各自呼叫、沒有共用函式；骨架有好幾份（書源列表 3 份、書列 2 份）。
- 可點範圍不足，要動版面才補得到 44：書籍詳情目錄列的圓鈕 34、兩顆之間隔 6，各自只到 40 寬（`features/book_detail/widgets/book_info_toc_bar.dart`）；搜尋頁提示條與進度列的小字鈕（`PlainTextAction(small: true)`）28 高、結果工具列的膠囊 34 高，那一排上下留的空間不夠補（膠囊在橫向捲動列裡，上 8 下 4，`features/search/search_page.dart`）；朗讀面板高亮色票最右邊那格的右側在卡片內距裡，只有 37 寬（`features/reader/features/tts/reader_tts_sheet.dart`，要把內距移進那一欄、骨架一起改）。
- 按下去縮小的比例有五種（預設 0.92，另有 0.9、0.95、0.96、0.97）。

## 程式偏離已拍板規格

規格寫了、程式沒照做。修程式或改規格，由使用者定。

- **長按連震兩次**：`docs/design/motion.md` 規定閱讀器以外的觸感一律經 App 的觸感；列的長按先發系統的長按震動、預覽選單再發一次「拿起」（`features/bookshelf/widgets/bookshelf_book_tiles.dart:496-500`；`features/source_manager/widgets/source_item_tile.dart:148-152`；`explore_page.dart:348-359`；`press_ink.dart:84-87`），網格書卡只有一次。
- **多選勾選沒有觸感**：規格要求勾選時輕震，只有書架有（`bookshelf_page.dart:255-257`）；書源、替換規則、AI 替換規則沒有（`source_item_tile.dart:355`；`reader_replace_rule_page.dart:163-167`；`features/replace_rule/ai_replace_rule_sheet.dart:301`）。
- **書源拖曳排序沒有觸感**：規格要求拿起與放下各震一次，書架有、書源管理沒有（`source_manager_page.dart:807-812`）。
- **替換規則長按不是預覽選單**：規格要求長按項目用預覽選單，替換規則開一般選單（`reader_replace_rule_page.dart:552`）。
- **文件互相不一致**：ADR 0030 寫書架排序 5 種，程式與 `screens.md` 是 6 種（`features/bookshelf/provider/bookshelf_provider_base.dart:17-25`）。

## 拿不準（要上機或要產品判斷）

- 同步本地書的確認會刪雲端的書，卻不標危險、不寫無法復原（`local_book_sync_dialog.dart:49-54、147-160`）；還原備份會覆蓋同名項目也不標，覆蓋書源卻標。
- 貼網址找書與匯入書架名單兩種找書進度框，取消行為不同（`features/association/handlers/association_dialog_helper.dart:44-72`；`bookshelf_import_flow.dart:27-44`）。
- 書架批次檢查更新不能取消或暫停，其他長批次都能結束（`bookshelf_page.dart:858-902、1075-1098`）。
- 清除選中書源的校驗標記不問，清除全部會問（`features/source_manager/widgets/source_manager_dialogs.dart:333-353`）；下載「清除已完成」不問也不提示（`download_manager_page.dart:146-149`）。
- 搜尋範圍面板拖到 50% 以下會不會收；漫畫「更多」到書籍詳情會不會和換頁疊在一起；文字閱讀器目錄開著時選單看不看得到；紙蓋著時按音量鍵會不會翻頁（`reader_page.dart:676-683`）；面板裡用底部提示報錯會不會被蓋住（`reader_replace_rule_editor_sheet.dart:198-216`）。
- 閱讀器「同一句提示不重跳」只在閱讀器有（`reader_page.dart:938-942`）。

## 已拍板（不列候選）

照出處，不再提：選單與頁首的項目一律畫出（ADR 0059）；換頁動畫一種、含拖曳返回，面板與提示框不套（ADR 0020）；玻璃只動、內容只淡（ADR 0022）；面板開收時長（ADR 0095、`docs/design/rhythm.md`）；提示框的寫法、無法復原的範圍、按返回才跳出的「要離開嗎」再按返回就離開、表單裡的危險動作再確認（`docs/design/components.md`「選單與提示」）；書籤與標註立即刪加復原（ADR 0044）；刪書源不復原（ADR 0069）；長工作「結束」不問、已做的留著（ADR 0058、0070）；同步可取消、關不掉（ADR 0046、0039）；清除快取兩段說明（ADR 0090）；書架篩選與分組不存、書架下拉不轉圈、分組刪除先問（`screens.md`）；移出書架走長按選單、書卡不設滑出動作（`DESIGN.md`）；登入標頭照 Legado、登入表單離開就存（ADR 0038、`screens.md`）；閱讀器選單、「更多」、面板、選字、九格、加入書架？（`docs/design/reader.md`）；漫畫點兩下與選單（`docs/design/comics.md`）；收聽圓鈕的手勢（`docs/design/audiobook.md`）；觸感三種與按壓回饋一種（`motion.md`）。
