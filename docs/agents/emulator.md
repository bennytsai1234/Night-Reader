# 模擬器

有 Android 模擬器的電腦上（公司電腦沒裝），agent 自己開、自己用，不必等使用者帶手機。用在四種情況（發測試版前的基本功能檢查改在 GitHub 的模擬器上跑，`docs/agents/release.md`）：

- **給使用者看小調整**：用開發模式跑分支，改了就熱重載（下面「開發模式」）。
- **只有正式版才出錯**：測試全過、手機上卻壞了，在模擬器上裝那版 APK 重現、讀崩潰日誌。元件測試都在一幀之中建畫面，碰不到正式版開 App 時第一幀之前的那一刻；一開 App 整個畫面「這部分無法顯示」就是這樣查到的。
- **找卡頓**：限速成一支比使用者的手機慢的手機（ADR 0096），下面「找卡頓」。
- **給使用者挑動畫候選**：不限速的 profile 建置、120Hz，使用者在 T3 裝置面板看，下面「看動畫候選」。

## 開機與關機

- AVD 是 `pixel_9`（Android 16、x86_64，能跑 `arm64-v8a` 的 APK；螢幕 120Hz、記憶體 4 GB、用顯示卡畫）。`medium_phone` 沒有螢幕圓角與挖孔的設定，T3 裝置面板的外框會切掉狀態列的時間與圖示，不用它。
- 用顯示卡開：T3 的 `device_open` 自己開機時帶 `-gpu auto`，沒有視窗時會選到 SwiftShader（處理器模擬顯示卡，畫面很頓）。所以先在背景自己開 `C:/Android/Sdk/emulator/emulator -avd pixel_9 -no-audio -no-window -no-metrics -gpu host -no-boot-anim -port 5554`，`adb -s emulator-5554 shell dumpsys SurfaceFlinger | grep ^GLES` 看到 NVIDIA 才對；開好再 `device_list`，用 `device_open` 接上序號 `emulator-5554`，使用者在裝置面板看得到。點畫面、截圖用它給的 `agent-device` 指令；不在 T3 時用下面的 `adb` 做法。面板的圓角外框是 T3 畫的，不是機型。
- 家裡的 Linux 筆電：SDK 在 `~/Android/Sdk`，同一行指令改用 `~/Android/Sdk/emulator/emulator`，`GLES` 看到 AMD Radeon 才對。agent 的 shell 沒有 `DISPLAY`，不帶的話報「Failed to get EGL display」、退回處理器畫：前面加 `DISPLAY=:0 XAUTHORITY=$(ls /run/user/1000/.mutter-Xwaylandauth.*)`。
- 電腦上常有別的模擬器在跑，那些不是你的。開機前後各看一次 `adb devices`，新出現的那個序號才是你開的；之後每個指令都加 `adb -s <序號>`。等 `adb -s <序號> shell getprop sys.boot_completed` 回 `1` 才算開好。
- 用完 `adb -s <序號> emu kill`。

## 裝 APK、開 App、看結果

- 測試版 APK 從 GitHub Release 下載。還沒發的版本先跑 `gh workflow run android-release.yml --ref <分支> -f channel=test`，再從那次執行的 artifact 拿：`gh api repos/bennytsai1234/Night-Reader/actions/runs/<run>/artifacts` 找 `night-reader-test-arm64-v8a`，用 `gh api .../actions/artifacts/<id>/zip` 下載。APK 那個 job 一完成就拿得到，不用等 iOS 建完。
- 照讀者更新的路徑裝：先裝最新已發布的測試版、開一次，再用 `adb -s <序號> install -r` 蓋上新的這版。這樣會經過資料庫升級。
- 開 App：`adb -s <序號> shell monkey -p com.inkpage.reader -c android.intent.category.LAUNCHER 1`，等十幾秒再 `exec-out screencap -p` 截圖。
- 點畫面：`uiautomator dump` 讀得到每一列的文字與範圍，照範圍算座標 `input tap`；返回是 `input keyevent BACK`。
- 崩潰日誌：`/sdcard/Android/data/com.inkpage.reader/files/crash-*.log`，Git Bash 裡先 `export MSYS_NO_PATHCONV=1`。正式版畫面上只寫「這部分無法顯示」，錯誤內容與堆疊在這裡。

## 開一次要看什麼

開 App 進到書架、點「我的」進一頁再返回，畫面都正常，而且沒有多出新的 `crash-*.log`。

## 開發模式

給使用者看小調整（字級、間距、圖示）時用：使用者在旁邊看、直接說要改哪裡，改了約一秒就看得到。開發版的套件名是 `com.inkpage.reader.debug`，和裝好的測試版並存、資料分開；它在 Google 登記過（ADR 0039），開發模式也能測 Google 雲端硬碟同步。第一次在這台建置要幾分鐘（Gradle 從頭編外掛），之後快很多。

- **優先用互動終端**：在分支的 worktree 直接於可送輸入的背景終端跑 `flutter run -d <序號> --debug`，等輸出出現 `Flutter run key commands` 即裝好；改完送 `r` 熱重載（約 1 秒，出現 `Reloaded`），改到 `initState`、常數或啟動流程送 `R` 熱重啟，用完送 `q` 結束再關模擬器。
- **沒有互動輸入工具時**：
  - Linux 加 `--pid-file <pid檔>` 跑背景，改完以 `kill -USR1 $(cat <pid檔>)` 熱重載、`kill -USR2` 熱重啟，用完 `kill $(cat <pid檔>)`。
  - Windows 退回暫存指令檔管線：`tail -f <指令檔> | flutter run -d <序號> --debug > <log> 2>&1`，用 `echo r >> <指令檔>`、`R`、`q` 控制，收尾確認連同本次啟動的 `tail` 一併結束、刪掉暫存檔。
