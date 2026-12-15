# UX 摩擦盤點：只列出、沒做預設修法的項目

2026-12-12 上機走過書架、搜尋與發現、書籍詳情與目錄、文字閱讀器、「我的」各設定頁、書源管理，找到 58 筆；其中 33 筆已修（#783，輸入框送出、可點範圍、滑開的列與復原、改到一半離開、小手勢），下面 25 筆只列出：多半已有 ADR 或設計文件拍板（不翻案）、要先設計、或信心不足。要動哪一筆先看它的「已拍板」。更早的行為不一致清單在 `docs/proposals/baseline-interaction.md`。

#783 後續的點擊範圍以 44 為準。#790 留下的目錄圓鈕、搜尋小字鈕與膠囊、朗讀最右一格色票已補齊，見 `docs/proposals/baseline-interaction.md`。

## shelf-02｜勾了分組沒按「完成」就收起面板，勾的全部默默不算

- 類別：防呆
- 預期：勾了的東西不該說丟就丟；要嘛收起就算數，要嘛勾的時候就已經生效。
- 實際：面板收起後再開，勾選全部回到沒勾（影片），沒有任何提示；新增的分組本身卻已經建好（建分組是立刻生效、勾選要等按「完成」），兩種寫入時機混在同一個面板裡。要加分組必須特地按右上「完成」。
- 預設修法：單本長按的「加入分組」改成勾一下就寫入（取消勾就是移出，本來就能復原），拿掉「完成」；多選的「加入分組」維持按「完成」才寫（一次加到很多本）。改前：勾了沒按完成就收起，勾選消失；改後：單本勾了就算數，收起不丟東西。
- 已拍板：有（`docs/design/screens.md` 書架「分組」：「右上『完成』才寫」；`docs/design/components.md`「表單用底部面板」把加入或移出分組列為底部面板表單）；舊清單已列：`baseline-interaction.md`「確認與離開」第 1 筆。要動得先改 screens.md 的那句，所以只列出，不當預設修法。
- 程式位置：lib/features/bookshelf/widgets/bookshelf_group_sheets.dart:300-323（`_toggle`、`_save`，只改本地 `_selected`，`_save` 才寫入）、:344-350（「完成」鈕）

## shelf-03｜管理分組：長按一列想拖動換順序，跳出的是同一份點一下就有的選單

- 類別：手勢容錯
- 預期：清單裡長按拖動換順序是大多數 App 的做法（書架列表自己也是長按拖）。
- 實際：長按開出「重新命名／上移／下移／刪除分組」選單，跟點一下開的是同一份（影片）；換順序只能開選單按「上移」「下移」，一次一格，分組多的時候要重複開關選單。長按與點一下做同一件事，等於長按沒有用。
- 預設修法：長按一列開始拖動換順序（拖完直接存），點一下照舊開選單；選單裡的「上移」「下移」留著當讀屏與備用的路。改前長按只是重複開選單、挪一格要開一次選單；改後長按拖到位。
- 已拍板：有（ADR 0092「上移／下移調整順序」、`docs/design/screens.md` 書架「分組」「點一列開選單重新命名、上移、下移、刪除」）——只列出，不當預設修法；要改得先改 ADR 0092 與 screens.md。
- 程式位置：lib/features/bookshelf/widgets/bookshelf_group_sheets.dart:93-100（`onTap` 與 `onLongPress` 都呼叫 `_showGroupMenu`）、:163-166（上移、下移）；書架列表拖曳用的是 lib/features/bookshelf/bookshelf_page.dart:1144、1193（`ReorderableListView` 加 `ReorderableDelayedDragStartListener`），可共用。

## search-05｜搜尋範圍選了分組或書源，沒按「確定」就返回，全部白選

- 類別：防呆
- 預期：勾的東西不會說丟就丟；或右上「確定」之外有明確提示。
- 實際：再開時勾選全沒了（影片）；而左上「全部書源」按下去立刻生效並關面板，同一個面板裡兩種寫入時機。
- 預設修法：維持舊清單的做法列出，不當預設；若要動，預設是勾選放進頁首膠囊的草稿、返回時不丟。
- 已拍板：有。`docs/design/components.md`「表單用底部面板」與 `screens.md` 搜尋範圍「右上確定才套用」；舊清單已列（`baseline-interaction.md`「確認與離開」）。只列出。
- 程式位置：lib/features/search/widgets/search_scope_sheet.dart:157-159（全部書源立即套用）、:336-349（`_onConfirm`）

## search-09｜搜尋框是多行輸入框，外接鍵盤的 Enter 會換行而不是搜尋（信心低）

