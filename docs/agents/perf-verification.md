# 壓測與效能量測

按鈕跳動檢查、閱讀器離線壓測、原路回捲、120 Hz 模擬器正文快滑、長捲品質驗收、CPU 取樣、繪製對照組與長捲記憶體量測的操作與判讀方式。

排查已知問題時先重播出錯的操作或種子，修正後用相同條件驗證。需要找未知問題、結果不穩或影響跨場景時，再擴大範圍。下列各節可獨立使用。

## 按鈕跳動

- 查按鈕跳動用 `python3 tool/button_shift/run.py [區域…]`，預設重播全區、只記數值。需要對照時加 `--shots reader31,reader32` 指定步驟重跑，`--report <目錄>` 重做報告。
- 看 `shifts.tsv` 的位移，在 `actions.tsv` 核對實際操作和未量到的步驟，`positions.tsv` 查每顆按鈕及文字的中心。
- 缺少指定區域、按鈕或截圖、點擊後零取樣、等待逾時都會回報失敗。先看操作清單定位缺測。拖曳、返回、按鈕離場或正常動畫位移另列。
- 從每步最後一次按下開始量，靠同一個可點項目或同一段文字追蹤，換頁離場與拖動分開列。位移含正常動畫，對照按下前、最遠和停穩的畫面判讀。

## 閱讀器離線壓測、原路回捲與逐幀比對

- 壓測全程在固定時鐘下只記數值：捲動位置、繪製取整後的位置、畫面上每段的實體像素範圍（`visibleBlocks`）、紙的進度與狀態、重建與排版次數，不擷取畫面也不比像素。筆畫、字色、明暗這類只有像素才看得出的差異不在壓測範圍。

