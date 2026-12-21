# 專案規則

Flutter／Dart 專案 `night_reader`，App 名稱「夜讀」，發布 Android `arm64-v8a` APK，另附未簽章的 iOS IPA（ADR 0003）。產品取捨與外觀規則在 `DESIGN.md`，各元件與畫面的規格在 `docs/design/`，改哪裡讀哪份。`PRIVACY.md` 和 App 的「隱私說明」一起改。

## 和使用者的工作默契

- **做到好，自己合併**：交代的事自己做到好，途中看到的警告、同一原因的其他問題一起收掉，不另外問；清單上已拍板、審查與 CI 全過且無未決視覺改動的 `feat/` 一樣驗收完直接收尾、自己合併，只有使用者要反覆打磨的新功能才停在分支等說沒問題再收尾（ADR 0049）。
- **結果寫在對話裡**：使用者不看 PR 與 GitHub Actions，審查發現、修了什麼、CI 與合併結果都寫進回覆。
- **視覺由使用者在圖上選**：新增有畫面的功能，提出計畫時先依 `docs/agents/candidates.md` 用夜讀的實際畫面做幾個不同候選，淺色、深色並排讓使用者選，選定後再實作；全新頁面、改版型、動到 `DESIGN.md` 配色或新視覺風格，也用 `test/support/screenshot.dart` 畫候選（淺色、深色各一組），選定後寫進 `docs/design/`；沿用現有元件與配色的小畫面或微調（加開關、補圖示、既有彈窗組合）直接照 ADR 0030 選最克制的做完、回報附圖即可。要不要做成讀者自己選的設定照 ADR 0030 自己定，預設選最克制的那一種，回報寫明選了什麼。系統畫的畫面與並排比較的做法在 `docs/agents/candidates.md`。版型與動畫只小修，不大改。
- **淺色與深色一起看**：分析配色、框線、陰影與層次時兩邊都寫、都量。
- **使用者說「(adr)」或「寫進 ADR」就當場寫**：這是「定案、以後不要再提」的標記。
- 配色依設計決策與淺深色實際畫面判斷，工具量測只供參考。

## 維護範圍

工作重心是打磨現有功能（改進、UI 精修、互動、精簡、效能、相容性、重構）；全新的功能線要使用者明確提出，談定案時照 `docs/agents/new-feature.md` 走一遍觸點。取捨照 `DESIGN.md`，要違反先改對應的 ADR。評估需求時考量所有讀者，不以使用者本人需不需要為依據。
書源、校驗、規則引擎該怎麼表現拿不準時，照 Legado 原始碼做（位置在 `docs/agents/environment.md`），不自己定標準；夜讀刻意不同的寫在 ADR。

## 開發設定

- 本機快測用 `tool/flutter_test.sh {target}` 或下列專用工具。`{target}` 是測試檔或資料夾，其他參數照接，完整看完錯誤輸出。
- 不同工作區可以並行測試。同一工作區共用建置產物，交給工具排隊。新增測試入口沿用 `tool/test_resources.sh`，用 `bash tool/test_resources_test.sh` 驗證。
- 動畫巡檢用 `bash tool/animation_survey/run_all.sh [區域…]`：固定時鐘逐幀讀實際畫上去的位置、大小與透明度，印出收尾跳變與過程跳變（`JUMP` 開頭的行）。只看工作量在區域前加 `--metrics`。動畫改前改後在兩個提交各跑一次比 `JUMP`，工作量用 `bash tool/frame_budget_compare.sh`。Linux 預設每輪寫到硬碟的 `/var/tmp`。
- 工作量與細節檢查按需執行，固定時鐘逐幀讀取繪製指令、位置與透明度。骨架換場用 `tool/flutter_test.sh --run-skipped -t polish test/polish`，設 `POLISH_VIEW=1` 保留數值，再用 `python3 tool/polish_viewer/build.py <結果目錄>` 產生位置示意圖。
- 合併前檢查：PR 的 CI（`.github/workflows/ci.yml`）
- 高風險：`lib/core/database/`、`lib/core/backup/`、`lib/core/sync/`、`lib/core/storage/`、`lib/core/local_book/`、`lib/core/background_work/`、`lib/core/download/`、`lib/core/source_check/`、`lib/core/source_switch/`、`lib/core/playback/`、`lib/core/comic/`、`lib/core/engine/`、`lib/core/source/`、`lib/core/network/`、`lib/core/ai_repair/`、`lib/core/ai_find/`、`lib/core/diagnostics/`
- 不能改：`lib/**/*.g.dart`

## 驗證

