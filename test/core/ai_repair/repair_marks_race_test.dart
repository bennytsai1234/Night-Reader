import 'dart:async';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/ai_repair/ai_repair_apply.dart';
import 'package:night_reader/core/ai_repair/ai_repair_backups.dart';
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

  /// 換網址時核對過、等下載停下、還沒寫的那一段。
  Future<void> Function()? onWait;
  Future<void>? other;

  @override
  Future<List<BookSource>> getAllPart() async {
    final all = await super.getAllPart();
    final race = onWait;
    onWait = null;
    if (race != null) await Zone.root.run(race);
    return all;
  }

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

/// 存改前版本時，別處剛好也來寫。
class _RacingBackups extends AiRepairBackups {
  _RacingBackups(this.race);
  final Future<void> Function() race;
  Future<void>? other;

  @override
  Future<void> put(String sourceUrl, Map<String, dynamic> sourceJson) async {
    other = Zone.root.run(race);
    // 寫檔要一點時間。
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

/// 標記與存修好的書源時，別處同時改了或刪了這個書源：別處的不能被蓋掉，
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
    // 改前版本的檔整個測試檔共用。
    final kept = await AiRepairBackups.file();
    if (await kept.exists()) await kept.delete();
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

  test('saving a fix does not write over rules changed elsewhere while the '
      'previous version was being kept', () async {
    final backups = _RacingBackups(editElsewhere);
    await saveRepairedSource(
      source()..searchUrl = '/fixed?q={{key}}',
      source(),
      backups: backups,
    );
    await backups.other;
    expect((await dao.getByUrl(url))!.searchUrl, '/new?q={{key}}');
  });

  group('saving a fix that moved the source, changed elsewhere while its '
      'downloads were stopping', () {
    Future<void> saveMoved(AiRepairBackups backups) => saveRepairedSource(
      source()
        ..bookSourceUrl = 'https://b.example'
        ..searchUrl = '/fixed?q={{key}}',
      source(),
      backups: backups,
    );

    test('keeps the rules from elsewhere', () async {
      final backups = AiRepairBackups();
      dao.onWait = editElsewhere;
      await expectLater(saveMoved(backups), throwsA(isA<AiRepairConflict>()));
      final all = await dao.getAll();
      expect(all.map((s) => s.bookSourceUrl), [url]);
      expect(all.single.searchUrl, '/new?q={{key}}');
      expect(await backups.urls(), isEmpty, reason: '沒存就不留改前版本');
    });

    test('keeps the switch, the order and the weight from elsewhere', () async {
      dao.onWait = () => db.customStatement(
        'UPDATE book_sources SET enabled = 0, customOrder = 7, weight = 3',
      );
      await saveMoved(AiRepairBackups());
      final saved = (await dao.getAll()).single;
      expect(saved.bookSourceUrl, 'https://b.example');
      expect(saved.searchUrl, '/fixed?q={{key}}');
      expect(saved.enabled, isFalse);
      expect(saved.customOrder, 7);
      expect(saved.weight, 3);
    });

    test('does not bring back a source deleted there', () async {
      final backups = AiRepairBackups();
      dao.onWait = deleteElsewhere;
      await expectLater(saveMoved(backups), throwsA(isA<AiRepairConflict>()));
      expect(await dao.getAll(), isEmpty);
      expect(await backups.urls(), isEmpty);
    });

    test('does not write over a source that took the new address', () async {
      dao.onWait = () => db.customStatement(
        'INSERT INTO book_sources (bookSourceUrl, bookSourceName, searchUrl) '
        "VALUES ('https://b.example', '乙', '/other')",
      );
      await expectLater(
        saveMoved(AiRepairBackups()),
        throwsA(isA<AiRepairConflict>()),
      );
      expect((await dao.getByUrl('https://b.example'))!.bookSourceName, '乙');
      expect(await dao.getByUrl(url), isNotNull);
    });
  });

  test('restoring does not bring back a source deleted meanwhile', () async {
    final backups = AiRepairBackups();
    await backups.put(url, source().toJson());
    dao.onRead = deleteElsewhere;
    expect(await restoreAiRepair(url, backups: backups), isFalse);
    expect(await dao.getAll(), isEmpty);
    expect(await backups.get(url), isNull);
  });
}

BookSource source() => BookSource(
  bookSourceUrl: 'https://a.example',
  bookSourceName: '甲',
  searchUrl: '/old?q={{key}}',
);
