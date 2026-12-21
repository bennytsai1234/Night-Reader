# 清死代碼與沒有入口的頁面

- **以 `flutter analyze` 為準**：看 `unused_element`、`dead_code`、`unused_import`。程式圖譜的 degree-0 幾乎全是誤判（isolate 入口、test 與 tool 的 `main`、靜態工具類、Riverpod／JSON codegen 的引用都會被標成沒人用），不據此刪。
- **找沒有入口的頁面**：導航是命令式 `Navigator.push`，沒有具名路由（`lib/` 裡沒有 `pushNamed`、`onGenerateRoute`、`routes:`）。頁面類別名在自己的定義檔之外 grep 不到，就是沒有入口。
- **barrel 檔**：`export 'foo.dart';` 寫的是檔名不是類別名，grep 類別名抓不到；刪檔後 analyze 報 `uri_does_not_exist` 就去找 barrel。
- **靜態工具類**跨檔零引用才是真的沒用；當回傳型別用的類別、同檔裡被推送的頁面不算。
- **順序**：先跑 analyze，再 grep 驗證，最後跑受影響的測試。`lib/**/*.g.dart` 不手改，用 `dart run build_runner build` 重新產生（CI 有「Drift code is current」檢查）。
