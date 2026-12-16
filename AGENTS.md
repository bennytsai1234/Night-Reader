# 專案規則

Flutter／Dart 專案 `night_reader`，App 名稱「夜讀」，發布 Android `arm64-v8a` APK，另附未簽章的 iOS IPA（ADR 0003）。產品取捨與外觀規則在 `DESIGN.md`，各元件與畫面的規格在 `docs/design/`，改哪裡讀哪份。`PRIVACY.md` 和 App 的「隱私說明」一起改。

## 和使用者的工作默契

- **做到好，自己合併**：交代的事自己做到好，途中看到的警告、同一原因的其他問題一起收掉，不另外問；清單上已拍板、審查與 CI 全過且無未決視覺改動的 `feat/` 一樣驗收完直接收尾、自己合併，只有使用者要反覆打磨的新功能才停在分支等說沒問題再收尾（ADR 0049）。
- **結果寫在對話裡**：使用者不看 PR 與 GitHub Actions，審查發現、修了什麼、CI 與合併結果都寫進回覆。
- **視覺由使用者在圖上選**：新增有畫面的功能，提出計畫時先依 `docs/agents/candidates.md` 用夜讀的實際畫面做幾個不同候選，淺色、深色並排讓使用者選，選定後再實作；全新頁面、改版型、動到 `DESIGN.md` 配色或新視覺風格，也用 `test/support/screenshot.dart` 畫候選（淺色、深色各一組），選定後寫進 `docs/design/`；沿用現有元件與配色的小畫面或微調（加開關、補圖示、既有彈窗組合）直接照 ADR 0030 選最克制的做完、回報附圖即可。要不要做成讀者自己選的設定照 ADR 0030 自己定，預設選最克制的那一種，回報寫明選了什麼。系統畫的畫面與並排比較的做法在 `docs/agents/candidates.md`。版型與動畫只小修，不大改。
- **淺色與深色一起看**：分析配色、框線、陰影與層次時兩邊都寫、都量。
- **使用者說「(adr)」或「寫進 ADR」就當場寫**：這是「定案、以後不要再提」的標記。
- **Codex 的前端意見不可靠**；不照對比度這類工具意見調色。

## 維護範圍

工作重心是打磨現有功能（改進、UI 精修、互動、精簡、效能、相容性、重構）；全新的功能線要使用者明確提出，談定案時照 `docs/agents/new-feature.md` 走一遍觸點。取捨照 `DESIGN.md`，要違反先改對應的 ADR。評估需求時考量所有讀者，不以使用者本人需不需要為依據。
書源、校驗、規則引擎該怎麼表現拿不準時，照 Legado 原始碼做（位置在 `docs/agents/environment.md`），不自己定標準；夜讀刻意不同的寫在 ADR。

## 開發設定

- 本機測試一律用 `tool/flutter_test.sh {target}` 或下列專用工具。`{target}` 是測試檔或資料夾，其他參數照接，完整看完錯誤輸出。看到排隊訊息就等原指令完成。
- Linux 同一帳號的所有工作目錄共用一個測試名額。每次啟動時依可用記憶體決定同時跑幾個檔案，12 GiB 起最多 4 個，8 GiB 起 2 個，4 GiB 起 1 個，低於 4 GiB 自動等待。錄影與效能量測一次 1 個。新增測試入口沿用 `tool/test_resources.sh`，用 `bash tool/test_resources_test.sh` 驗證。
- 動畫錄影用 `bash tool/animation_survey/run_all.sh [區域…]`，單段用快測指令，版本比對用 `FRAME_VIEW=1 tool/frame_budget_compare.sh`。Linux 預設每輪寫到硬碟的 `/var/tmp`，回放用該輪輸出目錄。自訂錄影位置也要在硬碟上。
- 合併前檢查：PR 的 CI（`.github/workflows/ci.yml`）
- 高風險：`lib/core/database/`、`lib/core/backup/`、`lib/core/sync/`、`lib/core/storage/`、`lib/core/local_book/`、`lib/core/background_work/`、`lib/core/download/`、`lib/core/source_check/`、`lib/core/source_switch/`、`lib/core/playback/`、`lib/core/comic/`、`lib/core/engine/`、`lib/core/source/`、`lib/core/network/`、`lib/core/ai_repair/`、`lib/core/ai_find/`、`lib/core/diagnostics/`
- 不能改：`lib/**/*.g.dart`
- 可用記憶體低於 4 GiB 時暫停新開模擬器、建置與重測試，唯讀探勘與審查照做。

## 驗證

