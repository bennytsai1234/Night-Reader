# 交接（2026-12-02 晚）

- **目標**：把 `PLAN.md` 剩下的事做完、要審的審一次、開 PR、CI 過就自己合併（使用者說直接合併，不用等他看）。實作派 DeepSeek V4.1 Flash max，一條分支一個執行工。
- **已合併**：#705 清除快取、#706 書架分組、#707 選取按鈕中文化、#708 同步與本地書上限、#709 跳章失敗卡住、#710 壓縮檔上限、#711 三個入口、#712 書源程式上限。
- **先做**：#713 AI 找替換規則（`feat/ai-replace-rule`，審過兩次、都修了）CI 剩一項在跑，全過就合併（`docs/agents/merge.md`），刪 `PLAN.md` 那一行。
- **停手交接的分支**（做到哪、下一步都在各分支頭 `wip` 提交的本文，`git log -1 --format=%B origin/<分支>`）：`fix/resource-limits-network`（#693 最後一批，只定了做法與暫定上限，還沒改程式；做完交 GPT-6 Luna 審）、`fix/animation-jumps-pages`（跳變第 1、2、3、8、9 項，原因是推測、還沒修）、`fix/animation-jumps`（跳變第 4–7 項：第 7 項原因找到、第 6 項是推測；第 4、5 項是 `docs/design/loading.md` 選定的做法造成的，要改得動兩個共用骨架元件、影響約 38 頁，不硬做，只小修「更新紀錄」那一段，其餘回報給使用者決定）、`fix/selection-polish`（選取體驗八項，核對完、做法定了、還沒改）、`perf/frame-budget-sweep-2`（掉幀：這台的 `cpu-quiet.service` 把處理器鎖在 2.7GHz 是換分頁超過上限的主因，沒改程式）。
- **使用者已決定**：量掉幀與動畫前後時暫停 `cpu-quiet.service`、量完恢復（要 sudo，用 `request_secret` 拿密碼）；書架分組跟著同步要做——每個分組給不會變的識別碼、資料庫加欄位升版號、新開一個同步檔，分兩個 PR，同名分組首次同步自動併、本地書分組這版不同步，動手前照 `plan` 交 Codex 檢查難回頭的操作（Codex 額度用完時照 `delegate` 的備案），合併前交另一家模型審。
- **踩過的坑**：Codex 額度用完；新檔要過 `dart run tool/file_names.dart`；併 beta 時 `docs/adr/README.md`、`docs/design/screens.md` 常衝突，兩邊都留；改到 `android/`、`ios/` 另跑 `android-release.yml`（channel=test）；動畫的前後量測全機同時只能跑一個。
- **收尾**：#693 最後一批合併後在 beta 寫 ADR「資源上限」（四批的數字與依據）、刪 `PLAN.md` #693 那一行；`PLAN.md` 補上各批列的「建議另做」（TXT 分章串流、同步上傳串流、備份逐檔還原、iPhone 引擎自帶時限）；全部做完刪掉本檔。
