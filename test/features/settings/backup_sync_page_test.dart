import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:drift/native.dart';
import 'package:file_picker/file_picker.dart';
// ignore: implementation_imports
import 'package:file_picker/src/platform/file_picker_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/ai_find_dao.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_group_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/cache_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/database/dao/cookie_dao.dart';
import 'package:night_reader/core/database/dao/download_dao.dart';
import 'package:night_reader/core/database/dao/chapter_trace_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/database/dao/read_record_dao.dart';
import 'package:night_reader/core/database/dao/reader_chapter_content_dao.dart';
import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/playback/audio_focus.dart';
import 'package:night_reader/features/audiobook/audiobook_player.dart';

import '../../support/sync_store_blobs.dart';
import '../audiobook/audiobook_test_doubles.dart';

import 'package:night_reader/core/sync/sync_kind.dart';
import 'package:night_reader/core/sync/sync_records.dart';
import 'package:night_reader/core/sync/sync_merge.dart';
import 'package:night_reader/core/sync/sync_service.dart';
import 'package:night_reader/core/sync/sync_store.dart';
import 'package:night_reader/features/settings/backup_sync_page.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 讀到 [gated] 那份檔時停住，等 [gate] 放行（模擬網路慢）。
class _Store with SyncStoreBlobs implements SyncStore {
  _Store(this.gated);

  final String gated;
  final Completer<void> gate = Completer<void>();
  final List<String> reads = [];

  /// 讀這幾份檔時雲端拒絕（只有這一份失敗，其他照常）。
  final Set<String> refused = {};

  @override
  Future<void> check() async {}

  @override
  Future<SyncFile?> read(String name) async {
    reads.add(name);
    if (name == gated) await gate.future;
    if (refused.contains(name)) {
      throw const SyncStoreException.file('拒絕存取');
    }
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

class _Kind extends SyncKind {
  _Kind(this.name);

  @override
  final String name;

  @override
  Future<Map<String, SyncRecord>> local() async => {};

  @override
  Future<Map<String, SyncRecord>> apply(Map<String, SyncRecord> remote) async =>
      {};
}

class _MemoryBases extends MemorySyncBases {
  /// 設了就讓下一次讀紀錄停在這裡（每一輪開始都讀，用來卡住日常的進度同步）。
  Completer<void>? gate;

  /// 讀不到同步空間的歸屬（每一輪開始時讀），那一輪失敗。
  bool failOwner = false;

  @override
  Future<Map<String, Object?>> readJson(String name) async {
    final waiting = gate;
    gate = null;
    if (waiting != null) await waiting.future;
    if (failOwner && name == 'owner') throw StateError('讀不到紀錄');
    return super.readJson(name);
  }
}

/// 系統選檔器：一律選 [path]；[gate] 沒放行前一直開著，[error] 是打不開。
class _Picker extends FilePickerPlatform {
  String path = '';
  Completer<void>? gate;
  Object? error;
  int opened = 0;

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
    bool cancelUploadOnWindowBlur = true,
  }) async {
    opened++;
    if (error case final error?) throw error;
    await gate?.future;
    return FilePickerResult([
      PlatformFile(path: path, name: path.split('/').last, size: 0),
    ]);
  }
}

/// 只記下還原後有沒有被叫去檢查播著的書。
class _CheckedPlayer extends AudiobookPlayer {
  _CheckedPlayer()
    : super(
        engine: FakeAudioEngine.new,
        sourceService: FakeAudioSourceService(),
        sync: FakeSync(),
        playback: RecordingPlayback(),
        audioFocus: AudioFocus(platform: FakeAudioFocusSession()),
      );

  final Completer<void> checked = Completer<void>();

  @override
  Future<void> followRestore() async {
    if (!checked.isCompleted) checked.complete();
  }
}

