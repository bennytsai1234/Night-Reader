import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/sync_store_blobs.dart';

import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/core/sync/sync_base_storage.dart';
import 'package:night_reader/core/sync/sync_kind.dart';
import 'package:night_reader/core/sync/sync_records.dart';
import 'package:night_reader/core/sync/sync_merge.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/core/sync/sync_settings.dart';
import 'package:night_reader/core/sync/sync_store.dart';
import 'package:night_reader/features/settings/webdav_settings_page.dart';
import 'package:night_reader/features/settings/sync_space_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Store with SyncStoreBlobs implements SyncStore {
  _Store({this.fail, this.beforeRead, this.readError, this.beforeCheck});

  final String? fail;
  final Future<void>? beforeCheck;
  int checks = 0;
  final Future<void>? beforeRead;
  final String? readError;

  @override
  Future<void> check() async {
    checks++;
    if (beforeCheck != null) await beforeCheck;
    if (fail != null) throw SyncStoreException(fail!);
  }

  @override
  Future<SyncFile?> read(String name) async {
    if (beforeRead != null) await beforeRead;
    if (readError != null) throw SyncStoreException(readError!);
    return null;
  }

  @override
  Future<String?> version(String name) async => null;

  @override
  Future<void> write(
    String name,
    String content, {
    String? ifVersion,
    bool ifAbsent = false,
  }) async {}
}

class _SourceKind extends SyncKind {
  @override
  String get name => 'sources';

  @override
  Future<Map<String, SyncRecord>> local() async => {};

  @override
  Future<Map<String, SyncRecord>> apply(Map<String, SyncRecord> remote) async {
    return {};
  }
}

class _MemoryBases extends SyncBaseStorage {
  final Map<String, Map<String, Object?>> files = {};

  /// 寫不進去（例如手機空間滿了）。
  Object? writeError;

  @override
  Future<Map<String, Object?>> readJson(String name) async =>
      Map.of(files[name] ?? const {});

  @override
  Future<void> writeJson(String name, Map<String, Object?> json) async {
    if (writeError case final error?) throw error;
    files[name] = Map.of(json);
  }

  @override
  Future<void> clear() async => files.clear();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<SyncService> pump(
    WidgetTester tester,
    _Store store, {
    List<SyncKind> Function(SyncService)? kinds,
    bool inSpace = false,
    _MemoryBases? bases,
  }) async {
    final sync = SyncService(
      runner: runSyncWorkInline,
      storeFactory: (space, _, _) => space == SyncSpace.none ? null : store,
      bases: bases ?? _MemoryBases(),
      kinds: kinds,
    );
    await tester.pumpWidget(
      MaterialApp(
        home: inSpace
            ? SyncSpacePage(sync: sync)
            : WebDavSettingsPage(sync: sync),
      ),
    );
    await tester.pumpAndSettle();
    return sync;
  }

  Future<void> waitForStatus(
    WidgetTester tester,
    SyncService sync,
    bool Function(SyncStatus) matches,
  ) async {
    final ready = Completer<void>();
    void onChange() {
      if (matches(sync.status.value) && !ready.isCompleted) ready.complete();
    }

    sync.status.addListener(onChange);
    try {
      onChange();
      await tester.runAsync(
        () => ready.future.timeout(const Duration(seconds: 5)),
      );
    } finally {
      sync.status.removeListener(onChange);
    }
    await tester.pumpAndSettle();
  }