- 類別：預期行為
- 預期：Enter 送出搜尋。
- 實際：欄位裡多了一個換行（截圖 clips/search-09-newline.png，字變成「斗破」換行）。程式上 `expands: true` 加 `maxLines: null` 讓欄位是多行；手機軟鍵盤有明確指定「搜尋」鍵，可能不受影響，這台的輸入法看不到所以沒驗證。
- 預設修法：搜尋框改成單行（`maxLines: 1`，仍撐滿膠囊高度用 `expands` 以外的寫法）或 Enter 當送出；先在真輸入法確認有沒有影響再動。
- 已拍板：沒有。
- 程式位置：lib/shared/widgets/lists/search_field.dart:58-62（`textInputAction: search` 加 `expands: true`、`maxLines: null`）

## search-10｜搜尋結果的書卡長按沒有選單，跟點一下一樣打開詳情

- 類別：預期行為
- 預期：書架的書卡長按有選單；這裡長按至少不該是「開頁」。
- 實際：長按的結果和點一下一樣進書籍詳情，沒有選單。因為點一下已開頁，這條不造成損失，只是長按沒有用。
- 預設修法：不動（沒有需要放進選單的動作；若硬做會新增功能）。列為觀察：長按等同點一下，不改。
- 已拍板：沒有。
- 程式位置：lib/features/search/widgets/search_result_item.dart:102-103（`InkWell onTap: _open`，沒有 `onLongPress`）

## search-11｜搜尋框下方「搜尋」膠囊，能不能用鍵盤送出取代

- 類別：可拿掉的按鈕
- 已拍板：規格有這顆膠囊（`screens.md` 頁首膠囊），只列出。
- 程式位置：lib/features/search/widgets/search_app_bar.dart:~190

## search-12｜搜完全部書源後誤按返回，整份結果與一分多鐘的搜尋全部作廢

- 類別：防呆
- 預期：剛搜完的結果再進來還在。
- 實際：沒有按「放到背景」的搜尋，離開搜尋頁就整個取消；做完之後離開，結果也清掉。要再等約 90 秒。
- 預設修法：已拍板，只列出，不當預設。
- 已拍板：有。ADR 0070「沒按的搜尋照舊：被整頁蓋住時暫停送出、關頁就取消」「做完而且在搜尋頁上看過、離開搜尋頁之後才刪」。
- 程式位置：原因未查（照 ADR 0070 設計）

## detail-07｜在詳情頁把網路書移出書架，確認後整頁自己關掉；加入書架卻是留在原頁

- 類別：預期行為（信心低）
- 預期：加入與移出是一對，移出後也留在這一頁，按鈕變回「加入書架」，點錯了馬上能加回去。
- 實際：移出後提示「已移出書架」，同時整個詳情頁被關掉、回到上一頁的書單（影片）；想反悔得重新找這本書、重新進詳情。
- 預設修法：網路書移出後留在詳情頁、按鈕換回「加入書架」；本地書（原檔已刪、頁面已無意義）照舊關頁。改前移出就被踢回上一頁；改後留在原頁、一鍵加回。
- 已拍板：沒有（`docs/design/components.md`「選單與提示」只規定移出前要問；沒有寫移出後去哪）
- 程式位置：lib/features/book_detail/book_detail_page.dart:881-884（成功後 `Navigator.of(context).pop()` 不分本地、網路）

## reader-06｜選字選單「⋮」展開後底下的「←」鈕，系統返回就能做到同一件事

- 類別：可拿掉的按鈕
- 預期：往上一層退，大家習慣按返回。
- 實際：「←」把選單收回第一層；系統返回鍵（或手勢）本來就先收回第一層（`reader.md`「選字」寫明）。
- 預設修法：維持現狀（保留）。
- 已拍板：有（`docs/design/reader.md`「選字」：子選單開著時返回鍵先收回第一層；沒寫這顆鈕要不要畫）
- 程式位置：lib/features/reader/text_view/overlay/reader_text_selection_layer.dart:728-735（說明）、:831-836（「⋮」展開後換成 `Icons.arrow_back` 的返回鍵）、lib/features/reader/text_view/reader_text_view.dart:1302-1311（返回先回第一層）

## reader-07｜「更多」「設定編碼」等底部動作表的「取消」，點外面或系統返回就能做到同一件事

- 類別：可拿掉的按鈕
- 預期：點動作表外面、按返回就是取消。
- 實際：點上面遮罩（走到 `遮罩` 節點）、系統返回都能收起，「取消」卡做的是同一件事。
- 預設修法：維持現狀（保留）。
- 已拍板：有（`docs/design/components.md`「選單與提示」：「底部動作表用 `showAppActionSheet`，加獨立的『取消』卡」）——只列出，不翻案。
- 程式位置：lib/shared/widgets/popups/（`showAppActionSheet`）

