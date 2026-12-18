# 書源工作由常駐背景 isolate 執行，Cookie 與限流留在主 isolate

規則 JS 和 TLS 握手曾阻塞動畫（ADR 0018）。只搬純計算仍有最長 27 ms 的一幀，見 `docs/research/source-engine-off-main-isolate.md`。因此將抓取和解析一起搬到背景。

由 `BookSourceService` 統一派送詳情、目錄、正文、搜尋、發現與發現分類。四條常駐書源 isolate 的分工、同步等待與網路代理見 ADR 0034。呼叫端的工作仍留在原處，檢查更新和下載另將目錄比對與寫入整段交給背景。

## 共用資料與平台服務

- **資料庫**：主 isolate 用 `DriftIsolate.spawn` 開一個執行查詢的 drift isolate，以 `DatabaseConnection.delayed` 連上；書源 isolate 拿它的連接埠以 `AppDatabase.connected` 連上同一個。書源 isolate 寫進的目錄與書，會更新主 isolate 的 `watch()`。
- **Cookie 檔與書源限流**：在主 isolate。書源 isolate 的請求經由代理的 cookie jar 向主 isolate 讀寫 Cookie，發請求前向主 isolate 借限流紀錄、結束時交回。
- **WebView**：平台發給 Dart 的訊息只送到主 isolate（背景 isolate 的 `setMessageHandler` 直接丟錯），網址選項 `webView` 與 `java.webView` 由書源 isolate 請主 isolate 渲染（`BackstageWebView.delegate`）。
- **紀錄**：`AppLog` 在書源 isolate 的紀錄與提示送回主 isolate（`AppLog.delegate`）；沒被接住的錯誤寫進主 isolate 的錯誤紀錄。
- **記憶體快取**：`CacheManager` 和 `CookieStore` 的記憶體寫入非同步轉送，轉送到達前可能讀到舊值。
- **繁簡字典與規則的 fetch polyfill**：背景 isolate 沒有 `rootBundle`，由主 isolate 讀好傳過去（`flutter_js` fork 的 `fetchPolyfillSource`，`PATCHES.md` 的 `nightreader.4`）。

送過去的書與章節是複本。規則會直接改它們（`book.putVariable`、`book.tocUrl = …`，下一步的規則再讀出來），所以 `BookSourceService` 跑完後把規則能改的欄位裡、這次有變的抄回呼叫端的物件，和在主 isolate 原地執行時一樣；同一段時間裡畫面改了規則沒動的欄位（例如閱讀進度），不會被複本的舊值蓋掉。

同步規則 JS 可能讓一條書源 isolate 停住數秒。Cookie 和限流留在主 isolate，WebView 與其他請求才不必排在這段工作後面。

## 考慮過的做法

- **在每個呼叫端各自改成 `SourceIsolate.run`**（第一批搜尋的做法）：十幾個呼叫端，每個都要記得；改在 `BookSourceService` 一處，測試注入的假書源服務照樣在原地執行。
- **跑完把整本書抄回呼叫端**：會蓋掉這段時間裡畫面改的閱讀進度與設定。
- **兩個 isolate 各開一個資料庫連線**：一邊的寫入不會更新另一邊的 `watch()`（drift 文件 Isolates），書架看不到書源 isolate 寫回的更新。
- **每個工作都開新的 isolate**：搜尋一次可能有上百個書源，反覆啟動、連資料庫和建立 JS 環境代價太高。書源校驗、登入和 AI 修復等需要獨立結束的工作才用臨時 worker。
- **只靠 `ParseWorker`**（2026-10-14 起把只做計算的解析交給另一個背景 isolate）：搬不走用到網路、Cookie、快取的規則 JS 與 TLS 握手。書源工作都搬進書源 isolate 後，它只剩書源 isolate 開不起來時才用得到，使用者 2026-10-19 決定拿掉，連同它的 `JsBridgeGuard`。

## Consequences

- 書源的網路、TLS、解析與規則 JS 都不在主 isolate；主 isolate 還要合併搜尋結果、寫搜尋快取、存目錄與正文、更新畫面。目錄（上千章）與正文要從書源 isolate 複製回主 isolate。
- 送進書源 isolate 的工作連同捕捉的變數一起複製過去，要在只捕捉資料的頂層函式裡建立（`CODING_STANDARDS.md`）。
- 某一條啟動失敗時，分派給該條的工作改在原地執行，可能影響畫面。未啟用書源 isolate 時也在原地執行。開啟斷言時仍會驗證工作能否送出。
- 新的書源工作加在 `BookSourceService`，工作在只捕捉資料的頂層函式裡建立；搜尋的 `filter`、`shouldBreak` 也一樣。規則能改的書與章節欄位只列在 `lib/core/engine/rule_data_fields.dart`，JS 寫入與跑完抄回都照它，新增欄位只改這裡。
- 結果很大又不必回到畫面的（例如檢查更新的目錄），在書源 isolate 寫進資料庫，只傳回摘要。背景下載也一樣（2026-10-19）：比對缺哪些章、逐章抓取與寫入都在書源 isolate，主 isolate 只收章節序號與網址、每章成敗。
