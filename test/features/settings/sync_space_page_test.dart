import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/sync_store_blobs.dart';

import 'package:night_reader/core/sync/google_drive_auth.dart';
import 'package:night_reader/core/sync/sync_kind.dart';
import 'package:night_reader/core/sync/sync_records.dart';
import 'package:night_reader/core/sync/sync_base_storage.dart';
import 'package:night_reader/core/sync/sync_merge.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/core/sync/sync_settings.dart';
import 'package:night_reader/core/sync/sync_store.dart';
import 'package:night_reader/features/settings/sync_space_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Store with SyncStoreBlobs implements SyncStore {
  _Store({this.beforeRead, this.beforeCheck, this.readError});

  final Future<void>? beforeRead;
  final Future<void>? beforeCheck;
  final String? readError;
  int reads = 0;

  @override
  Future<void> check() async => beforeCheck;

  @override
  Future<SyncFile?> read(String name) async {
    reads++;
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

class _Auth implements GoogleDriveAuth {
  _Auth({this.fail, this.error, this.signInGate});

  final String? fail;

  /// 平台自己丟的錯（例如 Google 登入還沒準備好）。
  final Object? error;
  final Future<void>? signInGate;
  bool signedOut = false;
  int signIns = 0;

  /// 下一次登入選的帳號。
  String account = 'reader@example.com';

  @override
  Future<String> signIn() async {
    if (fail != null) throw SyncStoreException(fail!);
    if (error case final error?) throw error;
    signIns++;
    if (signInGate != null) await signInGate;
    return account;
  }

  @override
  Future<String> token(String account) async => 'token';

  @override
  Future<void> forget(String token) async {}

  @override
  Future<void> signOut() async => signedOut = true;
}

/// 上次同步的紀錄放在記憶體，不碰檔案。
class _MemoryBases extends SyncBaseStorage {
  final Map<String, Map<String, Object?>> files = {};

  /// 清不掉（例如手機空間滿了）。
  Object? clearError;

  @override
  Future<Map<String, Object?>> readJson(String name) async =>
      Map.of(files[name] ?? const {});

  @override
  Future<void> writeJson(String name, Map<String, Object?> json) async =>
      files[name] = Map.of(json);

  @override
  Future<void> clear() async {
    if (clearError case final error?) throw error;
    files.clear();
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<SyncService> pump(
    WidgetTester tester,
    _Auth auth, {
    _MemoryBases? bases,
    _Store? store,
    List<SyncKind> Function(SyncService)? kinds,
  }) async {
    final sync = SyncService(
      runner: runSyncWorkInline,
      storeFactory: (space, _, _) =>
          space == SyncSpace.none ? null : store ?? _Store(),
      bases: bases ?? _MemoryBases(),
      googleAuth: auth,
      kinds: kinds ?? (_) => const [],
    );
    await tester.pumpWidget(MaterialApp(home: SyncSpacePage(sync: sync)));
    await tester.pumpAndSettle();
    return sync;
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  }

  testWidgets('signing in to Google picks Google Drive and shows the account; '
      'turning sync off signs out', (tester) async {
    final auth = _Auth();
    await pump(tester, auth);
    expect(find.text('停用同步'), findsNothing);

    await tester.tap(find.text('Google 雲端硬碟'));
    await settle(tester);

    expect(find.text('登入中…'), findsNothing);
    expect(await SyncSettings().space(), SyncSpace.googleDrive);
    expect(find.text('reader@example.com'), findsOneWidget);

    await tester.tap(find.text('停用同步'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('停用'));
    await settle(tester);

    expect(await SyncSettings().space(), SyncSpace.none);
    expect(auth.signedOut, isTrue);
    expect(find.text('reader@example.com'), findsNothing);
  });

  testWidgets('Google can be signed in again after it is picked: the same '
      'account keeps the last sync, another account starts over', (
    tester,
  ) async {
    final auth = _Auth();
    final bases = _MemoryBases();
    await pump(tester, auth, bases: bases);
    await tester.tap(find.text('Google 雲端硬碟'));
    await settle(tester);
    bases.files['progress'] = {'kept': true};

    await tester.tap(find.text('Google 雲端硬碟'));
    await settle(tester);
    expect(auth.signIns, 2);
    expect(bases.files['progress'], {'kept': true});

    auth.account = 'other@example.com';
    await tester.tap(find.text('Google 雲端硬碟'));
    await settle(tester);
    expect(find.text('other@example.com'), findsOneWidget);
    expect(bases.files['progress'], isNull);
  });

  testWidgets('Google selection shows the account, then the first full sync '
      'covers the app until it is done', (tester) async {
    final gate = Completer<void>();
    final sync = await pump(
      tester,
      _Auth(),
      store: _Store(beforeRead: gate.future),
      kinds: (_) => [_SourceKind()],
    );

    await tester.tap(find.text('Google 雲端硬碟'));
    await settle(tester);

    expect(find.text('reader@example.com'), findsOneWidget);
    expect(find.text('登入中…'), findsNothing);
    expect(find.text('同步中（1/1）：書源'), findsOneWidget);
    expect(find.text('全面同步中'), findsOneWidget);
    expect(sync.status.value.running, isTrue);

    gate.complete();
    await settle(tester);

    expect(sync.status.value.running, isFalse);
    expect(find.text('全面同步中'), findsNothing);
    expect(find.textContaining('上次全面同步：'), findsOneWidget);
  });

  testWidgets('Google sync error replaces the progress on the same page', (
    tester,
  ) async {
    final gate = Completer<void>();
    final sync = await pump(
      tester,
      _Auth(),
      store: _Store(beforeRead: gate.future, readError: '書源暫時不可用'),
      kinds: (_) => [_SourceKind()],
    );

    await tester.tap(find.text('Google 雲端硬碟'));
    await settle(tester);
    expect(find.text('同步中（1/1）：書源'), findsOneWidget);

    gate.complete();
    await settle(tester);

    expect(sync.status.value.running, isFalse);
    expect(find.text('上次同步失敗：書源暫時不可用'), findsOneWidget);
  });

  testWidgets('Google authorization does not schedule lifecycle sync passes', (
    tester,
  ) async {
    // 重新授權既有的 Google 帳號：跳出系統畫面會讓 App 暫停、恢復。
    await SyncSettings().useGoogleDrive('reader@example.com');
    final gate = Completer<void>();
    final auth = _Auth(signInGate: gate.future);
    final store = _Store();
    final sync = await pump(
      tester,
      auth,
      store: store,
      kinds: (_) => [_SourceKind()],
    );

    await tester.tap(find.text('Google 雲端硬碟'));
    await tester.pump();
    sync.syncBeforeBackground();
    sync.syncAfterResume();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));

    expect(store.reads, 0);
    gate.complete();
    await settle(tester);

    expect(auth.signIns, 1);
    expect(store.reads, 1);
    expect(find.textContaining('上次全面同步：'), findsOneWidget);
  });

  testWidgets('a cancelled Google sign-in changes nothing', (tester) async {
    await pump(tester, _Auth(fail: '沒有登入 Google 帳號'));
    await tester.tap(find.text('Google 雲端硬碟'));
    await settle(tester);

    expect(find.text('沒有登入 Google 帳號'), findsOneWidget);
    expect(await SyncSettings().space(), SyncSpace.none);
  });

  testWidgets('登入丟出別的錯：照樣說明原因，還能再按', (tester) async {
    await pump(tester, _Auth(error: PlatformException(code: 'init')));
    await tester.tap(find.text('Google 雲端硬碟'));
    await settle(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('連線同步空間失敗：系統功能呼叫失敗'), findsOneWidget);
    expect(find.text('登入中…'), findsNothing);
    expect(await SyncSettings().space(), SyncSpace.none);
  });

  testWidgets('停用時讀寫檔案失敗：說明原因', (tester) async {
    final bases = _MemoryBases();
    await pump(tester, _Auth(), bases: bases);
    await tester.tap(find.text('Google 雲端硬碟'));
    await settle(tester);

    bases.clearError = const FileSystemException('disk');
    await tester.tap(find.text('停用同步'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('停用'));
    await settle(tester);

    expect(tester.takeException(), isNull);
    expect(find.text('停用同步失敗：讀寫檔案失敗'), findsOneWidget);
    expect(find.text('已停用同步'), findsNothing);
  });

  // WebDAV 連線中先按返回回到這一頁，之後才連上、存成 WebDAV。
  testWidgets('回到這一頁之後才連上的 WebDAV：顯示已選，接著全面同步', (tester) async {
    final gate = Completer<void>();
    final read = Completer<void>();
    final store = _Store(beforeCheck: gate.future, beforeRead: read.future);
    await pump(tester, _Auth(), store: store, kinds: (_) => [_SourceKind()]);
    await tester.tap(find.text('WebDAV'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'https://dav.example');
    await tester.pump();
    await tester.tap(find.text('連線並開始全面同步'));
    await tester.pump();
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('停用同步'), findsNothing);

    gate.complete();
    await settle(tester);
    expect(await SyncSettings().space(), SyncSpace.webdav);
    expect(find.text('停用同步'), findsOneWidget);
    expect(find.text('https://dav.example'), findsOneWidget);
    expect(find.text('全面同步中'), findsOneWidget);

    read.complete();
    await settle(tester);
    expect(find.text('全面同步中'), findsNothing);
    expect(find.textContaining('上次全面同步：'), findsOneWidget);
  });

  group('連上之前就離開「同步空間」', () {
    /// 底下墊一頁，從那裡推入「同步空間」。
    Future<SyncService> open(
      WidgetTester tester,
      _Store store, {
      _Auth? auth,
    }) async {
      final sync = SyncService(
        runner: runSyncWorkInline,
        storeFactory: (space, _, _) => space == SyncSpace.none ? null : store,
        bases: _MemoryBases(),
        googleAuth: auth ?? _Auth(),
        kinds: (_) => [_SourceKind()],
      );
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => SyncSpacePage(sync: sync),
                ),
              ),
              child: const Text('上一頁'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('上一頁'));
      await tester.pumpAndSettle();
      return sync;
    }

    void expectOnlyPicked(WidgetTester tester, _Store store, SyncService sync) {
      expect(tester.takeException(), isNull);
      expect(find.text('全面同步中'), findsNothing);
      expect(store.reads, 0);
      expect(sync.status.value.lastSyncAt, isNull);
    }

    testWidgets('WebDAV：空間選好，不跳出全面同步', (tester) async {
      final gate = Completer<void>();
      final store = _Store(beforeCheck: gate.future);
      final sync = await open(tester, store);
      await tester.tap(find.text('WebDAV'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField).at(0),
        'https://dav.example',
      );
      await tester.pump();
      await tester.tap(find.text('連線並開始全面同步'));
      await tester.pump();
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.byTooltip('返回'));
        await tester.pumpAndSettle();
      }
      expect(find.text('上一頁'), findsOneWidget);

      gate.complete();
      await settle(tester);

      expect(await SyncSettings().space(), SyncSpace.webdav);
      expectOnlyPicked(tester, store, sync);
    });

    testWidgets('Google：返回的動畫還在播時才登入好，一樣不跳出', (tester) async {
      final gate = Completer<void>();
      final store = _Store();
      final sync = await open(
        tester,
        store,
        auth: _Auth(signInGate: gate.future),
      );
      await tester.tap(find.text('Google 雲端硬碟'));
      await tester.pump();
      await tester.tap(find.byTooltip('返回'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 50));

      gate.complete();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 20));
      expect(find.byType(SyncSpacePage), findsOneWidget, reason: '還在退場');
      await settle(tester);

      expect(await SyncSettings().space(), SyncSpace.googleDrive);
      expectOnlyPicked(tester, store, sync);
    });
  });

  group('WebDAV 還在連線就先返回，又做了別的選擇', () {
    final checks = <String, Completer<void>>{};
    late Map<String, _Store> stores;
    late SyncService sync;

    /// 每個網址各自控制什麼時候連上。
    Future<void> open(WidgetTester tester) async {
      checks.clear();
      stores = {};
      sync = SyncService(
        runner: runSyncWorkInline,
        storeFactory: (space, webDav, _) => switch (space) {
          SyncSpace.none => null,
          SyncSpace.googleDrive => _Store(),
          SyncSpace.webdav => stores[webDav!.url] ??= _Store(
            beforeCheck: (checks[webDav.url] ??= Completer()).future,
          ),
        },
        bases: _MemoryBases(),
        googleAuth: _Auth(),
        kinds: (_) => [_SourceKind()],
      );
      await tester.pumpWidget(MaterialApp(home: SyncSpacePage(sync: sync)));
      await tester.pumpAndSettle();
    }

    Future<void> connectAndLeave(WidgetTester tester, String url) async {
      await tester.tap(find.text('WebDAV'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).at(0), url);
      await tester.pump();
      await tester.tap(find.textContaining('全面同步'));
      await tester.pump();
      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
    }

    testWidgets('停用同步：晚連上的不把同步打開', (tester) async {
      await SyncSettings().useGoogleDrive('reader@example.com');
      await open(tester);
      await connectAndLeave(tester, 'https://a.example');
      await tester.tap(find.text('停用同步'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('停用'));
      await settle(tester);

      checks['https://a.example']!.complete();
      await settle(tester);

      expect(await SyncSettings().space(), SyncSpace.none);
      expect(sync.status.value.space, SyncSpace.none);
      expect(find.text('全面同步中'), findsNothing);
      expect(stores['https://a.example']!.reads, 0);
    });

    testWidgets('改登入 Google：晚連上的不蓋掉它', (tester) async {
      await open(tester);
      await connectAndLeave(tester, 'https://a.example');
      await tester.tap(find.text('Google 雲端硬碟'));
      await settle(tester);

      checks['https://a.example']!.complete();
      await settle(tester);

      expect(await SyncSettings().space(), SyncSpace.googleDrive);
      expect(find.text('reader@example.com'), findsOneWidget);
      expect(stores['https://a.example']!.reads, 0);
    });

    testWidgets('進去重連一次：只認後面那一次，進度框只跳一次', (tester) async {
      await open(tester);
      await connectAndLeave(tester, 'https://a.example');
      await connectAndLeave(tester, 'https://b.example');

      checks['https://b.example']!.complete();
      await settle(tester);
      checks['https://a.example']!.complete();
      await settle(tester);

      expect((await SyncSettings().webDavAccount())!.url, 'https://b.example');
      expect(stores['https://a.example']!.reads, 0);
      expect(stores['https://b.example']!.reads, 1);
    });
  });

  // 返回的動畫還在播時連上：不能把底下的「同步空間」也關掉。
  testWidgets('返回途中連上 WebDAV：不會多退一頁，照樣全面同步', (tester) async {
    final gate = Completer<void>();
    await pump(tester, _Auth(), store: _Store(beforeCheck: gate.future));
    await tester.tap(find.text('WebDAV'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(0), 'https://dav.example');
    await tester.pump();
    await tester.tap(find.text('連線並開始全面同步'));
    await tester.pump();
    await tester.tap(find.byTooltip('返回'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));

    gate.complete();
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
    expect(find.textContaining('失敗'), findsNothing);
    await tester.pumpAndSettle();
    expect(find.byType(SyncSpacePage), findsOneWidget);
    expect(find.text('停用同步'), findsOneWidget);
    // 剛選好的空間照樣先全面同步一次（ADR 0046）。
    expect(find.textContaining('上次全面同步：'), findsOneWidget);
  });

  testWidgets('WebDAV opens its own page', (tester) async {
    await pump(tester, _Auth());
    await tester.tap(find.text('WebDAV'));
    await tester.pumpAndSettle();
    expect(find.text('網址'), findsOneWidget);
  });
}