- 本機只跑受影響的測試，全套測試只在 CI 跑：在整個 `test/` grep 改到的類別與函式，拿掉的輸出文字也 grep 那段字（測試常直接比對它）；測試常放在別的資料夾，例如書源引擎的解析在 `test/core/engine/` 各處都有。
- CI 在開 PR、PR 有新推送、推上 `beta` 時跑；做到一半推分支不會跑。
- 推送前的 hook 看 `pre-push:` 開頭那一行，Git 會在它後面再印遠端訊息。
- 給使用者看畫面：小調整用模擬器的開發模式跑分支、改了就熱重載（`docs/agents/emulator.md`「開發模式」）；候選並排、淺深一起看時用 `test/support/screenshot.dart` 畫成 PNG，對照整個 App 時重拍 `test/screens/`。模擬器只看版面；找卡頓例外，照 ADR 0096 用限速的模擬器（`docs/agents/emulator.md`「找卡頓」）。
- 查按鈕跳動用 `python3 tool/button_shift/run.py [區域…]`，預設重播全區，`--shots` 指定保留首尾畫面的步驟，`--report <目錄>` 重做報告。看 `shifts.tsv` 的位移與截圖，在 `actions.tsv` 核對實際操作和未量到的步驟，`positions.tsv` 查每顆按鈕及文字的中心。從每步最後一次按下開始量，靠同一個可點項目或同一段文字追蹤，換頁離場與拖動分開列。位移含正常動畫，對照按下前、最遠和停穩的畫面判讀。
- 閱讀器離線壓測按需跑 `tool/reader_stress/run.sh`。預設七組，可指定一組或多組：`fixed` 跨章與操作 500 次、`close` 返回重開 100 次、`ctrl` 先停再返回對照、`edge` 慢章與接手、`light` 與 `dark` 字行比對、`soak` 模擬連讀 30 分鐘。另用 `gc` 量拖動 6 秒、`continuous` 量連拖 60 秒的回收時機。原始記錄與各組耗時在 `.local/reader-stress/`。Android 模擬器逐行截圖比較用 `tool/phone_trace/text_motion.py`。比對 120 Hz 模擬器的正文快滑用 `python tool/phone_trace/reader_scroll_report.py <場景資料夾…>`，每組放 `scene.sh` 錄的 `scene-r-scroll-輪次.pftrace`，逐次對照主執行緒、繪製及系統更新延遲。連續向前甩用 `steps-emulator/r-forward.txt` 錄 `scene-r-forward-輪次.pftrace`，同一工具加 `--scene r-forward` 另計。驗收加 `--strict`，每組至少三輪，核對 120 Hz 與完整手勢。每次按下後 1.3 秒內，從第一張換上的畫面起一併檢查相鄰畫面的間隔，任一輪有輕微或明顯停頓即失敗。加 `--details` 另列每次停頓的兩幀開始間隔、系統收下至顯示的時間與系統合成標記。
- 原路回捲用 `tool/reader_stress/run.sh return`，核對短程、長程及快速回捲的可見範圍、進度、尺寸共用、每次更新製圖數及離開後保留的段落，讀輸出目錄的 `*-path.tsv` 和 `*-live.tsv`。單獨重播淺深色逐幀畫面用 `tool/reader_stress/run.sh visual`。核對兩版同主題的逐幀原圖用 `python3 tool/reader_stress/quality.py <改後畫面目錄> --reference <改前畫面目錄>`，結果列出有差異的幀與像素範圍。
- 長捲品質驗收用 `tool/reader_stress/run.sh quality <同版追蹤目錄>`，目錄放向前與往返快滑各三輪的原始追蹤，`python3` 需有 Pillow，`PY` 指向裝有 perfetto 的 Python。淺深色重播逐幀檢查手勢、正文、段落與進度。裝置從第一次按下後的首張畫面到最後一張逐一比對 120 Hz 每拍時限，不在換手勢時切斷。按下到下一張另列。查 `android/edges.tsv` 的每個畫面間隔、`during_snapshot_ms` 的文字製圖與 `draws.tsv` 的整幀繪製。製圖包含字形準備，兩者不能相加。查 `queue.tsv` 核對兩次整幀繪製起點間最多製圖幾次、重複製圖的區間數和佇列滿的次數。`phases.tsv` 分場列中位數和第 95 百分位，同方向至少三場且更新頻率全數符合才彙總。離線重播不計裝置停頓。
- 限速模擬器錄製正文快滑時，設定 `ANDROID_SERIAL`、`NR_PACKAGE`、`PY` 和全新目錄 `OUT`，第一本書停在同一書首，從書架執行 `tool/phone_trace/emulator_round.sh reader <書首參考圖>`，核對正文和版本後向前與往返各三輪，逐拍報告在 `$OUT/report`。
- 定位超時函式時，換新 `OUT`，加 `NR_CPU=1` 執行同一指令只錄一場。用 `python tool/phone_trace/cpu_frames.py <追蹤檔> <取樣檔> --phases` 重讀階段，用 `python tool/phone_trace/reader_raster_report.py <追蹤目錄> <新輸出目錄>` 分析手勢、畫面間隔和繪製耗時。
- 模擬器的繪製對照組以 `flutter build apk --profile --target-platform android-x64 -t tool/phone_trace/scroll_control.dart` 單獨建置，和夜讀共用測試套件名。用同一台模擬器與相同步驟錄製，結果分資料夾保存。每次按下只移動一條色帶。量完裝回夜讀測試版。
- 模擬器測長捲時，指定 `ANDROID_SERIAL`，在 1080×2424 的 profile 版開本機文字書，跑 `python tool/phone_trace/reader_memory.py <新資料夾>`。連續往返快滑 180 秒，停下再量 30 秒，分開記錄 App 分攤用量、原生配置量與 Dart 已用量。加 `--rounds 4` 在同一程序重複四輪，自動分開存放每輪的讀數、畫面與起訖記憶體明細。Windows 上用 `-port` 開的模擬器，以 `& ./tool/phone_trace/emulator_timer.ps1 { ... }` 包住改前改後的錄製命令，讓同一個模擬器在量測期間維持它要求的計時精度。
- 改到轉場、骨架換場、開 App 進場、跳章，或宣稱某段工作已離開主執行緒時，用 `tool/frame_budget_compare.sh` 量前後，表寫進 commit message。工作量不由 CI 擋，怎麼跑、怎麼看 `FRAME_WORK` 照 `docs/agents/main-thread.md`「量測工作量」。
- 發測試版前的基本功能檢查由發版流程在 GitHub 的 Android 模擬器上用 Maestro 跑（`docs/agents/release.md`）；只有正式版才出錯時，agent 自己開模擬器重現（`docs/agents/emulator.md`）。
- `third_party/` 是改過的套件，改了記進各自的 `PATCHES.md`。

