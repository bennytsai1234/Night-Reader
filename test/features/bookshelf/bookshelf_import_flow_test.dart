import 'dart:async';
import 'dart:convert';

import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/backup/bookshelf_exchange_service.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/features/bookshelf/bookshelf_import_flow.dart';

import '../../support/alert_action.dart';

/// 搜尋要等：第一本找完就停住，等讀者按取消。
class _Waiting extends BookshelfExchangeService {
  _Waiting({this.total = 2, this.holdAfterCancel});

  /// 按了取消之後還要等它才停好。
  final Completer<void>? holdAfterCancel;

  /// 實際要找的本數（檔裡已在書架上的不算）。
  final int total;
  final started = Completer<void>();

  @override
  Future<BookshelfImportResult> importFile(
    BookshelfFile? file, {
    void Function(int done, int total)? onSearchProgress,
    CancelToken? cancelToken,
  }) async {
    onSearchProgress?.call(total - 1, total);
    started.complete();
    await cancelToken!.whenCancel;
    await holdAfterCancel?.future;
    return const BookshelfImportResult(
      books: 1,
      chapters: 0,
      sources: 0,
      notFound: [],
    );
  }
}

void main() {
  late AppDatabase db;

  setUp(() async {
    await GetIt.instance.reset();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    await NetworkService().init(ephemeral: true);
    GetIt.instance
      ..registerSingleton<BookDao>(BookDao(db))
      ..registerSingleton<ChapterDao>(ChapterDao(db))
      ..registerSingleton<BookSourceDao>(BookSourceDao(db))
      ..registerSingleton<NetworkService>(NetworkService());
  });

  tearDown(() async {
    await db.close();
    await GetIt.instance.reset();
  });

  testWidgets('Legado 的書架開進度框寫找到第幾本，取消後找到的留著', (tester) async {
    final service = _Waiting();
    String? message;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => message = await importBookshelfFile(
              context,
              BookshelfFile.parse(
                jsonEncode([
                  {'name': '一', 'author': ''},
                  {'name': '二', 'author': ''},
                ]),
              ),
              service: service,
            ),
            child: const Text('匯入'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('匯入'));
    await tester.runAsync(() => service.started.future);
    await tester.pump();
    expect(find.text('匯入書架'), findsOneWidget);
    expect(find.text('在書源裡找第 2／2 本'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();

    expect(find.text('匯入書架'), findsNothing);
    expect(message, '已停下，已匯入 1 本書');
  });

  testWidgets('按系統返回等於按「取消」：停下、找到的留著', (tester) async {
    final service = _Waiting(holdAfterCancel: Completer<void>());
    String? message;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => message = await importBookshelfFile(
              context,
              BookshelfFile.parse(
                jsonEncode([
                  {'name': '一', 'author': ''},
                  {'name': '二', 'author': ''},
                ]),
              ),
              service: service,
            ),
            child: const Text('匯入'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('匯入'));
    await tester.runAsync(() => service.started.future);
    await tester.pumpAndSettle();

    await tester.binding.handlePopRoute();
    await tester.pump();
    // 還沒停好：框留著，按鈕灰著寫「正在結束…」；再按返回不做事。
    expect(find.text('匯入書架'), findsOneWidget);
    expect(alertActionEnabled(tester, '正在結束…'), isFalse);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(find.text('匯入書架'), findsOneWidget);
    expect(message, isNull);

    service.holdAfterCancel!.complete();
    await tester.pumpAndSettle();
    expect(find.text('匯入書架'), findsNothing);
    expect(message, '已停下，已匯入 1 本書');
  });

  testWidgets('進度的分母是實際要找的本數，不算已在書架上的', (tester) async {
    final service = _Waiting(total: 1);
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => importBookshelfFile(
              context,
              BookshelfFile.parse(
                jsonEncode([
                  {'name': '已在書架', 'author': ''},
                  {'name': '一', 'author': ''},
                ]),
              ),
              service: service,
            ),
            child: const Text('匯入'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('匯入'));
    await tester.runAsync(() => service.started.future);
    await tester.pump();
    expect(find.text('在書源裡找第 1／1 本'), findsOneWidget);

    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
  });

  testWidgets('匯入完時進度框上面疊著別的畫面：只收自己的進度框', (tester) async {
    final service = _Gated();
    late BuildContext host;
    String? message;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) {
            host = context;
            return TextButton(
              onPressed: () async => message = await importBookshelfFile(
                context,
                BookshelfFile.parse(
                  jsonEncode([
                    {'name': '一', 'author': ''},
                  ]),
                ),
                service: service,
              ),
              child: const Text('匯入'),
            );
          },
        ),
      ),
    );

    await tester.tap(find.text('匯入'));
    await tester.runAsync(() => service.started.future);
    await tester.pump();
    // 例如匯入途中點了加入書架的連結，找到書後開了書籍詳情。
    unawaited(
      Navigator.of(
        host,
        rootNavigator: true,
      ).push(MaterialPageRoute<void>(builder: (_) => const Text('上面的頁'))),
    );
    await tester.pumpAndSettle();

    service.gate.complete();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();

    expect(find.text('上面的頁'), findsOneWidget);
    expect(find.text('匯入書架', skipOffstage: false), findsNothing);
    expect(message, '已匯入 1 本書');
  });

  testWidgets('不用在書源裡找時不開進度框，頁面留著', (tester) async {
    String? message;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => message = await importBookshelfFile(
              context,
              BookshelfFile.parse('[]'),
              service: _Nothing(),
            ),
            child: const Text('匯入'),
          ),
        ),
      ),
    );

    await tester.tap(find.text('匯入'));
    await tester.pumpAndSettle();

    expect(find.text('匯入書架'), findsNothing);
    expect(find.text('匯入'), findsOneWidget);
    expect(message, '未找到可匯入的書架資料');
  });
}

/// 開始找就停住，等 [gate] 完成才匯入完。
class _Gated extends BookshelfExchangeService {
  final started = Completer<void>();
  final gate = Completer<void>();

  @override
  Future<BookshelfImportResult> importFile(
    BookshelfFile? file, {
    void Function(int done, int total)? onSearchProgress,
    CancelToken? cancelToken,
  }) async {
    onSearchProgress?.call(0, 1);
    started.complete();
    await gate.future;
    return const BookshelfImportResult(
      books: 1,
      chapters: 0,
      sources: 0,
      notFound: [],
    );
  }
}

/// 什麼都沒匯入，也沒在書源裡找。
class _Nothing extends BookshelfExchangeService {
  @override
  Future<BookshelfImportResult> importFile(
    BookshelfFile? file, {
    void Function(int done, int total)? onSearchProgress,
    CancelToken? cancelToken,
  }) async => const BookshelfImportResult(books: 0, chapters: 0, sources: 0);
}
