import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/backup/login_data_backup.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/cache_dao.dart';
import 'package:night_reader/core/models/cache.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/source/source_cache_keys.dart';
import 'package:night_reader/core/utils/cache_manager.dart';

/// 升到 schema 23：快取裡書源的登入資料、變數與 jsLib 搬到規則 JS 的
/// `cache.*` 碰不到的鍵（ADR 0089）。書源照常讀到自己的；書源程式自己存的
/// `v_token` 這類不搬；備份與同步帶出去的鍵和升級前一樣。
void main() {
  // 同一個檔案先後開兩次（建好、再照舊版本重開），是刻意的。
  setUpAll(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = true);
  tearDown(() => GetIt.instance.reset());

  test('upgrading to schema 23 moves source login data out of reach of '
      'cache.*', () async {
    const url = 'https://legado.test';
    const plain = 'my-nas';
    final libKey = 'jsLib_${'0123456789abcdef' * 2}';
    final legacy = {
      'userInfo_$url': '{"帳號":"reader"}',
      'loginHeader_$url': '{"Authorization":"Bearer t"}',
      'sourceVariable_$url': 'line=2',
      'v_${url}_token': 'abc',
      'v_${plain}_page': '3',
      'v_draft:repair-1_token': 'draft',
      libKey: 'function lib(){}',
      // 書源程式用 `cache.put` 存的，名字剛好也是 `v_`、`userInfo_` 開頭。
      'v_token': 'from-cache-put',
      'v_1': 'one',
      'userInfo_x': 'from-cache-put',
      'loginHeader_x': 'from-cache-put',
      'sourceVariable_x': 'from-cache-put',
      'jsLib_not-md5': 'kept',
      'chapter-cache': 'other',
    };

    final dir = await Directory.systemTemp.createTemp('nr-source-data-keys');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/app.db');
    final current = AppDatabase.forTesting(NativeDatabase(file));
    await BookSourceDao(current).insertOrUpdateAll([
      BookSource(bookSourceUrl: url, bookSourceName: 'Legado'),
      BookSource(bookSourceUrl: plain, bookSourceName: '網址不是網址'),
    ]);
    for (final MapEntry(:key, :value) in legacy.entries) {
      await CacheDao(current).upsert(Cache(key: key, value: value));
    }
    // 升級前的版本帶出去的：每一筆照原本的鍵。
    final exportedBefore = [
      for (final entry in await CacheDao(current).getLive(0)) entry.toJson(),
    ];
    await current.close();

    final old = AppDatabase.forTesting(
      NativeDatabase(
        file,
        setup: (raw) => raw.execute('PRAGMA user_version = 22'),
      ),
    );
    addTearDown(old.close);
    final cache = CacheDao(old);
    GetIt.instance.registerSingleton<CacheDao>(cache);

    for (final key in [
      'userInfo_$url',
      'loginHeader_$url',
      'sourceVariable_$url',
      'v_${url}_token',
      'v_${plain}_page',
      'v_draft:repair-1_token',
      libKey,
    ]) {
      expect(await cache.get(key), isNull, reason: '$key 搬走了');
      expect(
        (await cache.get(SourceCacheKeys.protect(key)))?.value,
        legacy[key],
        reason: key,
      );
    }
    for (final key in [
      'v_token',
      'v_1',
      'userInfo_x',
      'loginHeader_x',
      'sourceVariable_x',
      'jsLib_not-md5',
      'chapter-cache',
    ]) {
      expect((await cache.get(key))?.value, legacy[key], reason: '$key 不搬');
    }

    final source = BookSource(bookSourceUrl: url, bookSourceName: 'Legado');
    expect(await source.getLoginInfoMap(), {'帳號': 'reader'});
    expect(await source.getLoginHeader(), '{"Authorization":"Bearer t"}');
    expect(await source.getVariable(), 'line=2');
    expect(
      await CacheManager().get(source.ruleVariableCacheKey('token')),
      'abc',
    );

    expect(
      await LoginDataBackup.exportCache(),
      unorderedEquals(exportedBefore),
      reason: '備份與同步帶出去的和升級前一樣，同步不會把每一筆當成新的',
    );
  });
}