## mine-04｜閱讀紀錄的「統計｜書籤｜標註」只能點上面三個小鈕，內容區左右滑不會換

- 類別：手勢容錯
- 預期：分段上方的內容左右滑換到隔壁一段，是多數 App 的做法。
- 實際：滑了沒有反應（影片）；只能點頂端 125×32dp 的分段（高度同 reader-04）。把握不大：書籤列左滑本來就是「刪除」，內容區再接左右滑會和它打架。
- 預設修法：不改，只列出（改前、改後都一樣）；若要做要先定書籤列左滑和換分段怎麼分。
- 已拍板：沒有；ADR 0076 與 `components.md` 沒寫分段內容能不能滑動
- 程式位置：lib/features/bookmarks/bookmarks_page.dart:437-448（`GlassSegmented` 只 `setState` 切 `_tab`，內容是 `switch (_tab)`，沒有 PageView）

## mine-08｜同步空間 → WebDAV 填到一半返回，網址、帳號、密碼全丟

- 類別：防呆（低）
- 預期：還沒連上就離開，內容不存；要不要留是取捨。
- 實際：直接丟，沒有提示。
- 預設修法：不改，只列出（連得上才存是 ADR 0039 的設計；網址帳號不是長文，重填成本低）。
- 已拍板：有（ADR 0039「連得上才存起來」）。只列出。
- 程式位置：lib/features/settings/webdav_settings_page.dart:60-64（欄位在頁面 dispose 時丟掉）

## mine-09｜各種面板與提示框的「✕」「取消」「我已閱讀並知曉」，點外面或系統返回都能收

- 類別：可拿掉的按鈕
- 預期：這些都能點外面或按返回收起。
- 實際：確實都能（影片同 reader-07；面板往下拉在基準版沒反應，是 sheet-00 不列）。
- 預設修法：保留。
- 已拍板：✕ 預設保留；動作表「取消」見 reader-07；提示框單鍵「我已閱讀並知曉」是免責聲明要讀者明確表示（`components.md` 提示框），只列出。
- 程式位置：原因未查（元件在 `AppBottomSheet`、`showAppConfirm`、動作表共用，沒逐個對行號）

## mine-10｜多選模式右上的「完成」，系統返回一樣能退出多選

- 類別：可拿掉的按鈕
- 預期：返回鍵退出多選。
- 實際：返回確實退出，「完成」做同一件事。
- 預設修法：保留。直覺動作：系統返回；拿掉後畫面少了：右上的明確出口；讀屏：保留「完成」；預設：保留。
- 已拍板：有（`components.md` 多選：左「全選」、右「完成」）。只列出。
- 程式位置：lib/features/reader/features/replace_rule/reader_replace_rule_page.dart（多選頁首，原因未查行號）

## mine-11｜各設定頁頂端的按鈕與卡片裡的「恢復預設」：沒有可以拿掉的

- 類別：可拿掉的按鈕
- 預期：沒有哪個動作能用大家都懂的手勢取代。
- 實際：「恢復預設」是破壞性的整卡重設，不該靠手勢；頁首的「＋」「更多」「匯出」都是唯一入口。
- 預設修法：全部保留；「恢復預設」的問題見 mine-01。
- 已拍板：有（ADR 0076 恢復預設是卡片最後一列、預設值時灰掉）。只列出。
- 程式位置：lib/features/reader/features/settings/reader_settings_groups.dart:1013-1031（`_ResetRow`）

## source-06｜長按選單、多選「⋯」裡灰掉的項目不說為什麼

- 類別：預期行為
- 預期：灰的項目點了提示一句原因，或原因寫在項目上。
- 實際：灰著點不動，沒有任何文字；要自己猜「登入」是因為書源沒填登入網址、「連續選取」是要選兩個以上。
- 預設修法：不動選單；灰項目的原因寫成項目下一行小字（如「這個書源沒有登入網址」「要選兩個以上」）。
- 已拍板：有（`docs/design/screens.md:56、:60`「登入只有有登入網址的書源能按」「連續選取（選了兩個以上才能按）」；ADR 0059 選單每個項目都顯示）。只列出，不放進預設修法。
- 程式位置：`lib/features/source_manager/widgets/select_action_bar.dart:140-149`

## source-07｜書源編輯的「儲存」藏在「⋯」選單裡，要點兩下

