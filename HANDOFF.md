# 交接（2026-12-09 下班）

- 目標：PLAN.md 第 5 項「找卡頓」先寫定量法（電腦幀上限 8ms、不換算成手機），並把回收記憶體開關的兩個時間搬進節奏表、手指拖著也開；計畫使用者已確認。
- 做到：這條分支（PR #761）的文件與量測工具都改好、快測全過，CI 剛開始跑；開關那批（170cde1d）已推上 feat/animation-rhythm（PR #755，等使用者看過錄影才合併，不自己合）。
- 下一步 1：刪掉這份 HANDOFF.md 推上，#761 的 CI 全過就照 docs/agents/merge.md 合併（只動工具、測試、文件，不審）。
- 下一步 2：合併後把 beta 併進 feat/animation-rhythm 並推上。兩邊都改了 ADR 0029、0036、0037、ADR 索引、main-thread.md、CODING_STANDARDS.md、GLOSSARY.md：量法以這條為準（電腦當較慢的手機、8ms、不換算，修不修由使用者定），節奏表分支其他改動保留。
- 下一步 3：向使用者回報 #755 那次推送的 CI 結果。
- 坑：這台 push.default=upstream，feat/animation-rhythm 沒設 upstream，要用 `git push origin feat/animation-rhythm:feat/animation-rhythm`；比較表的「超過 8ms」只認 8 或 8.0ms 的寫法，上限再改要一起改 tool/frame_budget_compare.sh。
