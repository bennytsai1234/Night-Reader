# 對外版本由 GitHub Actions 建置與發布，版本標籤只由 CI 建立

本機可建置開發與量測版本。對外 APK 由 `.github/workflows/android-release.yml` 建置與簽章，簽章金鑰與密碼只放在 GitHub Actions secrets。建置與完整驗證並行，兩者都通過才發布。本機不建立或推送 `v*` 標籤。

正式版從 `main` 發布，快轉到尚未發布的新版本號時觸發。測試版從 `beta` 手動觸發。只建置的測試流程不發布。分支、授權與版號見 ADR 0049，平台與 iOS 附件條件見 ADR 0003。
