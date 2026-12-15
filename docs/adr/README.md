# 架構決定（ADR）索引

一份 ADR 記一個定案：為什麼這樣定、考慮過什麼、否決了什麼、後果是什麼。使用者說「(adr)」或「寫進 ADR」就是要寫一份。要推翻就改寫或另寫一份取代，並在被取代的那份開頭標上「已由 ADR xxxx 取代」，留著它自己的理由；整份內容併進另一份的，刪掉舊的，歷史留在 git。檔名 `NNNN-slug.md`，編號不重複（CI 會檢查）。缺號不補，新的一份用目前最大號 +1。新增後把它加進下面的索引（推送前與 CI 都會檢查）。

## 原則：怎麼取捨

| ADR | 一句話 |
|---|---|
| [0023](0023-optimize-for-smoothness-not-waiting-time.md) | 流暢與動畫完整優先，等待時間其次 |
| [0018](0018-animations-never-share-frames-with-heavy-work.md) | 動畫播放時不跑會佔住主執行緒的工作，寧可內容晚一點出現 |
| [0029](0029-no-dropped-frames-in-transitions-and-reveals.md) | 轉場與骨架換場不掉幀：用時間換流暢、工作拆小分攤到更多格，與六個做法 |
| [0036](0036-three-rules-for-smooth-animation.md) | 動畫流不流暢的三條標準：點下去那一幀可以重、預留停頓可以跑重工作、動畫中每一幀在 8.3ms 內（電腦 4.2ms）；使用者在手機上感覺得到才修 |
| [0037](0037-smoothness-strategy-per-scene.md) | 每種場景用定好的流暢策略（靜止時準備、只播不做事、等靜止再放、每幀限量、只平移裁切）；掉幀是畫面在變時超過上限 |
| [0022](0022-glass-moves-content-fades.md) | 一個元件的進出場只做一件事：玻璃只動、內容只淡，最後一幀等於靜止 |
| [0009](0009-no-explanatory-copy-in-ui.md) | 介面不放解釋性文案（卡片外的小字與說明的位置見 0076） |
| [0030](0030-settings-hierarchy-and-option-inventory.md) | 設定的分級規則與全部選項的去留 |
| [0059](0059-menus-show-every-item.md) | 選單與頁首的項目一律畫出，不能用的灰掉、不寫原因；設定頁依賴開關的子設定照舊隱藏 |

## 開 App 與載入

| ADR | 一句話 |
|---|---|
| [0017](0017-launch-straight-to-shelf.md) | 開 App 不放開場畫面，系統啟動畫面只有書架底色 |
| [0025](0025-launch-entrance-and-skeletons-grow-in.md) | 開 App 先只有底色再進場；骨架出現也照骨架換場 |
| [0031](0031-launch-reveal-crossfades-two-still-pictures.md) | 開 App 書架換場是兩張定格畫面的交叉淡換：用時間與記憶體換流暢與穩定（準備書架的時機已由 0035 改到呼吸前） |
| [0035](0035-launch-prepares-shelf-before-breathing.md) | 開 App 在骨架長完、呼吸之前就建好書架並拍好兩張定格畫面；定格畫面用一般的畫法拍 |
| [0024](0024-skeleton-drawn-from-last-screen.md) | 骨架照上次的畫面畫，骨架換場由左而右 |
| [0041](0041-skeleton-breath-shared-gradient.md) | 骨架呼吸的漸層每個骨架每幀一道，形狀照舊各自畫；否決整個骨架蓋遮罩與開 App 整段定格畫面 |
| [0016](0016-reader-skeleton-from-the-real-page.md) | 閱讀器的正文骨架照一頁真正的行畫 |
| [0061](0061-comic-preload-follows-the-text-reader.md) | 漫畫預載照文字閱讀器：前後各 2 話的圖片清單、畫面上下各 3000 點的圖先解碼，範圍外放掉；解碼好的圖自己管、不用 Flutter 圖片快取；CBZ 記住每張的位置直接讀 |

## 介面與動畫

