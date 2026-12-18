# 閱讀器離線轟炸

只查 `7adb1f5b3` 的邏輯。用淺色、固定字型、400 × 600、像素倍率 2.625、120 Hz 固定時鐘，每字排版成本各設 2、20 微秒。這些數字不代表某款裝置，也量不到實際掉幀。以下列出事前依據，未定義的行為保留觀察，不拿來判缺陷。

**共 6 類記錄。** 真人範圍可重現 1 類定位缺陷，建議優先修段首還原。合成急捲有 1 類跟手落差，另 1 類缺段誤報已修正。另有正文晚到、切換風格、重開後字行取整的 3 類觀察。每一幀的位置、段落和像素分開判讀，同一步可同時出現在多個欄位。

## 開跑前的預期

- **重開**。[閱讀器載入](../design/reader.md) 要求同版面記住離開那一頁。[定位測試](../../test/features/reader/text_view/chapter_delivery_test.dart#L138) 的 0.5 是邏輯像素，檢查跳遠再回來，後續重建則比對第一次定位後的畫面。另直接量原始畫面到第一次重開的段落上緣、繪製取整和像素，辨別是否每次累積。
- **急捲、甩出後再接住、快速反向、極長段、極短段、插圖、正文晚到**。依[既有離線驗收](../agents/perf-verification.md)與 [DESIGN](../../DESIGN.md#設計原則) 第 1、2 點，拖動跟隨手指，放手跟隨獨立的捲動物理軌跡，手指接住即停止。真手組容差一個實體像素。每幀與同位置停穩的畫面核對，檢查缺段、字行錯位與額外修正。只有手指移動每幀不超過 57 邏輯像素且路徑在螢幕內才列為真人參考。到書首尾須核對當幀範圍與首末段，還在等正文時分列。正文收到後多久必須接上沒有設計標準，另列[跨章測試](../../test/features/reader/text_view/chapter_delivery_test.dart#L38)的特定條件。插圖依 [ADR 0050](../adr/0050-text-illustrations.md) 獨占一塊，不能當成缺字。
- **慣性途中跳章、改字級、換淺色風格、改尺寸**。依[閱讀器載入](../design/reader.md)跳章與重排須蓋紙，舊正文在淡入期間保持舊版面，完成後落在目的章或對應文字。顏色切換不改排版。尺寸或字級變更後的逐像素位移、是否保留原慣性沒有標準，記錄錨點和範圍，不拿舊版面當理想圖。
- **自動捲動**。依 [ADR 0045](../adr/0045-fonts-downloaded-on-pick.md) 連續捲動，每秒走設定的螢幕高度比例，暫停時不捲，不補走暫停距離。
- **翻頁**。依 [ADR 0006](../adr/0006-tap-page-turn-scrolls-one-screen.md) 與[閱讀器選單](../design/reader.md#閱讀器選單)，連點的目標逐次累加，保留一行，不吸附行界。逐幀曲線沒有額外標準，量位移方向與落點。產品沒有獨立分頁模式。

## 重播方式

以下各指令在專案根目錄用 Git Bash 跑。每次寫入 `.local/reader-stress/<新目錄>/`。在同一台電腦、同套字型，各跑兩遍。只比 PNG、JSON、JSONL，排隊與執行耗時不參與判讀。下文幀號、章號、段號從 0 起算。

```bash
export READER_LIGHT_ONLY=1 FLUTTER_TEST_WALL=10m
for cost in 2 20; do
  export READER_FIXED_LAYOUT_COST=$cost
  bash tool/reader_stress/run.sh bombard
  bash tool/reader_stress/run.sh fling
  bash tool/reader_stress/run.sh ideal
done
```

- `bombard.json` 列出重開、操作中變更、手勢與翻頁的結果。旁邊的 `bombard/` 有原圖、各幀位置及範圍。只想重算判讀可用 `python -I -X utf8 tool/reader_stress/bombard.py <輸出目錄>/bombard`。
- `fling.json` 是一次完整甩動，`ideal-long-light.json` 是合成急捲。後者有位移不足時既有指令回傳 1。比對同位置的兩輪原圖可用 `python -I -X utf8 tool/reader_stress/quality.py <輸出目錄>/ideal-long-light --reference <輸出目錄>/ideal-long-light-ideal`。兩張圖相同只能說停到的位置畫對了，仍須看它離手指要求的位置有多遠。

## 調查清單

### 1. 段首重開後整頁往下移，建議優先處理

**缺陷，真人範圍。** 按[閱讀器載入](../design/reader.md)同版面要回到原頁。跑 `bombard` 看 `reopen.indent`。只拖 32 邏輯像素，停在章 3 字 7。離開前第一段上緣 310.626，重開變成 328.001，整頁下移 17.375 實體像素，字跡分別移動 17 或 18 像素（見第 6 類）。原工具只傳章、字與偏移，另一路先走進度保存、從記憶體書本的完整錨點重新開書，兩者同樣偏。再保存一次重開未累積。另在同段往後三行做同樣動作，扣掉繪製取整後位移為零。這是正文元件與進度保存的重播，沒有走書架、實體資料庫與同步。

- 原因在存取位置使用不同的框。[text_geometry.dart:343](../../lib/features/reader/text_view/geometry/text_geometry.dart#L343) 從行左端取縮排框的上緣 8.81383。[text_view_types.dart:728](../../lib/features/reader/text_view/core/text_view_types.dart#L728) 把縮排映到來源字 0，反向換算時[跳過縮排](../../lib/features/reader/text_view/core/text_view_types.dart#L707)。[還原](../../lib/features/reader/text_view/geometry/text_geometry.dart#L489) 使用正文第一字的上緣 2.26753。兩者差 6.54630 邏輯像素，正好等於扣掉[繪製取整](../../lib/features/reader/text_view/view/reader_scroll_view.dart#L89)後的偏移。沒有再次捲動時[沿用還原位置](../../lib/features/reader/text_view/reader_text_view.dart#L1172)，所以偏移不累積。
- 建議存取都從同一個來源字回查文字框，再算行內偏移。改動集中在上述幾何與文字映射，補有縮排、行首補白、舊進度及跨段定位測試。**中風險**，舊錨點無法單憑字號分辨當時量過哪個框，須驗證續讀、書籤、朗讀與跨裝置定位。
- **已修**（`fix/reader-reopen-indent`）：存位置改量存下那個字的框，和還原同一條路，還原端數字不變。[重現測試](../../test/features/reader/text_view/reopen_line_anchor_test.dart)以內建標點字型排段首「，改前段首與長段第一塊重開各差 8.064 邏輯像素，改後為 0。舊版存下的段首續讀位置重開時還會偏一次，捲動後重新存即正確，不做遷移。Linux 這台拖 32 時 `reopen.indent` 停在章名（字 0、偏移 32），沒到縮排行，推測是字型讓章名行高和 Windows 不同；臨時改拖 48 停在字 7，成本 2 改前邏輯位移 8.06400、字跡下移 20 或 21 像素，改後邏輯位移 0、字跡位移 -1 或 0。兩個成本照原距離改後各跑兩次 13 項全過，判讀與改前逐欄相同。

### 2. 到已排好正文的邊緣就少走，回捲還會等上一章的末段

**合成極端觸發，違反跟手標準，碰到當下邊緣後停止則符合既有捲動物理。** 依 [DESIGN 手感優先](../../DESIGN.md#設計原則)與[快滑驗收](../agents/perf-verification.md)。跑 `ideal` 看 `steps`。所有少走的步都剛好停在上一幀已知的捲動範圍邊緣，都還沒到書首或書尾。

- 每字 2 微秒有 19 步，第 200–218 步要求每步 1,500，實際只走 216–865.70 邏輯像素。
- 每字 20 微秒有 66 步。向前第 196–219 步有 24 步跟不上，其中 10 步完全停住。反向第 242–251 步有 10 步少走。第 349–380 步回捲每步要求 90，第一步只走 57，後面連續 31 步不動。此時最前面是章 1，章 0 尚未接上，第 381 步恢復。第 219 步雖只要求 48，前面連續 24 步都是 1,500，不能單獨算成人手重現。
- [排版排程](../../lib/features/reader/text_view/pump/layout_pump.dart#L195)按每幀預算交付。[接續規則](../../lib/features/reader/text_view/view/admission_controller.dart#L153)只接受相鄰且量好的段落，反向跨章先要知道上一章最後一塊在哪裡。[捲動範圍](../../lib/features/reader/text_view/view/block_sliver.dart#L112)取已交付的總高度，[捲動物理](../../lib/features/reader/text_view/view/reader_scroll_view.dart#L303)截掉超出範圍的位移。下一幀增加的高度不會追回已經丟掉的距離。現版[前後預排](../../lib/features/reader/text_view/view/admission_controller.dart#L10)各 3,000 邏輯像素，[畫面快取](../../lib/features/reader/text_view/reader_text_view.dart#L1604)才是一屏。舊工具註解的一屏不能當成實際排版上限。
- 建議讓[排版請求](../../lib/features/reader/text_view/pipeline/layout_pipeline.dart#L418)依方向、速度和剩餘距離安排優先順序，反捲時提前取得上章尾段與精確座標。保留已顯示段落的位置，不事後跳補。可能要改排版排程、章節交付、文件索引與捲動範圍。**高風險**，必須驗證反向接縫、長章記憶體與進度座標。供應持續慢於每步需求時，單靠預排不能保證每步走滿。

### 3. 畫面邊緣的缺段誤報已修正

**只改離線判讀，閱讀器不變。** [取樣](../../tool/reader_stress/sampling.dart#L34)保留所有跨進畫面的段落。舊工具直接把理想輪有、當幀沒有的段落算成缺段。現在 `ideal` 用 [`raw_missing`](../../tool/reader_stress/quality.py#L299) 另存這些幀號與章段，和真手重播[共用筆畫檢查](../../tool/reader_stress/quality.py#L229)。只露出部分段落時，理想圖在露出的範圍內有筆畫、當幀卻空白才算缺段。整段缺失、整段空白與全圖像素差異仍照常檢查。

- 每字 2 微秒，第 206 步章 7 段 12 只露出下緣 0.424 實體像素。`raw_missing` 保留 1 筆，缺段由 1 步降為 0 步，位移不符仍有 19 步。
- 每字 20 微秒，第 349–379 步章 0 段 60 只露出上緣 0.101 實體像素。`raw_missing` 保留 31 筆，缺段由 31 步降為 0 步，位移不符仍有 66 步。
- 兩組 `ideal` 各 467 張原圖經 `--reference` 核對，和同位置理想圖逐像素相同。上述差異都落在第 2 類少走的步裡，修正前後失敗步號與位移量完全相同，指令仍回傳 1。
- [急捲反例](../../tool/reader_stress/quality_test.py#L188)與[真手反例](../../tool/reader_stress/fling_test.py#L137)涵蓋上下緣、只露出留白、真漏畫與一像素錯位。即使只漏畫一列筆畫也會判缺段，別處的字行偏移一像素仍會判像素不同。

### 4. 正文在手勢中途送達，首個可捲範圍稍後才生效

**真人範圍，等正文符合設計取捨，送達後幾幀要能捲沒有統一標準。** 跑 `bombard` 看 `motion.late` 與 `bombard/late/frames.jsonl`。在第一章離底 96 處開始，每步 24，總共 21 步。第 5 幀碰到暫時的下緣，第 6–8 幀正文還沒交付，第 9 幀送達。兩個成本的第 9 幀手指移動時都只能捲到 572.4，幀末上限已分別增加到 1,739.4、605.4，第 10 幀開始每步又能走 24。沒有把前三步算成排版失敗。

- 依 [DESIGN](../../DESIGN.md#設計原則) 可為維持手感讓內容晚一點出現。[章節載入](../../lib/features/reader/text_view/pipeline/layout_pipeline.dart#L190)、[讓排好的相鄰段落進入捲動範圍](../../lib/features/reader/text_view/view/admission_controller.dart#L93)與處理這次手指移動有先後順序。已經碰到範圍下緣的那次移動不會重送。[交付測試](../../test/features/reader/text_view/chapter_delivery_test.dart#L38)的幀數上限有指定章長，不能直接套在所有書。
- 如要縮短等待，和第 2 類共用預取策略，優先交付章首。**中風險**，涉及章節請求、載入取消與排版順序，不能在使用者接住或反向之後補捲。

### 5. 切換淺色風格時筆畫邊緣一度不同

**沒有規定切色首幀必須與停穩像素相同。** 跑 `bombard` 看 `changes.style`，對照 `style/first.png` 與 `style/reference.png`。用真人速度甩出後，直接從測試書的黑字白底更換為牛皮淺色，省略了開選單的時間，所以是合成的操作時機。兩個成本下，兩圖都停在同一位置，筆畫覆蓋的像素集合相同，邊緣透明度最多差 16／255。字行沒有位移。切換後的慣性符合原軌跡，停止後重拍相同，符合 [ADR 0022](../adr/0022-glass-moves-content-fades.md) 的終點要求。沒有量真人能否察覺。

- [段落繪製](../../lib/features/reader/text_view/view/cached_block_widget.dart#L177)在舊字色尚未換完時暫用顏色濾鏡，等[新顏色的段落排好](../../lib/features/reader/text_view/pipeline/layout_pipeline.dart#L395)改成直接畫。兩條路徑足以解釋顏色差異，沒有單獨關閉其中一條作因果實驗。
- 若要求切色第一拍也一致，建議讓字形遮罩與顏色分開且只走一種著色方式。改段落繪製、快取與排版管線，**中高風險**，可能增加每幀合成與記憶體開銷。先確認有感再考慮。

### 6. 同一段文字重開，部分字行差一個實體像素

**真人範圍，符合既有半像素幾何容差，對全新開書的逐行取整沒有另外的設計標準。** 跑 `bombard` 看 `reopen.body.samples.full.rows_down`。這是第 1 類的對照組，章 3 字 53。兩個成本下都有 902 條能在兩圖唯一配對的水平像素列，468 條留在原位，434 條向下移一個實體像素。這是逐列採樣數，並非有 434 行字。段首組則有 469 條下移 17、425 條下移 18。再開一次沒有繼續往下移。[定位測試](../../test/features/reader/text_view/chapter_delivery_test.dart#L139)容許重設文件原點時有繪製取整差。

- [開書還原](../../lib/features/reader/text_view/reader_text_view.dart#L669)用目標段落[重設原點](../../lib/features/reader/text_view/pipeline/layout_pipeline.dart#L641)。同一段重開後捲動座標從 −4.22857 變成 −37.22857，相差章名的 33 邏輯像素，按 2.625 倍換算是 86.625 實體像素。[繪製取整](../../lib/features/reader/text_view/view/reader_scroll_view.dart#L89)依新原點計算，導致段落頂端從 97.626 變成 98.001。扣掉兩次繪製偏移後，文字座標相同。未扣掉時，相差 0.375 就足以讓部分行跨過取整界線。
- 若要同版面第一次重開也逐像素一致，可讓繪製對齊跟隨固定的章內原點，讓繪製、命中測試、選字與進度共用同一份換算。會動到文件索引、定位還原與繪製對齊，**中高風險**，需防止跨章時換基準造成更明顯的跳動。可和第 1 類一起驗證，但改正縮排框不會自動消除這項差異。

## 其餘操作與證據範圍

- `fling` 以 6,840.02 邏輯像素／秒放手，347 幀都符合物理軌跡，沒有慣性截斷。另用 `bombard` 連續甩三次，每次慣性走 8 幀便接住，最後按住 5 幀。快速反向每步 48，來回 5 段。兩種動作都有真實觸控事件，沒有在手機上實測。
- 長段把原書一章 12 段合成一段，短段每段「夜。」共 150 段。插圖用專案內的 1,024 × 1,024 圖檔，先由正式解碼器解好，在隔離的章節資料裡插到正文之前。三組各拖 10 步、每步 50，再停 3 幀。只查已解碼圖文交界，沒有測下載、解碼速度或儲存空間。
- `jump`、`font`、`resize` 由相同一次甩動中途觸發。跳至章 11 字 0，字號 18 改為 24、尺寸改為 320 × 544 都保留章 3 字 653 和行內偏移。依[蓋紙邏輯](../../lib/features/reader/text_view/reader_text_view.dart#L1418)，蓋紙時[停止原慣性](../../lib/features/reader/text_view/reader_text_view.dart#L1033)符合設計。開始掀紙時整張紙仍在[取樣圖層](../../lib/features/reader/text_view/reader_text_view.dart#L1634)裡，這一拍只核對紙下的段落座標。紙掀完再比對靜止畫面。操作直接送到正文元件，未測面板手勢或系統轉向動畫。跳章完整蓋紙分別記到 36、223 幀，改字級 10、26 幀，改尺寸 11、27 幀。這是固定成本下的排版等待，設計沒有幀數上限，不能換算為手機耗時。
- `auto` 照每秒 45% 高度連續捲動，途中暫停再續。另用 `page` 每隔 6 幀發一次下一頁，共三次，每次 600 減一行 27 再減 8，共走 1,695。[現行翻頁距離](../../lib/features/reader/text_view/view/viewport_commands.dart#L23)額外保留 8，見[既有測試](../../test/features/reader/reader_page_turn_settings_test.dart#L61)，設計沒有另訂這 8 的數值。翻頁檢查方向、目標與每步理想圖，未另訂加速度。

## 同版複驗

Windows，Flutter 3.47.2、Dart 3.13.2、Python 3.12.10、Pillow 12.2.0。以下是修正第 3 類前的取樣複驗，指定版本與當時合入的 `beta`（`1d7fb4c27`）只有計畫清單差異。每個成本各做兩次，同一成本內核對檔名與 SHA-256。

- **共用取樣前後**。每字 2 微秒的 `ideal` 共 955 份、`fling` 共 705 份 PNG、JSON、JSONL，逐位元相同。每字 20 微秒也各做兩次，953 份與 705 份逐位元相同。急捲抽樣數依實際經過的章數而異。
- **新增 13 組**。每字 2、20 微秒各重播兩次，共 52 次情境執行，均有完整記錄。用同一版判讀重新整理前兩輪原始資料，兩個成本各自的 `bombard.json` 與 549 張 PNG 都逐位元相同。八組有理想輪的操作每輪共 261 幀，逐幀對照同位置理想圖，沒有少字或字行錯位。
- **可重現性界線**。每輪 587 份檔案中有 586 份逐位元相同。只有 `bombard/resize/change.json` 的 `extent` 不同。每字 2 微秒在第 65、66、69 拍不同，20 微秒在第 81–101、121–140 拍不同。都在掀紙中，兩次的捲動位置、可見段落、所拍原圖與停穩後範圍相同。這裡記錄了每拍當下已排好的範圍，沒有在這幾拍另加拖動，不能據此判定使用者接手會不會停。不同步的確切原因未查明，不能宣稱所有中間狀態都相同。
