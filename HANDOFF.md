# 交接（2026-12-02 晚）

- **目標**：把 `PLAN.md` 上的事用代理並行做完、審過、開 PR、CI 過就合併。
- **已合併**：#705 清除快取、#706 書架分組、#707 選取按鈕中文化、#708 同步與本地書上限、#709 跳章失敗卡住、#710 壓縮檔上限、#711 三個入口。
- **等 CI，過了就合併**：#712 書源程式上限（`fix/resource-limits-rule-js`）、#713 AI 找替換規則（`feat/ai-replace-rule`，使用者已說直接合併）；兩條都審過、修過，不用再審。
- **代理做到一半**（各在 `~/.t3/worktrees/Night-Reader/` 自己的工作區，沒提交）：`fix/resource-limits-network`（#693 最後一批，疊在 #712 的分支上，做完併 beta、交 GPT-6 Luna 審）、`fix/animation-jumps`（跳變第 4–7 項）、`fix/animation-jumps-pages`（第 1、2、3、8、9 項）、`perf/frame-budget-sweep`（掉幀分析）、`fix/selection-polish`（選取體驗八項）；另有唯讀的「書架分組跟著同步」計畫。
- **踩過的坑**：Codex 額度用完（GPT 6.2 sol 派不出去）；新增的檔要過 `dart run tool/file_names.dart`；新功能各加一行 ADR 索引，併 beta 時 `docs/adr/README.md` 常衝突、兩邊都留；改到 `android/`、`ios/` 要另跑 `android-release.yml`（channel=test）。
- **下一步**：各分支回報後照 `docs/agents/finish.md` 驗收、要審的審一次、開 PR 合併；#693 四批都合併後在 beta 寫 ADR「資源上限」、刪掉 `PLAN.md` 那一行與本檔。動畫兩條分支的前後量測等這台沒有別的工作時再跑一次。