| ADR | 一句話 |
|---|---|
| [0011](0011-no-large-titles.md) | 頁首一律置中小標題，不用大標題 |
| [0012](0012-no-cover-expand-book-open.md) | 從書架開書不做封面放大轉場 |
| [0015](0015-my-tab-rows-are-navigation-only.md) | 「我的」分頁只放入口，不放開關 |
| [0020](0020-chosen-transition-everywhere.md) | 選定的換頁動畫用在每一種換頁，拖曳返回與點分頁也一樣 |
| [0021](0021-covers-are-plain-images.md) | 封面只畫圖片，不做成像一本書 |
| [0040](0040-day-and-night-styles-pure-black.md) | 淺色、深色各選一個風格，正文可另選，深色預設純黑（可關），風格精簡成六種 |
| [0079](0079-shelf-merged-list-is-an-option.md) | 書架「列表併成一面」是「整理」選單的一般選項，預設關、跟著同步（使用者點名要選） |
| [0092](0092-shelf-groups.md) | 書架分組照 Legado 的位元分組：整理→分組切換與管理，長按或多選加入；全面同步帶分組名稱、順序與書的歸屬 |
| [0090](0090-clear-cache.md) | 清除快取只清可以重新產生的封面、發現頁、閱讀排版與一次性暫存；書架、進度、下載內容、登入與同步資料不動，入口在「關於夜讀」 |

## 正文排版

| ADR | 一句話 |
|---|---|
| [0007](0007-latin-runs-snap-to-half-cells.md) | 英數字段補到半格，emoji 佔一格 |
| [0019](0019-justify-by-spreading-residual-into-letter-spacing.md) | 左右對齊把湊不滿一格的空隙攤進字距 |
| [0026](0026-kinsoku-spreads-into-the-pulled-line.md) | 換行做避頭尾，被拉字的那一行把空隙攤進字距（取代 0005） |
| [0073](0073-repair-source-paragraph-breaks.md) | 正文排版前修復有明確線索的錯誤換行，保留真正的段落邊界 |
| [0078](0078-per-book-re-segment.md) | 每本書可以打開「重新分段」（預設關），照 Legado 重排正文：長段用固定亂數拆、英文空格留著、插圖是邊界 |
| [0084](0084-replace-rules-match-the-displayed-script.md) | 正文先轉繁簡再套替換規則（同 Legado），規則照字面與轉成顯示的寫法各比一次、替換成的字照字面放；選字「隱藏」「替換」照畫面上的字建規則 |
| [0006](0006-tap-page-turn-scrolls-one-screen.md) | 點擊翻頁就是捲動一屏，不做分頁模式（已由 0100 取代） |
| [0100](0100-reader-page-flip-snapshots.md) | 正文保留連續捲動，翻頁改拍視口雙頁快照播仿真（預設）或覆蓋動畫 |
| [0043](0043-reader-weight-title-and-info-size-are-settings.md) | 正文粗細、章節標題粗細與對齊、頁首頁尾字級是閱讀設定（使用者點名要調） |
| [0045](0045-fonts-downloaded-on-pick.md) | 正文與介面字型可選（系統、思源宋體、霞鶩文楷），選了才下載、核對 SHA-256；英數字照舊用系統字型 |
| [0074](0074-tab-bar-look-is-a-setting.md) | 主頁分頁列與搜尋鈕的樣子是外觀設定：撐滿、置中、置中加大搜尋鈕、撐滿加高四選一（使用者點名要選） |
| [0075](0075-one-spacing-symmetric-and-header-mask.md) | 間距上下一樣、一頁一種間距（14）；頁首遮罩是實色加 14 淡出，頁首固定不藏 |
| [0076](0076-no-small-text-outside-cards.md) | 卡片外不放小字：標籤拿掉、資料放進卡片第一列粗字、說明收成一列開面板、動作是卡片最後一列 |
| [0077](0077-layer-contrast-is-a-setting.md) | 層次對比做成外觀設定：一個「對比」四段，分層差距乘倍數，調高是離底色更遠 |

## 書源與下載

