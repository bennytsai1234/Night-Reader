import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/sync/source_sync.dart';
import 'package:night_reader/features/source_manager/source_manager_provider.dart';
import 'package:night_reader/features/source_manager/widgets/import_preview_sheet.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';

import '../../support/opener.dart';
import '../../support/settle_io.dart';

/// 併重複書源時讀不到清單。
class _UnreadableDao extends BookSourceDao {
  _UnreadableDao(super.db);

  @override
  Future<List<BookSource>> getAllPart() async => throw StateError('讀不到');
}

/// 存不進書源。
class _FullDao extends BookSourceDao {
  _FullDao(super.db);

  @override
  Future<void> upsertAll(List<BookSource> sources) async =>
      throw StateError('存不進');
}

/// 不開 isolate 解析：元件測試的假時鐘等不到它。
class _SyncParse extends SourceImportService {
  _SyncParse(BookSourceDao dao) : super(dao: dao);

  @override
  Future<ParsedSourceImportResult> parseSourcesDetailedAsync(
    String jsonStr,
  ) async => parseSourcesDetailed(jsonStr);
}

/// 書源寫進資料庫之後才併重複的：那一步出錯不是匯入失敗。
void main() {
  late AppDatabase db;
  late BookSourceDao dao;
  late List<String> logged;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    dao = BookSourceDao(db);
    logged = [];
    AppLog.delegate = (message, error, _, _) => logged.add('$message: $error');
    await GetIt.instance.reset();
    // 併重複書源用登記好的這一個，匯入用 [dao]。
    getIt.registerSingleton<BookSourceDao>(_UnreadableDao(db));
  });

  tearDown(() async {
    AppLog.delegate = null;
    await db.close();
    await GetIt.instance.reset();
  });

  BookSource source(String url) => BookSource(
    bookSourceUrl: url,
    bookSourceName: '書源',
    searchUrl: '/s?q={{key}}',
    lastUpdateTime: 1000,
  );

  testWidgets('寫完後讀不到重複書源，照實說匯入幾個，並記進日誌', (tester) async {
    Object? failure;
    await pumpOpener(
      tester,
      (context) => importSourcesWithPreview(
        context,
        jsonEncode([
          source('https://a.example').toJson(),
          source('https://b.example').toJson(),
        ]),
        service: _SyncParse(dao),
      ).catchError((Object error) => failure = error),
      label: '開',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    final notified = SourceSync.applied.value;
    await tester.tap(find.text('開'));
    final confirm = find.text('匯入 2 個');
    await pumpUntil(
      tester,
      () => confirm.hitTestable().evaluate().isNotEmpty,
      what: '匯入預覽',
      frame: const Duration(milliseconds: 50),
    );
    await tester.tap(confirm);
    final notice = find.text('已匯入 2 個書源');
    await pumpUntil(
      tester,
      () => failure != null || notice.evaluate().isNotEmpty,
      what: '匯入的結果',
    );

    expect(failure, isNull);
    // 預覽還在滑下去時，它和底下那一頁各畫一份同一則提示。
    await tester.pump(const Duration(milliseconds: 500));
    expect(notice, findsOneWidget);
    expect(await tester.runAsync(dao.getAll), hasLength(2));
    expect(SourceSync.applied.value, notified + 1);
    expect(logged, [allOf(contains('併重複書源失敗'), contains('讀不到'))]);
  });

  test('書源沒寫進去，照樣是匯入失敗', () async {
    await expectLater(
      SourceImportService(dao: _FullDao(db))
          .importSources([source('https://a.example')]),
      throwsStateError,
    );
    expect(await dao.getAll(), isEmpty);
    expect(logged, isEmpty);
  });
}