- 類別：預期行為
- 預期：改完看得到儲存。
- 實際：要先點「⋯」再點儲存；改到一半返回會跳「放棄這次的修改？」（有擋住，不會丟）。儲存成功會回清單，空網址會提示「請輸入書源網址」並跳到基礎分頁（回饋好）。
- 預設修法：保留現狀。
- 已拍板：有（`docs/design/screens.md:67`「頁首右邊只有『更多』，第一層：儲存…」；`docs/design/components.md` 選單與提示的離開確認）。只列出。
- 程式位置：`lib/features/source_manager/source_editor_page.dart:105-116、:524`

## source-08｜「分組與篩選」第二層有約 37 列，「管理分組」在最底要捲過去；第二層按返回整個選單收掉

- 類別：預期行為
- 預期：第二層返回回第一層。
- 實際：返回整組收掉（已在裝置上確認）。
- 預設修法：保留長列；返回的部分舊清單已列，不另改。
- 已拍板：長列有（`docs/design/screens.md:60`「分組管理入口在『分組與篩選』最底下」）；返回收整組「舊清單已列」（`docs/proposals/baseline-interaction.md`，`lib/shared/widgets/glass/glass_menu.dart:189-236`）。只列出。
- 程式位置：`lib/features/source_manager/widgets/source_manager_menus.dart:60-70`、`glass_menu.dart:189-236`

## source-09｜登入頁「刪除登入標頭」一按就清，旁邊「清除登入資料」卻要先問

- 類別：防呆
- 預期：同樣紅字的兩個清除行為一樣。
- 實際：標頭一按就清（有「已刪除登入標頭」提示、不能復原、不問），登入資料會問。
- 預設修法：不加確認框；清掉後提示加「復原」。
- 已拍板：舊清單已列（`docs/proposals/baseline-interaction.md`，`lib/features/source_login/source_login_page.dart:652-667`）；登入標頭照 Legado 為已拍板（ADR 0038）。只列出。
- 程式位置：`lib/features/source_login/source_login_page.dart:652-667`

## source-10｜書源編輯「清除 Cookie」不問就清

- 類別：防呆
- 已拍板：舊清單已列（`docs/proposals/baseline-interaction.md`，`lib/features/source_manager/source_editor_page.dart:417-424`）；沒有新資訊，不另寫修法。

## source-11｜「網路匯入」輸入框不自動對焦

- 類別：預期行為
- 已拍板：舊清單已列（`docs/proposals/baseline-interaction.md`，`lib/features/source_manager/source_manager_page.dart:1371-1378`）。

## source-12｜長按選單、對話框、匯入預覽面板的「取消／✕」和點外面、系統返回重複（可拿掉的按鈕？）

- 類別：可拿掉的按鈕
- 已拍板：有（`docs/design/components.md` 選單與提示）。只列出。
- 程式位置：`lib/features/source_manager/ai_repair/ai_repair_page.dart:55`、`lib/features/source_manager/widgets/import_preview_sheet.dart`

## source-13｜多選頁首「完成」和系統返回、底部「反選／全選」重複（可拿掉的按鈕？）

- 類別：可拿掉的按鈕
- 已拍板：「全選／反選」舊清單已列（`lib/features/source_manager/widgets/select_action_bar.dart:91-99`）。
- 程式位置：`lib/features/source_manager/source_manager_page.dart` `_buildHeaderBar`

## source-14｜AI 修復（複製給 AI）結果頁：「結束」紅字、一按就結束，返回也等於結束

- 類別：預期行為
- 預期：貼到一半返回會被攔。
- 實際：貼好的 JSON 還沒套用時按結束或返回，內容直接丟。
- 預設修法：保留現狀。
- 已拍板：有（ADR 0058 結束不問；`ai_repair_page.dart:69` 註解「剪貼簿要使用者來回貼，留在這一頁：返回等於結束」）。只列出。
- 程式位置：`lib/features/source_manager/ai_repair/ai_repair_page.dart:69、:103`

## source-15｜登入頁「在網站登入」按返回回到編輯頁，不是回到登入表單

- 類別：預期行為（只讀程式，沒在裝置上走完網站登入）
- 預期：回到剛才的登入頁。
- 實際：程式用取代的方式換頁，返回回到上一層（書源編輯頁或清單）。
- 預設修法：改成一般推入，返回回登入頁；改前返回掉兩層、改後回原頁。
- 已拍板：沒有（ADR 0038 登入走前景，沒寫返回落點）；原因已查、行為未在裝置驗證。
- 程式位置：`lib/features/source_login/source_login_page.dart:446`（`pushReplacement`）
