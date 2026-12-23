import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/download/download_service.dart';
import 'package:night_reader/core/source_switch/source_switch_operation_lease.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/storage/book_storage_service.dart';

/// 移出 [book]，停在等下載收尾、還沒從書架拿掉的時候做 [meanwhile]，再讓移出做完。
/// 傳回 [meanwhile] 的結果；兩邊互等時測試會逾時。
Future<T> duringDiscard<T>(
  AppDatabase db,
  Book book,
  Future<T> Function() meanwhile,
) async {
  final downloads = _HeldDownloads();
  final discarded = BookStorageService(
    bookDao: BookDao(db),
    chapterDao: ChapterDao(db),
    downloadService: downloads,
  ).discardBook(book);
  await downloads.reached.future;
  final result = meanwhile();
  // 讓 [meanwhile] 走到書架上還看得到這本書的那一步。
  await Future<void>.delayed(const Duration(milliseconds: 100));
  downloads.release.complete();
  final (value, _) = await (result, discarded).wait;
  return value;
}

class _HeldDownloads extends Fake implements DownloadService {
  final reached = Completer<void>();
  final release = Completer<void>();

  @override
  Future<SourceSwitchOperationLease> quiesceForSourceSwitch(Book book) async {
    reached.complete();
    await release.future;
    return _Lease();
  }
}

class _Lease extends Fake implements SourceSwitchOperationLease {
  @override
  Future<void> retireInTransaction(AppDatabase database) async {}

  @override
  void committed() {}

  @override
  void rolledBack() {}
}
