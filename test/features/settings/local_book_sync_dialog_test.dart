import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/sync/local_book_sync.dart';
import 'package:night_reader/core/sync/sync_base_storage.dart';
import 'package:night_reader/core/sync/sync_merge.dart';
import 'package:night_reader/core/sync/sync_records.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/core/sync/sync_store.dart';
import 'package:night_reader/features/settings/backup_sync_page.dart';
import 'package:night_reader/features/settings/local_book_sync_dialog.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/sync_store_blobs.dart';

final _theirsFingerprint = 'a' * 64;
final _mineFingerprint = 'b' * 64;

/// 雲端有一本另一台傳的書；上傳原檔時停住，等 [gate] 放行（模擬網路慢）。
class _Store with SyncStoreBlobs implements SyncStore {
  final Map<String, String> files = {
    LocalBookSync.fileName: SyncDocument({
      _theirsFingerprint: const SyncRecord(
        time: 1,
        data: {'name': '霧', 'author': '某人', 'ext': 'epub', 'size': 3145728},
      ),
    }).encode(),
  };
  final Completer<void> gate = Completer<void>();

  @override
  Future<void> check() async {}

  @override
  Future<SyncFile?> read(String name) async =>
      files[name] == null ? null : SyncFile(files[name]!);

  @override
  Future<String?> version(String name) async => null;

  @override
  Future<void> write(
    String name,
    String content, {
    String? ifVersion,
    bool ifAbsent = false,
  }) async => files[name] = content;

  @override
  Future<void> upload(String name, String path, {Future<void>? cancel}) async {
    await gate.future;
    await super.upload(name, path, cancel: cancel);
  }
}

class _MemoryBases extends SyncBaseStorage {
  final Map<String, Map<String, Object?>> files = {};

  /// 讀不到手機上的紀錄。
  Object? readError;

  @override
  Future<Map<String, Object?>> readJson(String name) async {
    if (readError case final error?) throw error;
    return Map.of(files[name] ?? const {});
  }

  @override
  Future<void> writeJson(String name, Map<String, Object?> json) async =>
      files[name] = Map.of(json);

  @override
  Future<void> clear() async => files.clear();
}