- 本機只跑受影響的測試，在整個 `test/` 搜尋變更的符號與移除的文案。全套由 CI 執行（ADR 0049）。
- 給使用者看畫面：小調整用模擬器的開發模式跑分支、改了就熱重載（`docs/agents/emulator.md`「開發模式」）；候選並排、淺深一起看時用 `test/support/screenshot.dart` 畫成 PNG，對照整個 App 時重拍 `test/screens/`。模擬器只看版面；兩個例外：找卡頓照 ADR 0096 用限速的模擬器（`docs/agents/emulator.md`「找卡頓」），讓使用者挑動畫候選用不限速的 profile 建置（同一份文件「看動畫候選」）。
- 查按鈕跳動、跑閱讀器離線壓測／原路回捲、錄 120 Hz 模擬器正文快滑／長捲品質驗收／CPU 取樣／繪製對照組，或測長捲記憶體：先讀 `docs/agents/perf-verification.md`。
- 改到轉場、骨架換場、開 App 進場、跳章，或宣稱某段工作已離開主執行緒時，用 `tool/frame_budget_compare.sh` 量前後，表寫進 commit message。工作量不由 CI 擋，怎麼跑、怎麼看 `FRAME_WORK` 照 `docs/agents/main-thread.md`「量測工作量」。
- 發測試版前的基本功能檢查由發版流程在 GitHub 的 Android 模擬器上用 Maestro 跑（`docs/agents/release.md`）；只有正式版才出錯時，agent 自己開模擬器重現（`docs/agents/emulator.md`）。
- `third_party/` 是改過的套件，改了記進各自的 `PATCHES.md`。

## Git 與發版

- `beta` 是預設分支，日常改動都進這裡；`main` 只快轉到 `beta` 上使用者用過沒問題的提交，用來發正式版（ADR 0049）。不改寫歷史：versionCode 靠提交數只增不減。
- 只改說明文件（`.md`、`docs/`）時，`git pull --ff-only` 後直接在 `beta` 上改、推，不開分支、不審。
- 程式、測試、CI、hook、`pubspec.yaml`、`website/` 在從 `beta` 開的分支上做，跟著改的文件放同一條分支、一個 PR。發正式版的升版號提交例外（`docs/agents/release.md`）。
- **主線狀態**：`beta` 上不留 `HANDOFF.md`、`TODO.md`（交接與分支步驟只寫在分支上），`PLAN.md` 不寫測試版號；收尾時在同一個 PR 裡刪掉 `PLAN.md` 那一行，不在合併後另補 `docs(plan)` 提交。推送前的 hook（推上 `beta` 時）、PR 與 `beta` 的 `Beta state` 檢查和發版都跑同一支 `tool/beta_state.sh`，沒過時照它印的檔案與行號改。直推 `beta` 時遠端印 "Bypassed rule violations" 是預期的，擋在推送前的 hook。
- commit 與 PR 標題用 Conventional Commits 格式（`fix(reader): …`），本文用繁體中文。
- **不點名網站與平台**：程式與註解、測試名稱與資料、文件、提交訊息、PR 標題與說明都不寫真實的書源網站、內容平台、書名作者、網址與非必要的廠商。針對特定網站做相容或優化時只寫通用行為（例如「部分小說站把廣告夾在正文」），網站細節只留在本機，具體任務具體處理，不預先記錄。測試用 `.test`、`.example`、`example.com` 與虛構的名稱。
- 推送前 hook 與 `Beta state` 跑 `sh tool/host_scan.sh`：網域照 `tool/host_allowlist.txt`（只收保留網域、技術標準與 App 功能必需的服務，不為測試資料加網域），名稱照私人名單（CI 機密 `PRIVATE_NAME_LIST`，本機是主資料夾的 `.local/neutral/names.txt`，名單不進倉庫）。沒過照它印的檔案與行號改；發現名單沒有的站名就加進本機名單，並請主對話更新機密。
- **收尾**前讀 `docs/agents/finish.md`，CI 通過要**合併**前讀 `docs/agents/merge.md`；使用者說要**發測試版**或**發正式版**時讀 `docs/agents/release.md`。

## 環境

- **同一個資料夾常有好幾個 session**：自己的工作開 repo 外的 worktree，開工前 `git branch --show-current` 確認。預覽伺服器的 port 被佔用就換一個，不結束別人的程序。
- 從 `origin/beta` 開分支時加 `--no-track`，避免把主線設為新分支的推送上游。
- Windows 新工作區遇到 sqlite3 下載檔雜湊錯誤，見 `docs/agents/environment.md`。
- 碰到這些情況先讀對應的文件：
  - 判斷掉幀是誰造成的、某件工作佔不佔主執行緒：`docs/agents/main-thread.md`
  - 幾個旗標互相牽動、要改成狀態機：`docs/state-machines.md`「做法」，做完在那裡加一列
  - 連手機、拿崩潰日誌或書源、在手機上量效能：`docs/agents/phone.md`
  - 重拍網站畫面或短片、改 README 卡片：`docs/agents/website.md`
  - 用真的書源實跑 AI 修復、回報實跑結果：`docs/agents/ai-repair-runs.md`
  - 用真的書源實跑 AI 找書、回報實跑結果：`docs/agents/ai-find-runs.md`
  - 清死代碼、找沒有入口的頁面：`docs/agents/dead-code.md`
  - 工作區或 T3、Linux 上跑字型或幀預算測試、改 CI 全套測試的跑法、本機審查工具、Python 或 `jq`、重新產生標點字型、對照 Legado、連真網站校驗書源或抓正文：`docs/agents/environment.md`

## Agent skills

### Issue tracker

Issue 與 triage 標籤放在本 repo 的 GitHub Issues，用 `gh` 操作。見 `docs/agents/issue-tracker.md`。

### Domain docs

單一 context：根目錄 `GLOSSARY.md` 加 `docs/adr/`。見 `docs/agents/domain.md`。