- 開發模式比正式版慢很多，模擬器又不走 Vulkan：只看版面、文字與圖示；動畫與效能照 `AGENTS.md`「驗證」與 `docs/agents/perf-verification.md` 量。

## 看動畫候選

動畫的曲線、時長、換頁方式這類要使用者用眼睛挑的，裝在模擬器上讓使用者在 T3 裝置面板直接看。

- **建置與 120Hz 照下面「找卡頓」的前兩條**：profile 建置、不經轉譯，`hw.lcd.vsync=120`。不限速：`tool/phone_trace/emulator_throttle.sh off`。開發模式太慢，動畫走得不準，不拿來看動畫。
- **一個候選一份建置**輪流裝，或在分支上暫時加一個切換；選定後拿掉。
- **要並排時錄短片**：用 `device_open` 給的 `agent-device` 指令錄，每個候選錄同一段操作、幾秒就好，淺色、深色各一段，並排放進對話。錄出來每秒約 40～60 幀，只看得出樣子與節奏，看不出閃一幀。
- 模擬器的繪製在處理器上轉送給電腦的顯示卡，偶爾晃一拍：這裡只看曲線與時長，卡不卡照「找卡頓」，有沒有跳由動畫巡檢判斷（`AGENTS.md`「開發設定」）。

## 找卡頓

照 ADR 0096 在模擬器上找主執行緒造成的卡一下。只在家裡的 Linux 筆電做過（AMD Ryzen 7 7840HS）。

- **裝 profile 建置、不經轉譯**：`flutter build apk --profile --target-platform android-x64`，裝成 `com.inkpage.reader.debug`，不動另一個套件的資料。手機的 ARM 版在模擬器上要轉譯，慢的地方和手機不同。
- **120Hz**：AVD 的 `config.ini` 要 `hw.lcd.vsync=120`，`dumpsys display` 看到 `fps=120` 才對。
- **資料**：書架放幾本本地書（Project Gutenberg 的中文古典小說 TXT，`adb push` 到 Download 再從「加入本地書籍」多選）與幾本網路書，書源匯入主資料夾 `.local/ai-repair/export_589_sources.json`（使用者手機上的書源）。書架第一本是閱讀器場景要開的書；錄之前先讀它一次讓它排第一。
- **限速**：`tool/phone_trace/emulator_throttle.sh on`，錄完 `off`。校正：書籍詳情點「目錄」捲到目錄那段，不限速時主執行緒每幀中位數 3.9ms，和使用者手機的 3～4ms 一樣；限速後 7.1ms，約慢一倍。只降頻率不夠（這台最低停在約 1.2GHz，只慢 1.5 倍），所以同一實體核的另一半跑空轉迴圈分走一半。不用 cgroup 的配額：它整段整段停住處理器，會造出 App 本身沒有的卡一下。錄的時候這台電腦不建置、不跑測試。
- **無障礙服務開著錄**：讀者手機常開著 GKD、隨選朗讀，App 每幀多做一份給無障礙服務的畫面描述；用 `agent-device` 截過一次圖它就連著，和讀者一樣。
- **夜讀要在錄製中冷啟動**：沒有系統追蹤時啟動的夜讀，整個程序都不把每一幀交給追蹤（logcat 沒有「ATrace was enabled at startup」），主執行緒全是 0、每一處都像繪製造成的。所以每輪從 `v-cold8` 開始，只重錄幾個場景時也先錄一次 `v-cold8`；`hitches.py` 找不到主執行緒的幀會直接報錯。冷啟動後要等 8 秒再點書：限速時書架進場要那麼久，早點的那一下會被吃掉。
- **錄與合併**：`ANDROID_SERIAL`、`NR_PACKAGE=com.inkpage.reader.debug`、`PY`（裝了 perfetto 的 python）、`OUT` 設好，停在書架，`tool/phone_trace/emulator_round.sh 輪次` 跑一輪（開頭先 `emulator_throttle.sh check`，限速、120Hz、顯示卡、無障礙服務有一項不對就停）（場景與座標在 `steps-emulator/`，1080×2424），跑三輪後 `emu_report.py $OUT` 合併：同一刻至少兩輪、對得到主執行緒超過一拍的才算。
- **對到函式**：錄的時候設 `NR_CPU=1`，同時開 Dart CPU 取樣（`cpu_scene.dart` 照步驟檔操作），`cpu_frames.py 追蹤 取樣JSON` 列出每一處卡一下那段時間在跑哪些函式。限速時取樣器自己也搶不到處理器，取樣數只有實際的三分之一左右，看比例不看毫秒；取樣會讓 App 變慢，這樣錄的不拿來算卡幾處。
- **模擬器的雜訊**：換上螢幕的間隔會在 12～15ms 晃（主執行緒、繪製都閒著），`hitches.py` 會列成輕微，`emu_report.py` 因為對不到主執行緒而濾掉。限速後繪製也變慢（模擬器的繪製在處理器上轉送給電腦的顯示卡），只對得到繪製的不修，留到手機上看。
- **系統不記 `latched buffer`**：模擬器的系統畫面合成不記這一項，`trace_common.py` 改用待收畫面數（`BufferTX`）每次減少的時刻當收下的時刻。
- **網路連線**：模擬器每條新連線第一次收資料多約 0.5 秒；量網路相關的時間前，先在同一條連線送過一次請求，或把這段扣掉。

