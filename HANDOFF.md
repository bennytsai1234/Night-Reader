# 交接：fix/txt-sync-streaming

- 目標：PLAN「安全邊界」最後一條：TXT 分章與同步本地書原檔改成分段讀寫，TXT 上限 800 MiB、EPUB 原檔與漫畫一話維持 128 MiB（做法見提交 5209cedf）。同段另三條已合併（#731、#732、#733）。
- 做到哪：實作完、快測過、已併最新 beta；DeepSeek 已審完（NEEDS_CHANGES，分章對照、位移、同步取消／超限／重送都確認沒問題），還沒修、沒開 PR。
- 要修 1：`webdav_sync_store.dart:268`、`google_drive_sync_store.dart:350` 的 transfer `receiveTimeout` 用了 `syncTransferIdle`（2 分鐘），它同時管「等回應標頭／第一個 byte」：大檔送完伺服器處理超過 2 分鐘就誤判逾時。改回 10 分鐘，body 的 2 分鐘閒置另做（上傳沿用 `SyncUploadFile.idle`，下載在 `saveSyncDownload` 外包 `Stream.timeout`）。
- 要修 2：App 被殺時 `local_book_sync.dart` 的暫存（`upload_*.txt.gz`、`download_*.txt.gz`、`comic_sync/`）留在 cache；一次同步開始時清掉舊的。
- 另開一行進 PLAN：`export_book_service.dart:98` 匯出全書仍整本放 StringBuffer，800 MiB 的 TXT 匯出會爆記憶體。
- 收尾：修完跑 `test/core/sync/` 快測 → 開 PR（審查段寫上面）→ CI → 照 docs/agents/merge.md 合併；合併前刪本檔、PLAN.md 刪這一行、改 ADR 0094 上限表（TXT 800 MiB）與「後果」段（先載入 writing-for-agents）。
- 坑：Windows 上 `local_book_sync_test.dart` 2–3 項、`sync_base_storage_test.dart` 1 項因檔案被占用失敗，乾淨 beta 一樣，CI（Linux）不受影響。