- 只查滑動節奏用 `bash tool/reader_stress/run.sh rhythm`。以固定 120 Hz 量慣性減速、自動捲動、停穩、段落覆蓋與工作量。查漏段、單幀閃動或換章時跑 `smooth`，另加跳章換場。
- `environment.json` 的基礎指紋包含系統、處理器架構、Flutter、引擎、Dart 和 Python，提交號另列。使用 Flutter 測試字型的組別只比基礎指紋。載入系統字型時，另按字族和載入順序計算轉換後的 SHA-256，涵蓋介面、正文、標點與圖示。跨版本比對需使用相同指紋，舊版只記原始檔案的資料需重新取樣。
- 持續檢查用 `SEED=45017 RUNS=1 FLUTTER_TEST_WALL=5m bash tool/reader_stress/run.sh fuzz smooth`。從指定種子連跑 RUNS 個，時間上限每組分開算，不含排隊。可單跑任一組。固定每字 2 微秒，另用 `READER_FIXED_LAYOUT_COST=20`。預設從 2.625 倍開始，另用 `READER_SCALE=3`。每輪輸出在 `.local/reader-stress/`，`conditions.tsv` 列各組成本、字型和環境指紋。失敗回非零。詳見[盤點與反例](../research/reader-stress-audit.md)。
- `fuzz` 每個種子混合拖、甩、急捲、反向、連翻、跳章、字級、顏色、尺寸、自動捲動、重開與正文中切倍率，最後固定實體尺寸模擬更改系統顯示大小。先確認 `fuzz-<種子>.json` 的 `completed` 為真，再看 `failures`，用相同種子、成本、起始倍率加上印出的 `REPLAY_STEPS` 重播最短操作。急捲若停在預排邊緣，對照紀錄中的起點、要求位移與當時上限。尚未到書界就少走仍算失敗。
- `smooth` 用 120 Hz 慣性、逐步降低自動捲動速度、停穩和跳章，查步距、段落覆蓋與各段相對位移、換場位置與紙。捲動中每幀段落要接滿畫面，扣掉繪製位置後每段在文件裡的位置不變，某段消失一幀會留下缺口。跳章時紙的進度（固定時鐘下的時間比例）每拍步距不超過同方向常見步距的 1.5 倍且不回頭，紙的狀態（淡入、蓋滿、掀開）不能只閃一幀，紙沒蓋滿時紙下的段落與位置都不能變。看 `smooth.json` 的種子與幀號，在 `smooth/<種子>/frames.json` 查逐幀數值。重建和排版突增只列在 `work_spikes`，無法由此推定裝置掉幀。重算用 `python3 -I tool/reader_stress/smooth.py <輸出目錄>/smooth`，核對種子範圍與筆數，未記錄範圍的舊資料只能確認現有種子連續。
- 閱讀器離線壓測按需跑 `tool/reader_stress/run.sh`。預設五組，可指定一組或多組：`fixed` 每顆種子四項操作，另依段數驗證重試（預設共 409 項）、`close` 返回重開 100 次、`ctrl` 先停再返回對照、`edge` 慢章與接手、`soak` 模擬連讀 30 分鐘。另用 `gc` 量拖動 6 秒、`continuous` 量連拖 60 秒的回收時機。`fixed` 用 `SEED`、`RUNS` 指定起始種子與筆數，預設從 45017 起跑 100 筆。同段數的重試只跑一次。`soak` 用 `SEED`、`DURATION` 指定種子與模擬秒數，預設 15122026、1800 秒，仍需跨過 20 章。原始記錄與各組耗時在 `.local/reader-stress/`。
- 原路回捲用 `tool/reader_stress/run.sh return`，核對短程、長程及快速回捲的可見範圍、進度、尺寸共用、每步方向與位移上限、停穩位置及離開後保留的段落，讀輸出目錄的 `*-path.tsv` 和 `*-live.tsv`。
- 單獨重播淺深色長捲用 `tool/reader_stress/run.sh visual`，逐幀核對跟手、繪製位置、段落覆蓋、同一手勢目標畫成同一組段落，以及停穩後保存的位置。另含切主題與切倍率再切回，書首與書尾的段落都要回到原本的實體像素位置，並和同條件全新開書一致。
- 驗收快滑、長捲、跨章與捲回原位用 `tool/reader_stress/run.sh ideal`，預設驗收長段落淺色（`ideal-long-light`，每段約 400 字）。加 `READER_LIGHT_ONLY=1` 可略過另跑的淺深色切換測試。短段落與深色另有 `ideal-light`、`ideal-dark`、`ideal-long-dark`。從第 3 章起捲，急捲段預設每幀 1,500 邏輯像素、連續 24 幀（`QUALITY_STEP`、`QUALITY_FAST`）。前後各預排 3,000 邏輯像素，畫面快取各一屏。只有全書第一段在畫面上時捲不動才算到書首，停在上一章還沒接上的上緣算停住。
- 實際手勢每幀獨立取樣。理想輪按實際停到的位置等排版穩定後記下段落。看 `<組>.json` 的 `failed` 與 `steps` 查「畫面位移不符」（移動距離不等於手勢，或整頁段落和理想輪差同一段位移）、「缺段」、「段落位置不符」（共同段落的上下緣和理想輪不同）。`raw_missing` 按幀保留理想輪有、當幀沒有的 `[章, 段]`，合格步也保留差異。理想輪露出至少一整列實體像素的段落當幀不在畫面上才算缺段。全新開書的抽樣只核對段落高度與相對位置。
- 排版固定每字 2 微秒，另設 `READER_FIXED_LAYOUT_COST=20` 檢查排版吃緊時的跟手情況。核對漏段與一像素錯位的反例用 `python3 -I -m pytest tool/reader_stress/`。比改前改後時，兩輪用同一版判讀、取樣與固定成本設定。改前在 repo 外的臨時 worktree 套上 `tool/reader_stress/` 的同版取樣、環境、判讀與入口檔案，以及 `layout_pump.dart`、`layout/reader_paragraph_layout.dart` 的固定成本接縫。改後加 `BEFORE=<改前輸出目錄>`，全數合格或不合格步數減少且未新增失敗步才過關，路徑或條件不同時不比。
- 驗收真手手勢與放手後的慣性用 `tool/reader_stress/run.sh fling`（長段落淺色）：同一次觸控以 120 Hz 依序上下抖動、按住靜止、中速、慢拖、按住上下微捲、加速甩出，放手後一路拍到停；拖動段每幀畫面位移要等於手指位移，慣性段對照用 Flutter 實際交出的放手速度獨立建的捲動物理位置，容差一個實體像素，另對照理想輪查缺段與段落位置。按住不動時繪製位置與段落都不能變。結果在 `fling.json`。有段落清單差異時，該幀的 `samples` 記錄另附 `raw_missing`，`missing` 只列判定缺段的段落。改前改後同樣加 `BEFORE=<改前輸出目錄>`。
- 查重開偏移、連甩接住、反向、晚到正文、長短段與插圖、捲動中跳章或重排、切色、自動捲動與連翻，用 `READER_FIXED_LAYOUT_COST=2 bash tool/reader_stress/run.sh bombard`（另跑 `20`），讀 `bombard.json` 的 `failed`、`reopen`、`motion` 與 `changes`。重算用 `python3 -I tool/reader_stress/bombard.py <輸出目錄>/bombard`，判讀器回傳 0 表示沒有判定異常，1 表示異常，2 表示證據不足。
- 正文晚到時，只有等候或送達當拍停在舊上限、以及抵達真書界才另列觀察。後續少走、停住、缺段與段落位置不符仍要查。重開後每段的實體像素位置要和離開前相同，差一個實體像素也算。切色首拍的段落要和同位置停穩的對照相同。切色途中字色設定回退、觸發重排、偏離慣性，或停穩後段落變動都算異常。