void main() {
  late _Store store;
  late AppDatabase db;
  late _MemoryBases bases;
  final previous = SyncService.instance;
  tearDown(() => SyncService.instance = previous);

  /// 這台書架上有一本 TXT（[size] 位元組），雲端沒有。
  Future<void> pump(WidgetTester tester, {int size = 2 * 1024 * 1024}) async {
    SharedPreferences.setMockInitialValues({
      'sync.space': 'webdav',
      'sync.webdav.url': 'https://dav.example/',
    });
    store = _Store();
    bases = _MemoryBases();
    db = AppDatabase.forTesting(NativeDatabase.memory());
    addTearDown(db.close);
    final books = BookDao(db);
    await tester.runAsync(() async {
      final dir = await Directory.systemTemp.createTemp('nr-local-dialog');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/夜航.txt')
        ..writeAsBytesSync(Uint8List(size));
      await books.upsert(
        Book(
          bookUrl: 'local://${file.path}',
          origin: 'local',
          name: '夜航',
          author: '本地',
          isInBookshelf: true,
          fileFingerprint: _mineFingerprint,
        ),
      );
    });
    SyncService.instance = SyncService(
      runner: runSyncWorkInline,
      storeFactory: (_, _, _) => store,
      bases: bases,
      bookDao: books,
      chapterDao: ChapterDao(db),
      kinds: (_) => [],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const BackupSyncPage(),
      ),
    );
    await settle(tester);
  }

  testWidgets('the button shows what will be sent and received before '
      'anything starts', (tester) async {
    await pump(tester);

    await tester.tap(find.text('同步本地書'));
    await settle(tester);

    expect(find.text('同步本地書？'), findsOneWidget);
    expect(find.textContaining('上傳 1 本，共 2.0 MB'), findsOneWidget);
    expect(find.textContaining('下載 1 本，共 3.0 MB'), findsOneWidget);
    expect(find.textContaining('行動數據'), findsOneWidget);
    expect(find.text('無法復原'), findsNothing);

    await tester.tap(find.text('取消'));
    await settle(tester);
    expect(find.text('同步本地書？'), findsNothing);
    expect(store.blobs, isEmpty);
  });

  testWidgets('要刪掉雲端的原檔時標示無法復原', (tester) async {
    await pump(tester);
    // 第一次用這個同步空間會清掉上次同步的紀錄，先比對過一次再寫。
    await tester.tap(find.text('同步本地書'));
    await settle(tester);
    await tester.tap(find.text('取消'));
    await settle(tester);
    // 上次同步過、這台後來移出書架的那本。
    await bases.write(LocalBookSync.kind, {
      _theirsFingerprint: const SyncBaseEntry(
        local: 'epub',
        remote: '',
        time: 1,
      ),
    });

    await tester.tap(find.text('同步本地書'));
    await settle(tester);

    expect(find.textContaining('刪掉雲端的 1 本'), findsOneWidget);
    expect(find.text('無法復原'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await settle(tester);
  });

  testWidgets('要從這台書架移出時標示無法復原', (tester) async {
    await pump(tester);
    store.files[LocalBookSync.fileName] = SyncDocument({
      _mineFingerprint: SyncRecord(
        time: DateTime.now().millisecondsSinceEpoch,
        data: const {},
        deleted: true,
      ),
    }).encode();

    await tester.tap(find.text('同步本地書'));
    await settle(tester);

    expect(find.textContaining('從這台書架移出 1 本'), findsOneWidget);
    expect(find.text('無法復原'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await settle(tester);
  });

  testWidgets('once started it covers the app book by book; back does not '
      'close it', (tester) async {
    await pump(tester);
    // 只留上傳：雲端那本這台已經有了。
    store.files.remove(LocalBookSync.fileName);

    await tester.tap(find.text('同步本地書'));
    await settle(tester);
    await tester.tap(find.text('開始同步'));
    await settle(tester);

    expect(find.text('同步本地書中'), findsOneWidget);
    expect(find.text('第 1／1 本：上傳《夜航》（2.0 MB）'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await settle(tester);
    expect(find.text('同步本地書中'), findsOneWidget, reason: '按返回關不掉');

    store.gate.complete();
    await settleUntilDone(tester);
    expect(find.text('同步本地書中'), findsNothing);
    expect(find.text('本地書同步完成'), findsOneWidget);
    expect(store.blobs.keys, [
      LocalBookSync.originalName(_mineFingerprint, 'txt'),
    ]);
  });

  testWidgets('同步完時進度框上面疊著別的畫面：只收自己的進度框', (tester) async {
    await pump(tester);
    store.files.remove(LocalBookSync.fileName);

    await tester.tap(find.text('同步本地書'));
    await settle(tester);
    await tester.tap(find.text('開始同步'));
    await settle(tester);
    // 例如途中點了加入書架的連結，開了書籍詳情。
    unawaited(
      Navigator.of(
        tester.element(find.byType(BackupSyncPage)),
        rootNavigator: true,
      ).push(MaterialPageRoute<void>(builder: (_) => const Text('上面的頁'))),
    );
    await settle(tester);

    store.gate.complete();
    await settleUntilDone(tester);
    expect(find.text('上面的頁'), findsOneWidget);
    expect(find.text('同步本地書中', skipOffstage: false), findsNothing);
  });

  testWidgets('開始之後讀寫紀錄失敗：收掉進度框並說明原因', (tester) async {
    await pump(tester);
    await tester.tap(find.text('同步本地書'));
    await settle(tester);
    bases.readError = const FileSystemException('disk');
    await tester.tap(find.text('開始同步'));
    await settleUntilDone(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('同步本地書中'), findsNothing);
    expect(find.text('同步本地書失敗：讀寫檔案失敗'), findsOneWidget);
    expect(store.blobs, isEmpty);
  });

  test('sizes read as megabytes', () {
    expect(formatMegabytes(0), '0.0 MB');
    expect(formatMegabytes(500), '0.1 MB');
    expect(formatMegabytes(12 * 1024 * 1024 + 300 * 1024), '12.3 MB');
  });
}

/// 比對中的進度條一直在跑，等不到畫面靜止：讓檔案讀寫跑完，再推過對話框的
/// 進出場動畫。
Future<void> settle(WidgetTester tester) async {
  await tester.pump();
  final comparing = find.text('比對中…', skipOffstage: false);
  for (var i = 0; i < 40 && comparing.evaluate().isNotEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  for (var i = 0; i < 4; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 400));
  }
}

/// 上傳時先把 TXT 壓縮成暫存檔：每讀寫一段檔案都要讓真的時間跑一下、再推
/// 一次畫面，一兩 MB 的檔要推好幾十輪。推到進度框收起來為止。
Future<void> settleUntilDone(WidgetTester tester) async {
  final progress = find.text('同步本地書中', skipOffstage: false);
  for (var i = 0; i < 200 && progress.evaluate().isNotEmpty; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(const Duration(milliseconds: 50));
  }
  await settle(tester);
}