## Git 與發版

- `beta` 是預設分支，日常改動都進這裡；`main` 只快轉到 `beta` 上使用者用過沒問題的提交，用來發正式版（ADR 0049）。不改寫歷史：versionCode 靠提交數只增不減。
- 只改說明文件（`.md`、`docs/`）時，`git pull --ff-only` 後直接在 `beta` 上改、推，不開分支、不審。
- 程式、測試、CI、hook、`pubspec.yaml`、`website/` 在從 `beta` 開的分支上做，跟著改的文件放同一條分支、一個 PR。發正式版的升版號提交例外（`docs/agents/release.md`）。
- **主線狀態**：`beta` 上不留 `HANDOFF.md`、`TODO.md`（交接與分支步驟只寫在分支上），`PLAN.md` 不寫測試版號；收尾時在同一個 PR 裡刪掉 `PLAN.md` 那一行，不在合併後另補 `docs(plan)` 提交。推送前的 hook（推上 `beta` 時）、PR 與 `beta` 的 `Beta state` 檢查和發版都跑同一支 `tool/beta_state.sh`，沒過時照它印的檔案與行號改。直推 `beta` 時遠端印 "Bypassed rule violations" 是預期的，擋在推送前的 hook。
- commit 與 PR 標題用 Conventional Commits 格式（`fix(reader): …`），本文用繁體中文。
- **收尾**前讀 `docs/agents/finish.md`，CI 通過要**合併**前讀 `docs/agents/merge.md`；使用者說要**發測試版**或**發正式版**時讀 `docs/agents/release.md`。

## 環境

- **同一個資料夾常有好幾個 session**：自己的工作開 repo 外的 worktree，開工前 `git branch --show-current` 確認。預覽伺服器的 port 被佔用就換一個，不結束別人的程序。
- **開分支加 `--no-track`**：這台的 `push.default=upstream`，從 `origin/beta` 開的分支沒加會直接推進 `beta`。
- **新 worktree 的 sqlite3**：公司網路會改掉 sqlite3 套件下載的 `sqlite3.dll`，雜湊核對不過就建不起來。`.githooks/post-checkout` 會從主資料夾複製核對過的一份；建置仍報雜湊不符時，手動複製主資料夾 `.dart_tool\hooks_runner\shared\sqlite3\build\download-*\` 裡最新的那份到 worktree 的同一個位置。
- 碰到這些情況先讀對應的文件：
  - 判斷掉幀是誰造成的、某件工作佔不佔主執行緒：`docs/agents/main-thread.md`
  - 幾個旗標互相牽動、要改成狀態機：`docs/state-machines.md`「做法」，做完在那裡加一列
  - 連手機、拿崩潰日誌或書源、在手機上量效能：`docs/agents/phone.md`
  - 重拍網站畫面或短片、改 README 卡片：`docs/agents/website.md`
  - 用真的書源實跑 AI 修復、回報實跑結果：`docs/agents/ai-repair-runs.md`
  - 用真的書源實跑 AI 找書、回報實跑結果：`docs/agents/ai-find-runs.md`
  - 子代理 worktree 或 T3、Linux 上跑字型或幀預算測試、改 CI 全套測試的跑法、Codex 審查、Python 或 `jq`、重新產生標點字型、對照 Legado、連真網站校驗書源或抓正文：`docs/agents/environment.md`

## Agent skills

### Issue tracker

Issue 放在本 repo 的 GitHub Issues，用 `gh` 操作。見 `docs/agents/issue-tracker.md`。

### Triage labels

使用預設的五個 triage 標籤（`needs-triage`、`needs-info`、`ready-for-agent`、`ready-for-human`、`wontfix`）。見 `docs/agents/triage-labels.md`。

### Domain docs

單一 context：根目錄 `GLOSSARY.md` 加 `docs/adr/`。見 `docs/agents/domain.md`。