void main() {
  late _Store store;
  late _MemoryBases bases;
  final previous = SyncService.instance;
  tearDown(() => SyncService.instance = previous);

  Future<void> pump(
    WidgetTester tester, {
    String gated = 'sources.json',
  }) async {
    SharedPreferences.setMockInitialValues({
      'sync.space': 'webdav',
      'sync.webdav.url': 'https://dav.example/',
    });
    store = _Store(gated);
    SyncService.instance = SyncService(
      runner: runSyncWorkInline,
      storeFactory: (_, _, _) => store,
      bases: bases = _MemoryBases(),
      kinds: (_) => [_Kind('sources'), _Kind('settings')],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: const BackupSyncPage(),
      ),
    );
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pumpAndSettle();
  }

  group('從備份檔還原', () {
    late AppDatabase db;
    late Directory tempDir;
    final picker = _Picker();
    final previousPicker = FilePickerPlatform.instance;

    setUpAll(() async {
      final getIt = GetIt.instance;
      await getIt.reset();
      db = AppDatabase.forTesting(NativeDatabase.memory());
      getIt
        ..registerSingleton<AppDatabase>(db)
        ..registerSingleton<BookDao>(BookDao(db))
        ..registerSingleton<ChapterDao>(ChapterDao(db))
        ..registerSingleton<BookSourceDao>(BookSourceDao(db))
        ..registerSingleton<ReplaceRuleDao>(ReplaceRuleDao(db))
        ..registerSingleton<BookGroupDao>(BookGroupDao(db))
        ..registerSingleton<DownloadDao>(DownloadDao(db))
        ..registerSingleton<ReadRecordDao>(ReadRecordDao(db))
        ..registerSingleton<BookmarkDao>(BookmarkDao(db))
        ..registerSingleton<HighlightDao>(HighlightDao(db))
        ..registerSingleton<ChapterTraceDao>(ChapterTraceDao(db))
        ..registerSingleton<AiFindDao>(AiFindDao(db))
        ..registerSingleton<ReaderChapterContentDao>(
          ReaderChapterContentDao(db),
        )
        ..registerSingleton<CacheDao>(CacheDao(db))
        ..registerSingleton<CookieDao>(CookieDao(db));
      tempDir = Directory.systemTemp.createTempSync('backup_page_restore');
      FilePickerPlatform.instance = picker;
    });

    tearDownAll(() async {
      FilePickerPlatform.instance = previousPicker;
      await db.close();
      tempDir.deleteSync(recursive: true);
      await GetIt.instance.reset();
    });

    tearDown(() => AudiobookPlayer.instance = null);

    String zip(String name, Map<String, String> entries) {
      final archive = Archive();
      entries.forEach((fileName, content) {
        final bytes = utf8.encode(content);
        archive.addFile(ArchiveFile(fileName, bytes.length, bytes));
      });
      final file = File('${tempDir.path}/$name')
        ..writeAsBytesSync(Uint8List.fromList(ZipEncoder().encode(archive)));
      return file.path;
    }

    String sources(String name) => zip(name, {
      'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
      'bookSources.json': jsonEncode([
        {'bookSourceUrl': 'https://a.example', 'bookSourceName': '甲'},
      ]),
    });

    /// 選 [path] 按「開始還原」，等還原跑完、結果提示出來。
    Future<void> restore(
      WidgetTester tester,
      String path,
      String notice,
    ) async {
      picker.path = path;
      await pump(tester);
      await tester.tap(find.text('從備份檔還原'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('開始還原'));
      for (var i = 0; i < 200 && find.text(notice).evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
        await tester.pump();
      }
      expect(find.text(notice), findsOneWidget);
    }

    // 播著的有聲書被還原換掉時要照還原的進度重開，之後的進度才存得進去；
    // 播放器整個 App 共用，只有還原這裡叫得到它。
    testWidgets('還原完成：叫播放器檢查播著的書', (tester) async {
      final player = _CheckedPlayer();
      addTearDown(player.dispose);
      AudiobookPlayer.instance = player;

      await restore(tester, sources('done.zip'), '還原完成，重新啟動 App 後生效');

      expect(player.checked.isCompleted, isTrue);
    });

    testWidgets('部分檔案失敗：照樣叫播放器檢查', (tester) async {
      final player = _CheckedPlayer();
      addTearDown(player.dispose);
      AudiobookPlayer.instance = player;
      final path = zip('partial.zip', {
        'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
        'bookSources.json': jsonEncode([
          {'bookSourceUrl': 'https://b.example', 'bookSourceName': '乙'},
        ]),
        'replaceRules.json': '[{',
      });

      await restore(tester, path, '匯入替換規則失敗：其餘重啟後生效');

      expect(player.checked.isCompleted, isTrue);
    });

    testWidgets('正文讀不出來時用讀者看得懂的名稱提示', (tester) async {
      final path = zip('broken-text.zip', {
        'manifest.json': jsonEncode({'schemaVersion': db.schemaVersion}),
        'bookSources.json': '[]',
        'readerChapterContents.json': '[{',
      });
      await restore(tester, path, '匯入離線正文失敗：其餘重啟後生效');
    });

    testWidgets('還原途中出錯：照樣叫播放器檢查', (tester) async {
      final player = _CheckedPlayer();
      addTearDown(player.dispose);
      AudiobookPlayer.instance = player;

      await restore(tester, '${tempDir.path}/missing.zip', '還原失敗：讀寫檔案失敗');

      expect(player.checked.isCompleted, isTrue);
    });

    testWidgets('選檔器還沒打開時再按一次：只開一個、只問一次', (tester) async {
      picker
        ..path = sources('twice.zip')
        ..opened = 0
        ..gate = Completer();
      addTearDown(() => picker.gate = null);
      await pump(tester);

      await tester.tap(find.text('從備份檔還原'));
      await tester.tap(find.text('從備份檔還原'));
      await tester.pump();
      expect(picker.opened, 1);

      picker.gate!.complete();
      await tester.pumpAndSettle();
      expect(find.text('還原這份備份？'), findsOneWidget);

      // 取消後還能再選一次。
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('從備份檔還原'));
      await tester.pumpAndSettle();
      expect(picker.opened, 2);
      expect(find.text('還原這份備份？'), findsOneWidget);
    });

    testWidgets('選檔器打不開：說明原因，還能再按', (tester) async {
      picker
        ..opened = 0
        ..error = PlatformException(code: 'unknown_path');
      addTearDown(() => picker.error = null);
      await pump(tester);

      await tester.tap(find.text('從備份檔還原'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      expect(find.text('還原失敗：系統功能呼叫失敗'), findsOneWidget);

      await tester.tap(find.text('從備份檔還原'));
      await tester.pump();
      expect(picker.opened, 2);
    });

    testWidgets('沒聽過有聲書：還原不建立播放器', (tester) async {
      await restore(tester, sources('idle.zip'), '還原完成，重新啟動 App 後生效');

      expect(AudiobookPlayer.existing, isNull);
    });
  });

  testWidgets('a full sync covers the app until it is done; back does not '
      'close it', (tester) async {
    await pump(tester);

    await tester.tap(find.text('立即全面同步'));
    await settle(tester);
    expect(find.text('全面同步中'), findsOneWidget);
    expect(find.text('書源（1/2）'), findsOneWidget);

    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('全面同步中'), findsOneWidget, reason: '按返回關不掉');

    store.gate.complete();
    await settle(tester);
    expect(find.text('全面同步中'), findsNothing);
    expect(find.text('全面同步完成'), findsOneWidget);
    expect(store.reads, ['sources.json', 'settings.json']);
    expect(find.textContaining('上次全面同步：'), findsOneWidget);
  });

  testWidgets('全面同步做完時進度框上面疊著別的畫面：只收自己的進度框', (tester) async {
    await pump(tester);

    await tester.tap(find.text('立即全面同步'));
    await settle(tester);
    // 例如途中點了加入書架的連結，開了書籍詳情。
    unawaited(
      Navigator.of(
        tester.element(find.byType(BackupSyncPage)),
        rootNavigator: true,
      ).push(MaterialPageRoute<void>(builder: (_) => const Text('上面的頁'))),
    );
    await tester.pumpAndSettle();

    store.gate.complete();
    await settle(tester);
    expect(find.text('上面的頁'), findsOneWidget);
    expect(find.text('全面同步中', skipOffstage: false), findsNothing);
  });

  testWidgets('cancelling stops before the next kind', (tester) async {
    await pump(tester);

    await tester.tap(find.text('立即全面同步'));
    await settle(tester);
    await tester.tap(find.text('取消'));
    await tester.pump();
    expect(find.text('正在結束…'), findsOneWidget);

    store.gate.complete();
    await settle(tester);
    expect(find.text('全面同步中'), findsNothing);
    expect(find.text('已停下，同步好的資料留著'), findsOneWidget);
    expect(store.reads, ['sources.json']);
  });

  testWidgets('cancelling a full sync still waiting behind the daily sync '
      'closes at once; the full round never runs', (tester) async {
    await pump(tester);
    // 日常的進度同步卡住時按「立即全面同步」，全面同步排在它後面。
    final daily = Completer<void>();
    bases.gate = daily;
    SyncService.instance.syncProgress();
    await tester.tap(find.text('立即全面同步'));
    // 日常那一輪還沒寫出進度，進度條來回跑，等不到畫面靜止。
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('全面同步中'), findsOneWidget);

    // 全面同步還沒開始，取消了就沒有要等的：進度框馬上收，日常那一輪照跑。
    await tester.tap(find.text('取消'));
    await settle(tester);
    expect(find.text('全面同步中'), findsNothing);
    expect(find.text('已停下，同步好的資料留著'), findsOneWidget);

    daily.complete();
    await settle(tester);
    expect(store.reads, isEmpty, reason: '排著的全面同步沒有跑');
  });

  group(
    'the line after the full sync closes tells how that full round ended',
    () {
      testWidgets('cancelling while the last kind syncs: everything was done', (
        tester,
      ) async {
        await pump(tester, gated: 'settings.json');

        await tester.tap(find.text('立即全面同步'));
        await settle(tester);
        await tester.tap(find.text('取消'));
        await tester.pump();
        store.gate.complete();
        await settle(tester);

        expect(find.textContaining('上次全面同步：'), findsOneWidget);
        expect(find.text('全面同步完成'), findsOneWidget);
      });

      testWidgets('a refused file fails the full round even when a progress '
          'round asked for during it succeeds', (tester) async {
        await pump(tester);
        store.refused.add('settings.json');

        await tester.tap(find.text('立即全面同步'));
        await settle(tester);
        SyncService.instance.syncProgress();
        store.gate.complete();
        await settle(tester);

        expect(find.text('全面同步失敗：拒絕存取'), findsOneWidget);
        // 補跑的進度同步成功，不把全面同步失敗的原因從副標清掉。
        expect(find.text('上次同步失敗：拒絕存取'), findsOneWidget);
      });

      testWidgets('a kind that failed before cancelling is reported', (
        tester,
      ) async {
        await pump(tester);
        store.refused.add('sources.json');

        await tester.tap(find.text('立即全面同步'));
        await settle(tester);
        await tester.tap(find.text('取消'));
        await tester.pump();
        store.gate.complete();
        await settle(tester);

        expect(find.text('已停下，同步失敗：拒絕存取'), findsOneWidget);
        expect(find.text('上次同步失敗：拒絕存取'), findsOneWidget);
        expect(store.reads, ['sources.json']);
      });

      testWidgets('a progress round asked for during it that fails does not '
          'fail the full round', (tester) async {
        await pump(tester);

        await tester.tap(find.text('立即全面同步'));
        await settle(tester);
        SyncService.instance.syncProgress();
        // 全面那一輪已經讀過同步空間的歸屬；下一輪開始時讀不到。
        bases.failOwner = true;
        store.gate.complete();
        await settle(tester);

        expect(find.text('全面同步完成'), findsOneWidget);
      });

      testWidgets(
        'an older failure is not reported for a cancelled full sync',
        (tester) async {
          await pump(tester);
          bases.failOwner = true;
          SyncService.instance.syncProgress();
          await settle(tester);
          bases.failOwner = false;
          expect(SyncService.instance.status.value.error, isNotNull);

          await tester.tap(find.text('立即全面同步'));
          await settle(tester);
          await tester.tap(find.text('取消'));
          await tester.pump();
          store.gate.complete();
          await settle(tester);

          expect(find.text('已停下，同步好的資料留著'), findsOneWidget);
        },
      );
    },
  );
}
