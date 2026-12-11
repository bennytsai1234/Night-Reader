# 行為盤點 1：手勢與返回（Haiku，ab827341；主對話抽核 右滑分享、D2 屬實）

## 候選
- 通用統一｜左滑刪除四種後果：先問不可復原（替換規則 reader_replace_rule_page.dart:595-601；書源 source_manager_page.dart:1188-1192；書源分組 source_group_manage_page.dart:248）、立即刪可復原（書籤標註，已拍板）、立即刪加提示（下載 download_manager_page.dart:411-419）、立即刪無提示（不想看的 ai_find_avoid_page.dart:84-86）。（與行為 2 C3 同一件）
- 通用統一｜右滑語意：書源列右滑＝編輯（source_item_tile.dart:168-175，screens.md:57 已拍板）；書源分組列右滑＝分享（source_group_manage_page.dart:71-81）。
- 缺規範｜搜尋歷史長按直接跳刪除確認（search_history_view.dart:101、131-141），沒寫進規格。
- 通用統一｜書源管理兩個全選鈕語意不同（同行為 2 C10）。
- 通用統一｜大圖：封面大圖不能縮放、不能下拉關（book_detail_page.dart:1270-1295）；插圖大圖可縮放、下拉關（reader_illustration_viewer.dart:47-73）。
- 缺規範｜網格自訂排序不能拖（同行為 2 N5）。
- 拿不準｜拖曳排序起手：書架長按整卡、書源拖把手、分組與下載上移下移、替換規則置頂置底（同行為 2 C14）。
- 通用統一｜返回被擋時：備份頁跳「處理中，完成後才能離開」（backup_sync_page.dart:70-77）；進度框與書籍資訊儲存中靜默（full_sync_dialog.dart:18-20；bookshelf_page.dart:920-922；book_detail_page.dart:1471-1472）。
- 通用統一｜未存編輯的返回（同行為 3 C-01）。
- 缺規範｜閱讀器與漫畫左緣右拖開目錄（reader_side_panel.dart:75、245、315-337；comic_reader_page.dart:1303），motion.md:37 只寫不能右滑返回。
- 拿不準｜被擋的頁左緣拖曳完全不動，系統預測返回仍會跳提示（推測）。
- 拿不準｜閱讀器系統返回先收目錄、選字、選單；頁首返回鈕直接離開（reader_top_menu.dart:86-91）。
- 缺規範｜書架「再按一次退出」（main_page.dart:917-928）沒寫。
- 缺規範｜書架分頁 300ms 點兩下重讀書架（main_page.dart:480-483、846-851）沒寫。
- 通用統一｜下拉重新整理：書架流光不轉圈（已拍板 screens.md:11），發現書單一般轉圈（explore_show_page.dart:190-193）。
- 拿不準｜有聲書離開不問加入書架（文字與漫畫會問 reader_page_exit_coordinator.dart:71-90）。
- 拿不準｜列按下有 Android 點擊音（Feedback.forTap，ink_well／press_ink.dart:79），格（PressScale）沒有。
- 拿不準｜書源列校驗或匯入中點、長按、滑都靜默無效（source_manager_page.dart:953、985-995），列沒灰掉。

## 程式偏離已拍板規格（修程式或改規格）
- D1｜長按觸感不走 AppHaptics：列長按先 Feedback.forLongPress 再 AppHaptics.lift，可能連震兩次（bookshelf_book_tiles.dart:496-500；source_item_tile.dart:148-152；explore_page.dart:348-359；press_ink.dart:84-87）；motion.md:65 規定閱讀器以外一律經 AppHaptics。網格只有 lift。
- D2｜多選勾選觸感只有書架有（bookshelf_page.dart:255-257）；替換規則（reader_replace_rule_page.dart:163-167）與書源管理（source_manager_provider.dart:1034）沒有；motion.md:70 要求 select。
- D3｜替換規則長按開一般選單不是預覽（reader_replace_rule_page.dart:552）；components.md:78 長按項目用 showContextPreviewMenu。
- D4｜書源管理拖曳排序沒有 lift／snap（source_manager_page.dart:807-812）；motion.md:71-72 要求。

## 已拍板（摘）
換頁一種含拖曳返回 ADR 0020、motion.md:20-37；左緣 20 像素 motion.md:36；閱讀器不能右滑返回 motion.md:37；按壓回饋一種 motion.md；觸感三種 motion.md:65-72；書卡不設滑出（否決）；書架長按預覽 components.md:78；書源列點開編輯、右滑編輯 screens.md:57；替換規則 reader.md:49；書籤標註左滑可復原 reader.md:59；過去的找書長按刪除 screens.md:32；分組 screens.md:8；封面大圖 screens.md:26、ADR 0012；插圖 reader.md:18；選字 reader.md:53；九格 reader.md:43；加入書架？ reader.md:40；有聲書圓鈕 audiobook.md:30-32；漫畫點兩下 comics.md:10-11；快速捲軸 components.md:100。共約 40 條。