## 120 Hz 模擬器正文快滑與品質驗收

- Android 模擬器逐行截圖比較用 `tool/phone_trace/text_motion.py`。
- 比對 120 Hz 模擬器的正文快滑用 `python tool/phone_trace/reader_scroll_report.py <場景資料夾…>`，每組放 `scene.sh` 錄的 `scene-r-scroll-輪次.pftrace`，逐次對照主執行緒、繪製及系統更新延遲。連續向前甩用 `steps-emulator/r-forward.txt` 錄 `scene-r-forward-輪次.pftrace`，同一工具加 `--scene r-forward` 另計。驗收加 `--strict`，每組至少三輪，核對 120 Hz 與完整手勢。每次按下後 1.3 秒內，從第一張換上的畫面起一併檢查相鄰畫面的間隔，任一輪有輕微或明顯停頓即失敗。加 `--details` 另列每次停頓的兩幀開始間隔、系統收下至顯示的時間與系統合成標記。
- 限速模擬器錄製正文快滑時，設定 `ANDROID_SERIAL`、`NR_PACKAGE`、`PY` 和全新目錄 `OUT`，第一本書停在同一書首，從書架執行 `tool/phone_trace/emulator_round.sh reader <書首參考圖>`，核對正文和版本後向前與往返各三輪，逐拍報告在 `$OUT/report`。
- 長捲品質驗收用 `tool/reader_stress/run.sh quality <同版追蹤目錄>`，目錄放向前與往返快滑各三輪的原始追蹤，`PY` 指向裝有 perfetto 的 Python。淺深色重播逐幀檢查手勢、繪製位置、段落與進度。裝置從第一次按下後的首張畫面到最後一張逐一比對 120 Hz 每拍時限，不在換手勢時切斷。按下到下一張另列。查輸出目錄下 `android/edges.tsv` 的每個畫面間隔與 `draws.tsv` 的整幀繪製。`summary.tsv` 的 `full_pipeline` 列繪製管線滿載次數，不能直接當成掉幀數。`phases.tsv` 分場列中位數和第 95 百分位，同方向至少三場且更新頻率全數符合才彙總。離線重播不計裝置停頓。

## 定位超時函式與繪製對照組

- 定位超時函式時，換新 `OUT`，加 `NR_CPU=1` 執行同一指令只錄一場。用 `python tool/phone_trace/cpu_frames.py <追蹤檔> <取樣檔> --phases` 重讀階段，用 `python tool/phone_trace/reader_raster_report.py <追蹤目錄> <新輸出目錄>` 分析手勢、畫面間隔和繪製耗時。
- 模擬器的繪製對照組以 `flutter build apk --profile --target-platform android-x64 -t tool/phone_trace/scroll_control.dart` 單獨建置，和夜讀共用測試套件名。用同一台模擬器與相同步驟錄製，結果分資料夾保存。每次按下只移動一條色帶。量完裝回夜讀測試版。

## 模擬器長捲記憶體

- 指定 `ANDROID_SERIAL`，在 1080×2424 的 profile 版開本機文字書，跑 `python tool/phone_trace/reader_memory.py <新資料夾>`。連續往返快滑 180 秒，停下再量 30 秒，分開記錄 App 分攤用量、原生配置量與 Dart 已用量。加 `--rounds 4` 在同一程序重複四輪，自動分開存放每輪的讀數、畫面與起訖記憶體明細。
- Windows 上用 `-port` 開的模擬器，以 `& ./tool/phone_trace/emulator_timer.ps1 { ... }` 包住改前改後的錄製命令，讓同一個模擬器在量測期間維持它要求的計時精度。
