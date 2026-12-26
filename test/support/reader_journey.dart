// 從書架開始走讀者用的路徑。只替換系統選檔器，書檔、資料庫、閱讀進度與排版都用真的。
import 'dart:io';
import 'dart:math';

import 'package:drift/native.dart';
import 'package:file_picker/file_picker.dart';
// ignore: implementation_imports
import 'package:file_picker/src/platform/file_picker_platform_interface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/diagnostics/crash_handler.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/features/settings/reading_settings_page.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import 'app_harness.dart';
import 'heavy.dart';
import 'reader_menu.dart';
import 'reader_ready.dart';

const _bookName = '山中月';

// 每個平台用獨立測試檔，避免書庫與背景工作沿用上一個測試的假時鐘。
void readerJourney(TargetPlatform platform) {
  testWidgets('空書架、偏好、發現、匯入、跨章與升級後重開續讀', (tester) async {
    setUpPhone(tester);
    final previousPicker = FilePickerPlatform.instance;
    final fatal = WidgetController.hitTestWarningShouldBeFatal;
    WidgetController.hitTestWarningShouldBeFatal = true;
    late Directory dir;
    await tester.runAsync(() async {
      dir = await Directory.systemTemp.createTemp('nr-journey-');
      final path = dir.path;
      AppStoragePaths.useRoots((
        documents: path,
        support: path,
        temporary: path,
      ));
      CrashHandler.logDirectoryForTesting = () async => dir;
      final txt = File(p.join(path, '$_bookName.txt'));
      await txt.writeAsString(_chapters());
      FilePickerPlatform.instance = _PickOneFile(txt.path);
    });
    addTearDown(() async {
      WidgetController.hitTestWarningShouldBeFatal = fatal;
      FilePickerPlatform.instance = previousPicker;
      CrashHandler.resetLogDirectoryForTesting();
      await closeAppDatabase();
      await dir.delete(recursive: true);
    });

    // 第一次啟動、把已有資料的檔案還原為舊結構交給 App 升級、再正常重開一次。
    final db = File(p.join(dir.path, 'library.db'));
    final prefs = <String, Object>{PreferKey.readerFontSize: 18.0};
    var savedOffset = 0;
    for (var launch = 0; launch < 3; launch++) {
      await tester.runAsync(
        () => setUpApp(
          prefs: prefs,
          openDatabase: () => NativeDatabase(
            db,
            setup: (raw) {
              if (launch != 1) return;
              // schema 23 沒有讀者分組的同步識別碼。保留剛才讀過的書與進度。
              raw.execute('ALTER TABLE book_groups DROP COLUMN syncId');
              raw.execute(
                "INSERT INTO book_groups (groupId, groupName) VALUES (17, '待續')",
              );
              raw.execute('PRAGMA user_version = 23');
            },
          ),
        ),
      );
      await pumpApp(tester);
      _healthy(tester);
      if (launch == 0) {
        await _preferencesAndExplore(tester);
        await tester.tap(find.text('加入本地書籍').hitTestable().first);
        for (
          var i = 0;
          i < 300 && find.text(_bookName).hitTestable().evaluate().isEmpty;
          i++
        ) {
          await settleRound(tester, i);
          _healthy(tester);
        }
      } else {
        final current = getIt<AppDatabase>();
        final group = await current
            .customSelect('SELECT syncId FROM book_groups WHERE groupId = 17')
            .getSingle();
        expect(group.read<String>('syncId'), isNotEmpty);
        final book = (await getIt<BookDao>().getInBookshelf()).single;
        expect(book.name, _bookName);
        expect(book.chapterIndex, 1);
        expect(book.charOffset, savedOffset);
        expect(
          getIt<SharedPreferences>().getDouble(PreferKey.readerFontSize),
          18.5,
        );
      }
      expect(find.text(_bookName).hitTestable(), findsWidgets);
      await openReader(tester, _bookName);
      expect(readerTextReady(), isTrue);
      final runtime = readerRuntimeOf(tester);
      expect(runtime.state.visibleLocation.chapterIndex, launch == 0 ? 0 : 1);
      if (launch != 0) {
        expect(runtime.state.visibleLocation.charOffset, savedOffset);
      }
      if (launch == 0) {
        for (
          var i = 0;
          i < 20 && runtime.state.visibleLocation.chapterIndex == 0;
          i++
        ) {
          await _readOn(tester);
        }
      }
      final before = runtime.state.visibleLocation.charOffset;
      await _readOn(tester);
      expect(runtime.state.visibleLocation.chapterIndex, 1);
      expect(runtime.state.visibleLocation.charOffset, greaterThan(before));
      expect(readerTextReady(), isTrue);
      if (launch == 2 && heavyTests) await _exerciseReader(tester);
      await tester.binding.handlePopRoute();
      await settle(tester);
      _healthy(tester);
      expect(find.text(_bookName).hitTestable(), findsWidgets);
      final saved = (await getIt<BookDao>().getInBookshelf()).single;
      expect(saved.chapterIndex, 1);
      expect(saved.charOffset, greaterThan(0));
      savedOffset = saved.charOffset;
      final preferences = getIt<SharedPreferences>();
      for (final key in preferences.getKeys()) {
        prefs[key] = preferences.get(key)!;
      }
      await tester.pumpWidget(const SizedBox.shrink());
      await settle(tester);
      await tester.runAsync(() async {
        expect(await CrashHandler.readLogs(), isEmpty);
        await closeAppDatabase();
      });
    }
  }, variant: TargetPlatformVariant.only(platform));
}

