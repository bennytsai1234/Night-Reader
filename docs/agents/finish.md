# 收尾

收尾依 `plan` 技能與 ADR 0049，審查依全域指示與 `review` 技能。

- 多個狀態互相牽動時，先依 `docs/state-machines.md` 釐清狀態與轉換。
- 核對 `AGENTS.md` 的高風險範圍。新增功能依 `docs/agents/new-feature.md` 檢查相關觸點，特別留意備份與同步是否遺漏。
- **PR**：目標 `beta`；說明照 `pr` 技能用繁體中文寫，有審查就寫一段「審查」（發現了什麼、核對結果、修了哪些、沒修的為什麼）。
- **不點名**：提交訊息、PR 標題與說明、測試與文件照 `AGENTS.md`「不點名網站與平台」只寫通用行為；推送前跑過 `sh tool/host_scan.sh`。
- **PR 標題**：改到 App 內容的 PR，標題去掉 `fix(reader): ` 這類前綴就是測試版說明的一行。寫一般讀者看得懂的一句，不寫內部實作，145 字以內，`pr-title.yml` 會檢查。App 行為沒變的（例如只改註解、只改發版設定）在 PR 說明裡單獨一行寫 `Release-Notes: none`，就不進測試版說明。
- **PLAN.md 與交接檔**：同一個 PR 裡刪掉 `PLAN.md` 登記這條分支的那一行；還有剩下的工作就把那行改寫成剩下的、拿掉這條分支名（一行登記好幾條分支時只拿掉這條的名字）。分支上的 `PLAN.md` 沒有那一行時，先把 `origin/beta` 併進來再改。分支上的 `TODO.md`、`HANDOFF.md` 也在這個 PR 裡刪掉。合併後不另補 `docs(plan)` 提交。PR 的 `Beta state` 檢查合併結果，沒做到就不過。
- **等 CI**：開 PR 後用 T3 的 PR 監看（`watch_pull_request`），結束這一輪；喚起時有一項失敗就看原因、修好重推，全部通過就照 `docs/agents/merge.md` 合併。
- **改到 `android/`、`ios/` 的原生程式**：PR 的 CI 不建置 APK，Kotlin 編不編得過要另外跑 `gh workflow run android-release.yml --ref <分支> -f channel=test`（只建 APK 與 IPA、不發布），通過才合併。
