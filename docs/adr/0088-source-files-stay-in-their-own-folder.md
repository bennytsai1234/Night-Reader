# 書源程式只碰得到自己的檔案資料夾，叫出的網頁只開網站

書源的規則 JS 是別人寫的程式，跑在夜讀裡。檔案函式（`java.getFile`、`readFile`、`readTxtFile`、`deleteFile`、`downloadFile`、`unzipFile`、`getTxtInFolder`、`importScript`、`java.io.File`）的寫法照 Legado，以下三處刻意和 Legado 不同；jsLib 物件照 Legado `SharedJsScope` 只載入網址，不讀手機上的檔。

## 決定

- **路徑只能在書源的檔案資料夾裡**：檔案函式的路徑都相對暫存資料夾裡的 `source_files`（`AppStoragePaths.sourceFilesDir`），解開捷徑後跑出這個資料夾就丟「非法路徑」。Legado 相對 `externalCache`，放行到它的上一層，那是外部儲存的 App 資料夾，沒有設定與資料庫。夜讀的暫存資料夾在內部儲存：它裡面有 App 內更新的安裝檔與備份暫存，上一層就是設定（AI 服務金鑰、WebDAV 密碼）與資料庫（各網站的 Cookie、登入資料）。照 Legado 放行到上一層，書源讀得到這些，也能用 `java.ajax` 送出去。
- **`downloadFile` 的 `type` 只當副檔名**：網址選項的 `type` 帶 `/`、`\` 時不下載，丟「非法路徑」。檔名是 `<網址的 md5>.<type>`，type 帶路徑就能把書源自己給的內容寫到任何位置。Legado 照接。
- **書源叫出的網頁只開 `http`、`https`**：背景網頁（`webView`、`java.webView`）與登入、網頁驗證的瀏覽器，網址或 `baseUrl` 不是 `http`、`https` 時不打開，Android 的 WebView 也關掉讀手機檔案與 `content://`。這些網頁的內容會交回書源；Android 10 以前的 WebView 預設讀得到 `file://`。

## 考慮過的做法

- **範圍縮回暫存資料夾本身**：暫存資料夾裡還有更新的安裝檔、備份暫存與匯出的檔，書源一樣碰得到。
- **照 Legado 改用 `externalCache`**：iOS 沒有外部儲存，外部儲存沒掛載時 Legado 自己也退回內部的暫存資料夾，問題還在。

## 後果

- 書源寫 `../` 跑出 `source_files` 的檔案操作會失敗；Legado 書源沒有依賴暫存資料夾裡其他東西的寫法。
- 升級前書源下載在暫存資料夾根目錄的檔案不再讀得到，書源會重新下載。
- 書源彼此之間的檔案不分開：`source_files` 是所有書源共用的；`cache.*`、`java.getCookie` 照 Legado 讀得到別的書源存的東西與別的網站的 Cookie，登入資料與書源變數分開存（ADR 0089）。
