# 發版

為什麼見 ADR 0002、0049。

新發布的提交先過 `tool/beta_state.sh`（`android-release.yml` 發布前跑，沒過就不發；補發已打 tag 的版本不查）：`beta` 上有交接檔、分支待辦或 `PLAN.md` 寫死測試版號時，照它印的檔案與行號在 `beta` 改好再發。升版號與只改文件的提交直接推 `beta`，由推送前的 hook 跑同一支檢查；`beta` 的必過檢查對管理員直推只印 "Bypassed rule violations"，這是預期的。

## 發測試版

使用者說「發測試版」才做。

1. `git pull --ff-only`，看 `beta` 最後一次 CI 與主線狀態：`gh run list --branch beta --workflow ci.yml -L 1`、`gh run list --branch beta --workflow beta-state.yml -L 1`；主線狀態沒過就照它印的檔案與行號在 `beta` 改好推上。還在跑就在同一輪裡前景等（`gh run watch <run> --exit-status`，逾時設 10 分鐘），不放背景，原因見 `plan` 技能「收尾合併清單」第 6 條。
2. 失敗就先修：開小分支修、開 PR、等 CI、照 `docs/agents/merge.md` 合併，再回到第 1 步；某個 PR 本身的邏輯一時修不好，就 `git revert` 它的合併提交推上 `beta`，告訴使用者它要回去重做。
3. 通過就 `gh workflow run android-release.yml --ref beta -f channel=test`，等它的 `Android smoke` 那一項：GitHub 的 Android 模擬器先裝規劃時選定的已發布版本，等書架出現才蓋上這版，用 Maestro 照讀者的操作走過書架、我的、閱讀偏好、發現（`.maestro/smoke.yaml`），確認抵達各頁、沒有「這部分無法顯示」，且能讀取日誌目錄並確認沒有崩潰日誌才算過。沒過就看 artifact `android-smoke` 裡卡住那一步的截圖與畫面上的字，照第 2 步修好再回來。使用者說這次不用就跳過。
4. `gh workflow run android-release.yml --ref beta -f channel=beta`（沒有 App 改動時照常結束、不發），確認開始建置就走，不等 APK。
5. 回報這一批發了哪些 PR；其中兩兩改到同一個模組的組合列出來，請使用者試的時候特別看它們一起用的樣子。

## 發正式版

使用者說要發才做。

1. `sh tool/changelog.sh titles v<上一個正式版> origin/beta` 列出上一個正式版之後的改動，主對話自己拿 `website/index.html` 逐段對照這份清單與程式，不符的照一般流程開 PR 修好；網站每張功能卡片維持一句，只補讀者一眼看得出的功能。
2. 在 `beta` 推一個只改版號的提交（`release: bump version to X.Y.Z`）：`pubspec.yaml` 的 `version` 升到還沒發布的版本（只寫 `X.Y.Z`，versionCode 由 CI 取提交數），`CHANGELOG.md` 最上面加 `## X.Y.Z`，從那份清單整理成一兩句介紹加最多八條平鋪條列，照 `AGENTS.md`「不點名網站與平台」不寫具名書源與網址。發版時 `tool/changelog.sh validate` 用機密 `PRIVATE_NAME_LIST` 比對私人名單，拿不到名單就失敗。
3. 這個提交的 CI 通過後，`git push origin <這個提交>:main` 快轉 `main`。CI 建置簽章 APK、打 `vX.Y.Z` tag、以 `## X.Y.Z` 當說明發 Release。確認 Android Release 開始建置就走。

`v*` tag 只由 CI 建，本機不建也不推。`channel=test` 的手動執行與 `internal-test/**` 分支只建測試 APK，不打 tag、不發布。

IPA 要先過 iPhone 模擬器的操作檢查（含 TXT 正文可見）及 JavaScriptCore 逾時後繼續執行的檢查（ADR 0003）。沒過時那一版只有 APK：看發版紀錄裡 `iOS simulator smoke test` 那一項，它印出卡在哪一步與當時畫面上的字，失敗時另存一張模擬器截圖（artifact `ios-smoke-screenshot`）。
