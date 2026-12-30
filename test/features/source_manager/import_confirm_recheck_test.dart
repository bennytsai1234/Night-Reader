import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/sync/source_sync.dart';
import 'package:night_reader/features/source_manager/source_manager_provider.dart';
import 'package:night_reader/features/source_manager/widgets/import_preview_sheet.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

import '../../support/opener.dart';

/// 不開 isolate 解析：元件測試的假時鐘等不到它。
class _SyncParse extends SourceImportService {
  _SyncParse(BookSourceDao dao) : super(dao: dao);

  @override
  Future<ParsedSourceImportResult> parseSourcesDetailedAsync(
    String jsonStr,
  ) async => parseSourcesDetailed(jsonStr);
}

/// 匯入預覽開著時這台的書源可能已經更新（同步、校驗、在編輯頁存檔）：按下
/// 匯入時照現在的再比一次，不拿檔案裡較舊的蓋掉。
void main() {
  late AppDatabase db;
  late BookSourceDao dao;
  late List<List<String>> imports;

  setUp(() {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = BookSourceDao(db);
    imports = [];
  });

  tearDown(() => db.close());

  BookSource source(String url, int time, String name) => BookSource(
    bookSourceUrl: url,
    bookSourceName: name,
    searchUrl: '/s?q={{key}}',
    lastUpdateTime: time,
  );

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump(const Duration(milliseconds: 200));
    }
  }

  Future<void> store(WidgetTester tester, BookSource value) =>
      tester.runAsync(() => dao.upsert(value));

  Future<String> nameOf(WidgetTester tester, String url) async =>
      (await tester.runAsync(() => dao.getByUrl(url)))!.bookSourceName;

  Future<void> openPreview(WidgetTester tester, List<BookSource> file) async {
    final json = jsonEncode([for (final s in file) s.toJson()]);
    await pumpOpener(
      tester,
      (context) => importSourcesWithPreview(
        context,
        json,
        service: _SyncParse(dao),
        importer: (sources) async {
          imports.add([for (final s in sources) s.bookSourceUrl]);
          await dao.upsertAll(sources);
          return (imported: sources.length, merged: 0);
        },
      ),
      label: '開',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('開'));
    await settle(tester);
  }

  const a = 'https://a.example';
  const b = 'https://b.example';

  testWidgets('預覽開著時這台變得更新的不蓋掉，其他照匯入，並說明有幾個', (tester) async {
    await store(tester, source(a, 1000, '這台舊的'));
    await openPreview(tester, [source(a, 2000, '檔案'), source(b, 2000, '新增')]);
    await store(tester, source(a, 3000, '這台剛改過'));
    final notified = SourceSync.applied.value;

    await tester.tap(find.text('匯入 2 個'));
    await settle(tester);

    expect(await nameOf(tester, a), '這台剛改過');
    expect(await nameOf(tester, b), '新增');
    expect(find.text('已匯入 1 個書源，保留這台更新過的 1 個'), findsOneWidget);
    // 書源管理自己的匯入（給了 importer）寫完會重讀，不再通知一次。
    expect(SourceSync.applied.value, notified);
  });

  testWidgets('預覽時還沒有、確認前這台已有較新的，也不蓋掉', (tester) async {
    await openPreview(tester, [source(b, 2000, '檔案')]);
    await store(tester, source(b, 3000, '這台剛加的'));

    await tester.tap(find.text('匯入 1 個'));
    await settle(tester);

    expect(await nameOf(tester, b), '這台剛加的');
    expect(imports, isEmpty);
    expect(find.text('保留這台更新過的 1 個'), findsOneWidget);
  });

  testWidgets('明確勾了換成較舊的，照樣匯入', (tester) async {
    await store(tester, source(a, 3000, '這台'));
    await openPreview(tester, [source(a, 2000, '檔案較舊')]);
    await tester.tap(find.text('換成檔案裡較舊的 1 個'));
    await settle(tester);
    await store(tester, source(a, 4000, '這台又改過'));

    await tester.tap(find.text('匯入 1 個'));
    await settle(tester);

    expect(await nameOf(tester, a), '檔案較舊');
    expect(find.text('已匯入 1 個書源'), findsOneWidget);
  });

  testWidgets('這台沒有變化時，匯入的與提示都和原本一樣', (tester) async {
    await store(tester, source(a, 1000, '這台'));
    await openPreview(tester, [source(a, 2000, '檔案'), source(b, 2000, '新增')]);

    await tester.tap(find.text('匯入 2 個'));
    await settle(tester);

    expect(imports.single, unorderedEquals([a, b]));
    expect(await nameOf(tester, a), '檔案');
    expect(find.text('已匯入 2 個書源'), findsOneWidget);
  });

  testWidgets('匯入完先畫換上的清單，下一格才跳出提示', (tester) async {
    final listed = ValueNotifier(false);
    addTearDown(listed.dispose);
    await pumpOpener(
      tester,
      (context) => importSourcesWithPreview(
        context,
        jsonEncode([source(a, 2000, '檔案').toJson()]),
        service: _SyncParse(dao),
        importer: (sources) async {
          // 書源管理寫完、重讀好才回來，那時才換上清單。
          await dao.upsertAll(sources);
          listed.value = true;
          return (imported: sources.length, merged: 0);
        },
      ),
      label: '開',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('開'));
    await settle(tester);
    await tester.tap(find.text('匯入 1 個'));

    final notice = find.text('已匯入 1 個書源');
    var listedFrames = 0;
    while (notice.evaluate().isEmpty) {
      expect(listedFrames, lessThan(100), reason: '等不到提示');
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 5)),
      );
      if (listed.value) listedFrames++;
      await tester.pump(const Duration(milliseconds: 8));
    }
    // 第一格換上清單，提示最早第二格。
    expect(listedFrames, greaterThan(1));
  });
}
