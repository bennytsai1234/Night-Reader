import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/cookie.dart';
import 'package:night_reader/core/network/cookie_store.dart';

/// 記憶體裡還沒有這個網站的 Cookie 時要問資料庫；等資料庫的時候別處可能剛
/// 登入或清除，讀到的舊值不能蓋過去。
void main() {
  const url = 'https://www.site.test/book';
  late AppDatabase db;
  final store = CookieStore();

  setUp(() async {
    await GetIt.instance.reset();
    db = AppDatabase.forTesting(
      DatabaseConnection(
        NativeDatabase.memory(),
        closeStreamsSynchronously: true,
      ),
    );
    registerDatabase(db);
    store.applyMirroredWrite(null, null);
    await db.cookieDao.upsert(Cookie(url: 'site.test', cookie: 'token=old'));
  });

  tearDown(() async {
    store.applyMirroredWrite(null, null);
    await GetIt.instance.reset();
    await db.close();
  });

  test('從資料庫讀出上次存的 Cookie', () async {
    expect(await store.getCookie(url), 'token=old');
  });

  test('讀到一半剛好登入：用新的，不變回舊的', () async {
    final reading = store.getCookie(url);
    await store.setCookie(url, 'token=new');

    expect(await reading, 'token=new');
    expect(await store.getCookie(url), 'token=new');
  });

  test('讀到一半剛好清除：不再出現清掉的 Cookie', () async {
    for (final clear in [store.clearAll, () => store.removeCookie(url)]) {
      await db.cookieDao.upsert(Cookie(url: 'site.test', cookie: 'token=old'));
      final reading = store.getCookie(url);
      await clear();

      expect(await reading, '');
      expect(await store.getCookie(url), '');
    }
  });

  test('讀到一半書源 isolate 轉送來新的 Cookie：用轉送來的', () async {
    final reading = store.getCookie(url);
    store.applyMirroredWrite('site.test', 'token=mirrored');

    expect(await reading, 'token=mirrored');
    expect(await store.getCookie(url), 'token=mirrored');
  });
}
