# Android 只發布 arm64-v8a，iOS 只附未簽章 IPA

Android 只發布 `arm64-v8a` APK。#57 恢復 iOS 支援，提供未簽章 IPA，安裝者自行簽章。

## Consequences

- 發版流程並行建置 IPA 和執行 iPhone 模擬器檢查（#752）。兩者都成功且 APK 已發布，才把 IPA 附在同一個 Release。iOS 失敗不影響 Android 發布。
- `integration_test/ios_smoke_test.dart` 在開發版驗證書架、匯入 TXT、正文顯示與閱讀偏好，無法涵蓋正式版獨有的問題。
- iOS 使用系統 JavaScriptCore，Android 使用 QuickJS。模擬器另驗證逾時規則能中止，且同一個書源 isolate 能繼續執行。其他跨引擎差異仍需個別驗證。
- iOS 未提供 App 內更新、從其他 App 分享進來或從系統檔案直接開書。
- iPhone 系統啟動畫面固定純黑。夜讀接手後，視窗與啟動畫面套用本機記住的頁色（ADR 0017）。
