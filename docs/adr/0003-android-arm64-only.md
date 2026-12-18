# Android 只發布 arm64-v8a，iOS 只附未簽章 IPA

夜讀的 Android 版只發布 `arm64-v8a` APK（`android-release.yml` 用 `--split-per-abi --target-platform android-arm64`）。

iOS：2026-10-10 曾移除 `ios/`，因為三個 fork 只剩 Android 實作、CI 也不建 iOS。2026-10-14 推翻這個決定，使用者要在 GitHub 上提供 iOS 版：重建 `ios/`（bundle id `com.inkpage.reader`），三個 fork 補回 iOS 實作，`android-release.yml` 和 APK 同時用 macOS 建一份未簽章的 IPA，等 Android 版發出後掛在同一個 Release，測試建置時存成 artifact。

不簽章，因為沒有 Apple 開發者帳號；有 iPhone 的人自己用 AltStore 或 Sideloadly 以 Apple ID 簽章安裝（免費帳號每 7 天要重簽）。開發者沒有 iPhone：發版時 `android-release.yml` 先在 iPhone 模擬器上打開夜讀，走一遍進書架、匯入一本 TXT、確認正文出現且遮罩已掀開、進「閱讀偏好」（`integration_test/ios_smoke_test.dart`），沒過就不附 IPA（建好了也不附）。模擬器只跑得了開發版，只有正式版才出的錯抓不到。

## Consequences

- iOS 的 JS 引擎是系統的 JavaScriptCore（`flutter_js` 的 `getJavascriptRuntime()` 依平台選擇），Android 與測試用 QuickJS；模擬器另驗證 JavaScriptCore 能中止逾時規則、同一條書源 isolate 能繼續執行。其他跨引擎行為差異仍需個別驗證。
- iOS 原生端只實作長按斷詞與電量（`ios/Runner/AppDelegate.swift`）。狀態列與挖孔高度不需要：iOS 隱藏狀態列時安全區域不變。App 內更新、分享進 App（需要 Share Extension）與用檔案開啟書籍（需要宣告文件類型）在 iOS 上沒有。
- iOS 建置失敗或模擬器檢查沒過，都不會擋下 Android 發布：附上 IPA 排在 Android 版發出之後，Release 已經建立時只是少一個附件。
- iPhone 系統啟動畫面在 `ios/Runner/Assets.xcassets/LaunchBackground.colorset` 固定純黑。夜讀接手後，視窗與啟動畫面套用本機記住的頁色（ADR 0017）。
