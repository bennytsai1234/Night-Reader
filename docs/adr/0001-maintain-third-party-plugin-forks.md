# 自行維護 flutter_tts、flutter_js、file_picker、xpath_selector 四個 fork

為了支援 AGP 9，夜讀從 `1cf0d5d` 起自行維護前三個外掛。#21 移除未使用的平台程式碼，#57 恢復 iOS 支援。`flutter_tts` 和 `file_picker` 註冊 Android 與 iOS 外掛，`flutter_js` 只註冊 Android 外掛，在 iOS 直接呼叫系統的 JavaScriptCore（ADR 0003）。

為相容 Legado 書源的 JsoupXpath 寫法，#214、#217 引入純 Dart 的 `xpath_selector`，後續擴充運算式、函式與節點選取。`dependency_overrides` 讓 `xpath_selector_html_parser` 也使用這份實作。

## Consequences

- 四個套件都放在 `third_party/`，跟專案一起格式化與分析。`flutter pub upgrade` 不會升級本機套件。採用上游改動時手動比對，來源雜湊與修補紀錄留在各自的 `PATCHES.md`。
- Linux 和 Windows 的 QuickJS 測試缺少 `test/fixtures/quickjs/` 橋接庫時直接失敗。其他平台可跳過，個別測試也會依橋接庫支援的功能決定是否執行。
