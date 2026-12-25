import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 搜尋可能已交出部分結果，但仍有書源和資料庫寫入尚未完成。
class PendingSearches {
  final _searches = <Future<void>>[];

  void track(Future<void> settled) {
    // 錯誤可能早於收尾發生。先接住，再由 wait 一起回報。
    settled.ignore();
    _searches.add(settled);
  }

  Future<void> wait() async {
    await Future.wait(_searches);
  }
}

/// 每項測試一份空的書源與搜尋紀錄；結束時等搜尋都收尾才關資料庫。
PendingSearches searchesInMemory() {
  final writes = PendingSearches();
  late AppDatabase db;
  setUp(() async {
    writes._searches.clear();
    SharedPreferences.setMockInitialValues({});
    await GetIt.instance.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    GetIt.instance
      ..registerSingleton<BookSourceDao>(BookSourceDao(db))
      ..registerSingleton<SearchBookDao>(SearchBookDao(db));
  });
  tearDown(() async {
    try {
      await writes.wait();
    } finally {
      await db.close();
    }
    await GetIt.instance.reset();
  });
  return writes;
}
