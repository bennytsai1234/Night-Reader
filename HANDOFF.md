# 交接：fix/txt-sync-streaming

- 目標：PLAN「安全邊界」最後一條：TXT 分章與同步本地書原檔改成分段讀寫，TXT 上限 800 MiB、EPUB 原檔與漫畫一話維持 128 MiB（做法見提交 5209cedf 的說明）。同段另三條已合併（#731 備份逐檔還原、#732 書源下載檔串流、#733 iPhone 執行時限）。
- 做到哪：實作完、快測過、已併最新 beta 並推上；還沒審、沒開 PR。
- 下一步：照 review 交 DeepSeek V4.1 Flash max 審（寫程式的是 Opus），重點：新分章與 `test/support/txt_split_reference.dart` 的舊切法結果一致、同步上傳下載的取消／超限／重送不留半成品、兩分鐘沒動靜的逾時。修完開 PR → CI → 照 docs/agents/merge.md 合併。
- 收尾：合併前刪本檔；PLAN.md 刪這一行；改 ADR 0094 的上限表（TXT 800 MiB）與「後果」段（四條都做完，先載入 writing-for-agents）。
- 坑：Windows 上 `test/core/sync/local_book_sync_test.dart` 3 項、`sync_base_storage_test.dart` 1 項因檔案被占用失敗，乾淨 beta 一樣，CI（Linux）不受影響。
- 坑：T3 派審查的 worktree 從 beta 開，交代裡要先 `git fetch origin fix/txt-sync-streaming` 再 checkout。
