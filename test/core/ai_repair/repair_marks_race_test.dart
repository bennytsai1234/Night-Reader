import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/ai_repair/source_repair_batch.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 讀出書源之後、寫回之前，別處（同步、書源編輯）剛好也來寫。
class _RacingDao extends BookSourceDao {
  _RacingDao(super.db);
  Future<void> Function()? onRead;
  Future<void>? other;

  @override
  Future<BookSource?> getByUrl(String url) async {
    final source = await super.getByUrl(url);
    final race = onRead;
    onRead = null;
    // 別處的寫入不在這裡的交易裡。
    if (race != null) other = Zone.root.run(race);
    return source;
  }
}

/// 標記書源時，別處同時改了或刪了這個書源：別處的不能被蓋掉，
/// 刪掉的不能被加回來（同校驗寫回，`check_source_writeback_test.dart`）。
void main() {
  const url = 'https://a.example';
  late AppDatabase db;
  late _RacingDao dao;

  setUp(() async {
    await GetIt.instance.reset();
    SharedPreferences.setMockInitialValues({});
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    db = AppDatabase.forTesting(NativeDatabase.memory());
    registerDatabase(db);
    await GetIt.instance.unregister<BookSourceDao>();
    dao = _RacingDao(db);
    GetIt.instance.registerSingleton<BookSourceDao>(dao);
    await dao.upsert(source());
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  Future<void> editElsewhere() => db.customStatement(
    'UPDATE book_sources SET searchUrl = ? WHERE bookSourceUrl = ?',
    ['/new?q={{key}}', url],
  );
  Future<void> deleteElsewhere() => db.customStatement(
    'DELETE FROM book_sources WHERE bookSourceUrl = ?',
    [url],
  );

  final marks = <String, Future<void> Function()>{
    '「AI 修不好」': () => markAiUnfixable(source(), 'site_unstable'),
    '「網站失效」': () => markSiteGone(source(), '網域查不到'),
  };
  for (final MapEntry(key: name, value: mark) in marks.entries) {
    test('marking $name keeps rules changed elsewhere meanwhile', () async {
      dao.onRead = editElsewhere;
      await mark();
      await dao.other;
      final saved = (await dao.getByUrl(url))!;
      expect(saved.searchUrl, '/new?q={{key}}');
      expect(saved.hasGroupTag(abnormalSourceGroupTag), isTrue);
    });

    test(
      'marking $name does not bring back a source deleted meanwhile',
      () async {
        dao.onRead = deleteElsewhere;
        await mark();
        await dao.other;
        expect(await dao.getByUrl(url), isNull);
      },
    );
  }
}

BookSource source() => BookSource(
  bookSourceUrl: 'https://a.example',
  bookSourceName: '甲',
  searchUrl: '/old?q={{key}}',
);