| ADR | 一句話 |
|---|---|
| [0032](0032-epub-read-as-text-converted-on-import.md) | EPUB 匯入時轉成純文字，之後照 TXT 讀；目錄太粗時照 TXT 的章名規則再切（插圖已由 0050 改成留下） |
| [0050](0050-text-illustrations.md) | 網路書與 EPUB 的插圖存的時候一律留下，「顯示插圖」開了才夾在文字中間顯示，預設關；圖不算字 |
| [0028](0028-source-work-in-a-source-isolate.md) | 書源工作在常駐的書源 isolate 執行；Cookie 與限流留在主 isolate（條數已由 0034 改成四條） |
| [0034](0034-rule-js-waits-synchronously.md) | 規則 JS 等網路時整條書源 isolate 停住、拿到的就是結果，和 Legado 一樣；書源 isolate 開四條，網路 isolate 替它們做要等的事 |
| [0008](0008-shelf-books-download-whole-book.md) | 書架上的網路書整本下載，不限網路、沒有開關 |
| [0055](0055-audiobook-player.md) | 有聲書另做播放器：進度記毫秒、音訊手動下載（0008 的例外）、和朗讀共用一個系統播放控制 |
| [0038](0038-source-login-in-the-foreground.md) | 書源照 Legado 登入（網頁登入與書源的表單），只在使用者打開的登入頁裡進行，背景從不等人；「需要登入」「需要在網頁驗證」是狀態不是壞掉，閱讀器在失敗處給登入與前往驗證的路 |
| [0039](0039-multi-device-sync.md) | 多台手機同步：Google 雲端硬碟或 WebDAV 都能用，每筆資料各自比時間合併、刪除也同步；備份與同步都帶登入資料（什麼時候同步已由 0046 改寫） |
| [0046](0046-daily-sync-is-progress-only.md) | 日常只同步閱讀進度，其他資料按「立即全面同步」才同步、期間鎖住 App；合併計算在背景 isolate |
| [0042](0042-bookmarks-follow-the-book-not-the-source.md) | 書籤跟著書名加作者、不跟書源，位置和閱讀進度同一套（章名＋第幾個字＋錨點）；換源跟著搬、同步與備份都帶 |
| [0044](0044-highlights-mark-content.md) | 標註記畫到的字與顏色、樣子，位置與跟著書走的方式同書籤；從選字選單「⋮」畫，點了換顏色、寫備忘或刪除，可匯出 Markdown |
| [0085](0085-per-book-reverse-toc.md) | 每本書可以反轉目錄（閱讀器「更多」，預設關，同 Legado）：存著的目錄整個翻過來、之後抓的也照翻，進度、書籤、標註跟著同一章；換源帶著開關、同步時另一台一起翻；本地書灰掉 |
| [0052](0052-comic-reader.md) | 漫畫另做條漫閱讀器（照 Mihon、只直向捲動），整本自動下載、章節存成 CBZ，本地漫畫每章一個原檔指紋 |
| [0033](0033-cloudflare-checks-pass-in-a-hidden-browser.md) | Cloudflare 檢查由看不到的瀏覽器自動通過，要真人勾選的網站當成不能用；書源校驗在同樣環境的 worker 執行 |
| [0051](0051-source-kinds-follow-the-source-type.md) | 書源分成小說、漫畫、有聲，只看類型欄位：匯入照名稱字樣補判、校驗照正文改，手動也能改；漫畫、有聲源留著不停用，影視、文件照舊可刪（補判看哪些欄位、聚合源與影視已由 0056 改寫） |
| [0053](0053-same-title-different-kind-is-a-different-book.md) | 同名不同類是不同的書：書的類別照書源寫，認書的鍵在漫畫、有聲前加類別，換源只列同一類，書源改了類型書跟著改（聚合源的例外見 0056） |
| [0056](0056-aggregate-sources-keep-their-type.md) | 聚合源照作者寫的類型，書各自的類別由規則寫；匯入字樣只看名稱、分組、網址；影視源匯入時記成類型 4；手動換源每一類都列聚合源 |
| [0062](0062-one-source-per-site-and-kind.md) | 同一個網站、同一類的書源只留一個：匯入後與書源管理每次讀清單時自動合併，書與正文搬到留下的那個；留哪一個只看會同步的欄位，另一台照書源搬家紀錄跟著併 |
| [0054](0054-ai-repairs-sources-with-the-users-own-key.md) | AI 修書源：使用者自備 OpenAI 相容金鑰（備份、同步都帶），AI 看網頁、邊改邊試抓，校驗通過才套用、留改前版本；沒金鑰用剪貼簿；一批先分診（網站不在了、搬家），每個網站問一次 AI，用量不設上限 |
| [0057](0057-no-paid-content.md) | 夜讀不接付費內容：不做購買；書源有付費章節就整個不用，校驗標成「付費」、建議刪除；付費章節不抓，目錄留著鎖頭、閱讀與換集時跳過 |
| [0058](0058-long-source-work-keeps-running-in-the-background.md) | 修復異常書源、單一書源的 AI 修復、校驗書源、AI 找書離開夜讀也繼續：自己寫的前景服務，一次一件，通知欄只放進度、不跳出；可以暫停與結束，被收掉算暫停，下次開 App 按繼續接著做 |
| [0060](0060-ai-finds-books-in-the-users-sources.md) | AI 找書：使用者描述想看的，AI 只用工具在使用者的書源裡搜、看詳情、讀章、看發現頁與書架，交出工具真的找到的書；深度每次選，迴圈與紀錄照 AI 修復，第四件背景工作，每次找書留著、進備份與全面同步 |
| [0063](0063-source-connections-skip-certificate-checks.md) | 連書源網站不驗憑證（書源請求、規則 JS、匯入、封面、書源用的瀏覽器），同 Legado；App 更新、同步、AI、字型照常驗，各用自己的連線 |
| [0064](0064-check-searches-an-impossible-word.md) | 書源校驗多搜一個不可能有的詞，前 5 本書名一樣就判「搜尋失效」、交 AI 修；搜不到、出錯、逾時算過；搜尋失敗不標記書源 |
| [0065](0065-ai-service-credential-persists-on-switch.md) | AI 服務切換主機時保留金鑰，刻意保留原本欄位，使用者自行核對新服務；舊憑證可能送到新主機 |
| [0066](0066-interface-language-follows-system-or-selection.md) | 介面語言三選一（跟隨系統／繁體／简体）：介面字照它轉，書的資料照閱讀偏好的繁簡轉換，使用者與書源寫的字照原文，句子裡夾著的名稱跟著句子；通知照介面語言；不同步、備份帶著 |
| [0067](0067-foreign-check-marks-are-dropped.md) | 校驗標記只由夜讀的校驗寫：Legado 這類別的 App 留下的失效分組與錯誤註解，進來時拿掉、當成還沒校驗過（有「異常」的照留）；校驗與清除校驗標記一起清；既有書源升級時整理一次 |
| [0068](0068-check-catches-chapters-cut-at-the-first-page.md) | 書源校驗抽查的文字正文第一頁有同一章下一頁的連結、之後沒再抓，判「正文失效」、交 AI 修；連結是目錄上的章、規則自己抓網頁、漫畫與有聲的不算 |
| [0069](0069-shelf-books-find-a-new-source-when-theirs-is-deleted.md) | 書架上的書，書源被刪掉時在背景自動換源一次：不分從哪裡刪，同類別、書名作者一樣、讀到的那章章名對得上才換，挑章數最多的；找不到維持原狀不再找；靜默，碰到別的背景工作就排隊（ADR 0058 的例外） |
| [0070](0070-search-can-move-to-the-background.md) | 搜尋中按「放到背景」：同一次搜尋成為第五件背景工作（ADR 0058），結果只留最近一次、每搜完一個書源附加存一行，看過才清；從沒帶關鍵字的入口打開搜尋頁接回它；送下一個書源前先等閱讀時的抓章 |
| [0071](0071-reader-drops-page-leftovers.md) | 網站轉貼分頁章節留在正文裡的頁碼、「本章未完」提示與換頁處的章名，讀的時候拿掉（Legado 交給書源）；不跟替換規則開關，已下載的章也乾淨；廣告不在範圍 |
| [0072](0072-source-requests-differ-from-legado.md) | 書源請求和 Legado 刻意不同的兩處：沒寫 User-Agent 時用當下的 Chrome 正式版（電腦版、`m.` 用手機版）；正文分頁抓到下一頁網址出現過或就是下一章為止（沒給下一章時查存著的目錄），另留 1000 頁上限 |
| [0080](0080-borrow-one-chapter-from-another-source.md) | 單章借源：從別的書源只借一章的正文，蓋進主書源這一章、不記借自哪裡（同 Legado）；使用者在借的書源目錄裡自己點章；重新取得本章、清除已下載、換源就換回或刪掉；自動補抓不蓋掉已存的正文；只做小說 |
| [0081](0081-unreachable-sources-are-cleanup-candidates.md) | 校驗判上游異常、校驗超時、網站失效與校驗中途出錯的書源建議移除（上游異常、超時、中途出錯照樣能交 AI 修）；搜尋、詳情、目錄、正文、發現失效的留著交 AI，修不好也不建議移除；需要登入、網頁驗證照舊 |
| [0082](0082-ai-creates-a-source-from-a-website.md) | AI 建立書源：貼網址（可填樣本書名），AI 用修書源同一套工具從空白寫出書源，整個通過校驗才加入；付費、要登入一看到就放棄；同網站已有書源先問；沒有 AI 服務不做剪貼簿；結果頁可分享 |
| [0083](0083-cover-on-leave-and-unlock-to-open.md) | 離開時一列四選一（不蓋／蓋住畫面／蓋住並解鎖才能打開／蓋住，離開 5 分鐘後要解鎖；iPhone 模糊、Android 系統不拍縮圖，用手機的指紋、臉或密碼）；夜讀自己打開的系統畫面與關螢幕不算離開；開 App 先解鎖再進場；不同步、不進備份；不做禁止截圖 |
| [0086](0086-add-to-bookshelf-links-are-untrusted.md) | 加入書架的連結是外來的：網址裡有規則 JS 或反斜線的不抓；網址選項只拿 `origin` 挑書源，其餘不送、存的網址不帶選項；註明的書源要和網址同主機或符合它的詳情頁網址規則，不然不抓 |
| [0087](0087-deliberate-differences-from-legado.md) | 幾處刻意和 Legado 不同：每個書源等 20 秒；插圖先取懶載入網址；換源面板抓到目錄才列、照速度排、每次重搜；閱讀時目錄缺頁先給抓到的；回應時間只信搜尋；書源程式有時間與記憶體上限；網路回應有大小上限；本地 EPUB 照常套替換規則 |
| [0088](0088-source-files-stay-in-their-own-folder.md) | 書源程式的檔案函式只碰得到暫存資料夾裡的 `source_files`（Legado 放行到上一層，夜讀那裡是設定與資料庫）；`downloadFile` 的 type 不准帶路徑；書源叫出的網頁只開 http、https，Android 關掉讀手機檔案 |
| [0089](0089-sources-keep-to-their-own-data-and-off-the-home-network.md) | 規則 JS 的 `cache.*` 碰不到書源的登入資料、書源變數與 jsLib（書源自己存的 `v_token` 照 Legado），`java.put` 各書源分開，備份格式不變、不加密；書源網址在本機或區域網路的才連得到區域網路，其他書源每個出口在連線那一層查過位址才連，被擋的寫原因、不重試 |
| [0091](0091-ai-suggests-replace-rules-from-a-selection.md) | 小說選字後用自己的 AI 服務找替換規則，從已存章節找相似例子並試套，預覽刪除內容並勾選後才存；網路小說限書源，本地小說限書名 |
| [0093](0093-hand-book-and-text-to-the-app.md) | 把書和文字交給夜讀的三個入口都在既有流程上接：書架貼書的網址照 ADR 0086 找書源、區域網路不碰；TXT、EPUB、書源 JSON 用夜讀開啟走現有匯入；分享或選字的第一行最多 100 字帶進搜尋（選字用夜讀自己的 MIME，網址也照搜） |
| [0094](0094-resource-limits.md) | 壓縮檔、本地書、同步檔、書源程式與網路回應都有上限：數字取實測最大值約十倍（讀進來還要膨脹的取小一點），碰到上限只讓那一件失敗並寫原因 |
| [0095](0095-image-book-search-does-not-auto-download.md) | 搜書（圖片或文字）自動加入書架，但這批書不整本自動下載：ADR 0008 的例外，只限這條路徑加入的書；其他入口照舊；手動下載可用 |
| [0096](0096-ai-agent-floating-entry.md) | AI Agent 用全 App 浮動按鈕，把既有 AI 能力整合成一個 Agent；核心閱讀不經模型、寫入先確認 |
| [0097](0097-ai-agent-p0-conversation-budget-and-storage.md) | Agent P0 底座：對話本機存 30 天、不同步、不進備份、可手動刪；對話 24 輪、技能任務維持 36 輪，上限沿用既有旋鈕 |
| [0098](0098-ai-agent-write-confirmation-and-animation-rhythm.md) | D1–D7 定案：寫入每次一張確認卡、差異很大才全部允許；動畫節奏沿用既有標準只補交叉引用 |
| [0099](0099-image-book-search-batch-search-limits.md) | 以圖／文字搜書批次搜尋：全局 24 並發、每本 8 秒硬預算、單源 1.5–4 秒逾時（第 1 波 3 秒）、前 40 快源 + 後 160 源分批、源熔斷、手動徹底搜 40 秒；自動加入與不自動下載不變 |

## 工程與流程

| ADR | 一句話 |
|---|---|
| [0049](0049-development-and-release-flow.md) | 開發與發布流程：分支、收尾與合併、審查、CI、測試版與正式版、版號 |
| [0001](0001-maintain-third-party-plugin-forks.md) | 自行維護 flutter_tts、flutter_js、file_picker、xpath_selector 四個 fork |
| [0002](0002-build-and-release-only-in-github-actions.md) | 建置與發布只在 GitHub Actions，tag 只由 CI 建立 |
| [0003](0003-android-arm64-only.md) | Android 只發布 arm64-v8a，iOS 只附未簽章 IPA |

## 已取代

| ADR | 取代它的 |
|---|---|
| [0005](0005-no-kinsoku-line-breaking.md) 正文換行不做避頭尾 | 0026 |
| [0013](0013-no-source-login-or-interactive-verification.md) 書源不支援登入與互動驗證 | 0038（背景工作不等人照本文） |