  testWidgets('a wrong password is shown and nothing is saved', (tester) async {
    await pump(tester, _Store(fail: '帳號或密碼不對'));
    await tester.enterText(find.byType(TextField).at(0), 'https://dav.example');
    await tester.pump();
    await tester.tap(find.text('連線並開始全面同步'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();

    expect(find.text('連線 WebDAV 失敗：帳號或密碼不對'), findsOneWidget);
    expect(await SyncSettings().space(), SyncSpace.none);
  });

  testWidgets('連得上、但紀錄寫不進手機：說明原因，還能再按', (tester) async {
    final bases = _MemoryBases()
      ..writeError = const FileSystemException('disk');
    await pump(tester, _Store(), bases: bases);
    await tester.enterText(find.byType(TextField).at(0), 'https://dav.example');
    await tester.pump();
    await tester.tap(find.text('連線並開始全面同步'));
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.text('連線 WebDAV 失敗：讀寫檔案失敗'), findsOneWidget);
    expect(find.text('連線中…'), findsNothing);
  });

  testWidgets('連線中在密碼欄按鍵盤的完成，不會再送出一次', (tester) async {
    final gate = Completer<void>();
    final store = _Store(fail: '連不上', beforeCheck: gate.future);
    await pump(tester, store);
    await tester.enterText(find.byType(TextField).at(0), 'https://a.example');
    await tester.pump();
    await tester.tap(find.text('連線並開始全面同步'));
    await tester.pump();
    expect(find.text('連線中…'), findsOneWidget);

    // 等的時候改填另一個網址，在密碼欄按完成。
    await tester.enterText(find.byType(TextField).at(0), 'https://b.example');
    await tester.showKeyboard(find.byType(TextField).at(2));
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(store.checks, 1);

    gate.complete();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  });

  testWidgets('WebDAV returns to sync space, and the first full sync covers '
      'the app until it is done', (tester) async {
    final gate = Completer<void>();
    final sync = await pump(
      tester,
      _Store(beforeRead: gate.future),
      kinds: (_) => [_SourceKind()],
      inSpace: true,
    );

    await tester.tap(find.text('WebDAV'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'https://dav.example');
    await tester.pump();
    await tester.tap(find.text('連線並開始全面同步'));
    await waitForStatus(
      tester,
      sync,
      (status) => status.progress != null || status.error != null,
    );

    expect(sync.status.value.error, isNull);
    expect(await SyncSettings().space(), SyncSpace.webdav);
    expect(sync.status.value.running, isTrue);
    expect(find.text('同步中（1/1）：書源'), findsOneWidget);
    expect(find.text('全面同步中'), findsOneWidget);

    gate.complete();
    await waitForStatus(
      tester,
      sync,
      (status) => !status.running && status.lastSyncAt != null,
    );
    await tester.pumpAndSettle();
    expect(find.text('全面同步中'), findsNothing);
    expect(find.textContaining('上次全面同步：'), findsOneWidget);
  });

  testWidgets(
    'WebDAV error appears on the sync space page without reentering',
    (tester) async {
      final gate = Completer<void>();
      final sync = await pump(
        tester,
        _Store(beforeRead: gate.future, readError: 'WebDAV 讀取失敗'),
        kinds: (_) => [_SourceKind()],
        inSpace: true,
      );

      await tester.tap(find.text('WebDAV'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField).at(0),
        'https://dav.example',
      );
      await tester.pump();
      await tester.tap(find.text('連線並開始全面同步'));
      await waitForStatus(
        tester,
        sync,
        (status) => status.progress != null || status.error != null,
      );
      expect(sync.status.value.error, isNull);
      expect(sync.status.value.running, isTrue);

      gate.complete();
      await waitForStatus(
        tester,
        sync,
        (status) => !status.running && status.error != null,
      );
      expect(find.text('上次同步失敗：WebDAV 讀取失敗'), findsOneWidget);
    },
  );

  testWidgets('the connect row stays grey until there is an address', (
    tester,
  ) async {
    await pump(tester, _Store());
    GroupedRow row() =>
        tester.widget<GroupedRow>(find.widgetWithText(GroupedRow, '連線並開始全面同步'));
    expect(row().enabled, isFalse);

    await tester.enterText(find.byType(TextField).first, '   ');
    await tester.pump();
    expect(row().enabled, isFalse);

    await tester.enterText(
      find.byType(TextField).first,
      'https://dav.example.com',
    );
    await tester.pump();
    expect(row().enabled, isTrue);
  });
}
