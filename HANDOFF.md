# 交接：設計語言盤點

- **目標**：從真畫面、程式數值、規範與 ADR 反向萃取夜讀的設計語言，做成分類看板給使用者定位（PLAN.md「設計語言盤點」）；行為清單已在 `docs/proposals/baseline-interaction.md`。
- **做到哪**：補拍 15 個狀態畫面與元件數據已合併（#766）；看板、量測程式與報告在 `tool/design_audit/`，看板圖片指向和 `board` 同層的 `shots/`，在家要先重拍。動畫錄影 12 區錄完 5 區，公司那份截圖與錄影已丟。
- **下一步**：1) 把 `tool/design_audit/` 搬到 repo 外的資料夾（例：`<資料夾>/tools`、`board`、`reports`），改 `shoot_all.sh` 開頭的 `W` 與 `OUT` 後跑它重拍 18 組；2) `python -I check_rules.py <shots/組> <輸出.json>`、`python -I layers.py <shots 根> <輸出.json>` 重量；3) `NR_SURVEY_ROOT=<資料夾>/survey bash tool/animation_survey/run_all.sh` 錄全 12 區動畫（約 2 小時以上，背景跑）；4) 開看板給使用者分類，定了再給第 ④ 步計畫。
- **踩過的坑**：截圖環境玻璃預設霧面，照 App 預設要給 `SHOT_GLASS=solid`；可點範圍取自語意樹，可能比實際小，要對圖；`spacing_bands.py` 量的是字的筆畫，頁首多一列會拉開距離。
- **收尾**：看板分類定了，repo 外的資料夾移到資源回收筒，這條分支與 `tool/design_audit/` 不合併、直接刪。
