# 交接（2026-12-02 下班）

- **目標**：#693 資源上限分四批做（PLAN.md 那一行）；#691 第 4、5、7 項已合併（#704），#686 只剩 #693。
- **做到哪**：第 4 批書源程式時間與記憶體（Opus，`fix/resource-limits-rule-js`）、第 1 批壓縮檔（DeepSeek，`fix/resource-limits-archive`，只量了樣本、`lib/` 還沒動）做到一半，已 `wip` 推上分支，提交本文寫了各自的進度與下一步。第 2 批本地書與同步、第 3 批網路回應還沒派。
- **交代與挑毛病報告**：這台電腦 `.local/693/`（`693-b{1..4}.full.txt` 是各批完整交代，`critique.md` 是 Gemini 的報告）；換機器時照 PLAN 那一行與 `gh issue view 693` 重寫。
- **踩過的坑**：這台記憶體常低於 6GB（別的專案的 Gradle daemon 佔約 4GB），一次只能多派一個；Windows 的 QuickJS DLL 沒有中斷處理器，純 JS 中斷只在 Linux CI 測得到；第 3、4 批都會改 `source_checker.dart` 的 `_neverRetried`，合併時注意。
- **第 4 批另外要處理**：規則 `setTimeout` 的回呼在規則結束後才跑、不受時限管（Legado 沒有，考慮拿掉）；會逾時的替換規則 `@js:` 每章都等滿 30 秒；換源搜尋多加了 20 秒時限（範圍外，決定留不留）；圖片解密進 JS 的記憶體峰值還沒量。
- **下一步**：分別在兩條分支接手（讀分支頭的 `wip` 本文）做完，各自照 `review` 交 GPT-6 Luna（DeepSeek 寫的）／DeepSeek（Opus 寫的）審，開 PR 合併；再派第 2、3 批；四批都合併後在 beta 寫 ADR「資源上限」，刪掉本檔。