void _healthy(WidgetTester tester) {
  expect(tester.takeException(), isNull);
  expect(find.textContaining('這部分無法顯示'), findsNothing);
  expect(find.byType(ErrorWidget), findsNothing);
}

Future<void> _preferencesAndExplore(WidgetTester tester) async {
  Future<void> tap(Finder finder) async {
    await tester.tap(finder.hitTestable().last);
    await settle(tester);
    _healthy(tester);
  }

  expect(find.text('加入本地書籍').hitTestable(), findsWidgets);
  await tap(find.text('我的'));
  await tap(find.text('閱讀偏好'));
  expect(find.byType(ReadingSettingsPage), findsOneWidget);
  expect(find.text('標題字號'), findsOneWidget);
  await tap(find.bySemanticsLabel('增加字號'));
  for (final dy in [-350.0, 350.0]) {
    await tester.drag(find.byType(ReadingSettingsPage), Offset(0, dy));
    await settle(tester);
    _healthy(tester);
  }
  await tester.binding.handlePopRoute();
  await settle(tester);
  expect(getIt<SharedPreferences>().getDouble(PreferKey.readerFontSize), 18.5);
  await tap(find.text('發現'));
  expect(find.text('還沒有書源'), findsWidgets);
  await tap(find.text('書架'));
}

Future<void> _readOn(WidgetTester tester) async {
  await tester.timedDragFrom(
    const Offset(196, 630),
    const Offset(0, -400),
    const Duration(milliseconds: 650),
  );
  await settle(tester);
  _healthy(tester);
}

Future<void> _exerciseReader(WidgetTester tester) async {
  // 任何一步出錯都能照紀錄重跑，包含框架的手勢與生命週期錯誤。
  debugPrint('HEAVY_SEED=$testSeed');
  for (var round = 0; round < 3; round++) {
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed,
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
      await tester.pump();
    }
    await settle(tester);
    _healthy(tester);
    final seed = testSeed + round;
    final random = Random(seed);
    for (var gesture = 0; gesture < 20; gesture++) {
      if (gesture % 5 == 0) {
        await showReaderMenu(tester);
        await tester.tapAt(const Offset(196, 400));
        await waitForReaderMenu(tester, shown: false);
        _healthy(tester);
      }
      final distance = 40.0 + random.nextInt(150);
      final duration = Duration(milliseconds: 200 + random.nextInt(200));
      final x = 60.0 + random.nextInt(250);
      // 一來一回，反覆改變速度與落點。保持在長章中間，結束時還要能續讀。
      for (final dy in [-distance, distance]) {
        await tester.timedDragFrom(Offset(x, 400), Offset(0, dy), duration);
        await settle(tester, const Duration(milliseconds: 500));
        _healthy(tester);
        expect(
          readerTextReady(),
          isTrue,
          reason: 'HEAVY_SEED=$testSeed，第 ${round + 1} 輪第 ${gesture + 1} 組',
        );
      }
    }
  }
}

String _chapters() => [
  for (final (title, count) in [('第一章 入山', 8), ('第二章 月出', 100), ('第三章 下山', 8)])
    '$title\n${List.generate(count, (i) => '　　月光照著山路，讀書的人還沒有回家，這是他走的第 $i 里路。').join('\n')}\n',
].join('\n');

/// 系統的選檔畫面換成直接交出 [path]。
class _PickOneFile extends FilePickerPlatform {
  _PickOneFile(this.path);

  final String path;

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
  }) async => FilePickerResult([
    PlatformFile(
      path: path,
      name: p.basename(path),
      size: File(path).lengthSync(),
    ),
  ]);
}
