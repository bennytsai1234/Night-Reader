import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/chinese/chinese_utils.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/chapter_trace_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/reading/chapter_trace.dart';
import 'package:night_reader/features/reader/book_map/read_trace.dart';
import 'package:night_reader/features/reader/book_map/read_trace_recorder.dart';
import 'package:night_reader/features/reader/book_map/reader_return_place.dart';
import 'package:night_reader/features/reader/chapter/reader_content.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_segmenter.dart';
import 'package:night_reader/features/reader/viewport/reader_viewport_controller.dart';

/// 朗讀念完的句子什麼時候寫進資料庫（ADR 0105）。
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  late AppDatabase db;
  setUpAll(() async {
    ChineseUtils.initializeFromDictionaryData([
      for (final path in ChineseUtils.dictionaryAssetPaths)
        File(path).readAsStringSync(),
    ]);
    await ChineseDisplay.loaded;
    db = AppDatabase.forTesting(NativeDatabase.memory());
  });
  tearDownAll(() => db.close());

  void hide() => [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ].forEach(binding.handleAppLifecycleStateChanged);
  void show() => [
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ].forEach(binding.handleAppLifecycleStateChanged);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  tearDown(() {
    if (binding.lifecycleState == AppLifecycleState.paused) show();
  });

  final book = Book(bookUrl: 'https://a.test/', name: '夜航', author: '某人');
  final chapters = [BookChapter(url: 'https://a.test/0', title: '第一章')];
  final content = ReaderContent.fromRaw(
    chapterIndex: 0,
    title: '',
    rawText: List.filled(2500, '窗外又下起了大雨。').join('\n'),
  );
  final sentences = const ReaderTtsSegmenter().segment(
    text: content.displayText,
    chapterIndex: 0,
    startOffset: 0,
  );

  /// 跑 [body]；測試的時鐘是假的，照 `pump` 給的時間走。
  void check(
    String name,
    Future<void> Function(
      WidgetTester tester,
      _Saves dao,
      ReadTrace trace,
      ReadTraceRecorder recorder,
    )
    body, {
    bool leaves = false,
  }) => testWidgets(name, (tester) async {
    final dao = _Saves(db, tester.binding.clock.now);
    final trace = ReadTrace(
      book: book,
      dao: dao,
      chapters: () => chapters,
      chaptersRevision: () => 1,
    );
    final recorder = ReadTraceRecorder(
      trace: trace,
      returnPlace: ReaderReturnPlace(
        book: book,
        dao: null,
        chapterAt: (index) => chapters[index],
        find: trace.find,
      ),
      viewport: ReaderViewportController(),
      runtime: () => null,
      isBlocked: () => true,
    )..watch(null);
    await body(tester, dao, trace, recorder);
    if (!leaves) {
      recorder.dispose();
      trace.dispose();
    }
    await tester.pump();
  });

  for (final (millis, moveEvery) in [(5000, 0), (5000, 3), (1500, 1)]) {
    check('背景朗讀每 ${millis / 1000} 秒一句、'
        '${moveEvery == 0 ? '畫面沒動' : '每 $moveEvery 句捲動一次'}：'
        '念完的 30 秒內一定寫到，一小時不超過 120 次', (tester, dao, trace, recorder) async {
      hide();
      var last = tester.binding.clock.now();
      for (var i = 0; i < 3600000 ~/ millis; i++) {
        recorder.heard(content, sentences[i]);
        await tester.pump(const Duration(milliseconds: 100));
        if (moveEvery > 0 && (i + 1) % moveEvery == 0) recorder.moved();
        await tester.pump(Duration(milliseconds: millis - 100));
      }
      expect(dao.saves.length, inInclusiveRange(119, 120));
      for (final at in dao.saves) {
        expect(
          at.difference(last),
          lessThanOrEqualTo(const Duration(seconds: 30)),
        );
        last = at;
      }
    });
  }

  check('念得慢、中間停很久，每一句仍在 30 秒內寫到', (tester, dao, trace, recorder) async {
    hide();
    for (final (i, wait) in [1, 29, 31, 45, 90, 3].indexed) {
      recorder.heard(content, sentences[i]);
      final wrote = dao.saves.length;
      await tester.pump(const Duration(seconds: 30));
      expect(dao.saves.length, greaterThan(wrote));
      expect(dao.last.single.heard.covers(0, 9), isTrue);
      await tester.pump(Duration(seconds: wait));
    }
    // 沒有新的就不空寫。
    final wrote = dao.saves.length;
    await tester.pump(const Duration(minutes: 10));
    expect(dao.saves, hasLength(wrote));
  });

  for (final end in ['停止朗讀', '回到前景', '離開閱讀頁']) {
    check('在背景$end，馬上寫完', leaves: end == '離開閱讀頁', (
      tester,
      dao,
      trace,
      recorder,
    ) async {
      hide();
      recorder.heard(content, sentences[0]);
      await tester.pump(const Duration(seconds: 5));
      expect(dao.saves, isEmpty);
      switch (end) {
        case '停止朗讀':
          recorder.saveHeard();
        case '回到前景':
          show();
        default:
          recorder.dispose();
          trace.dispose();
      }
      await tester.pump();
      expect(dao.saves, hasLength(1));
      expect(dao.last.single.heard.covers(0, 5), isTrue);
      await tester.pump(const Duration(minutes: 2));
      expect(dao.saves, hasLength(1));
    });
  }

  check('在前景照舊：停住 2 秒才寫，捲動時重新等；退到背景當下就寫', (tester, dao, trace, recorder) async {
    recorder.heard(content, sentences[0]);
    await tester.pump(const Duration(milliseconds: 1500));
    recorder.moved();
    await tester.pump(const Duration(milliseconds: 1900));
    expect(dao.saves, isEmpty);
    await tester.pump(const Duration(milliseconds: 200));
    expect(dao.saves, hasLength(1));
    recorder.heard(content, sentences[1]);
    hide();
    await tester.pump();
    expect(dao.saves, hasLength(2));
  });

  for (final event in ['停止', '回前景']) {
    check('背景朗讀$event，等未完成的寫入及最後一句都結束', (tester, dao, trace, recorder) async {
      hide();
      await tester.pump();
      dao.gate = Completer<void>();
      recorder.heard(content, sentences[0]);
      await tester.pump(const Duration(seconds: 30));
      expect(dao.saves, hasLength(1));
      recorder.heard(content, sentences[1]);
      if (event == '停止') {
        recorder.saveHeard();
      } else {
        show();
      }
      var finished = false;
      final waiting = trace.pendingWrites.then((_) => finished = true);
      await tester.pump();
      expect(finished, isFalse);
      expect(dao.saves, hasLength(1));
      dao.gate!.complete();
      await tester.pump();
      await waiting;
      expect(dao.saves, hasLength(2));
      final last = sentences[1];
      expect(
        dao.last.single.heard.covers(last.startCharOffset, last.endCharOffset),
        isTrue,
      );
    });
  }

  check('在背景還沒寫就換源：先寫完才搬', (tester, dao, trace, recorder) async {
    hide();
    recorder.heard(content, sentences[0]);
    var wroteFirst = false;
    await trace.moveTo(book, () async => wroteFirst = dao.saves.length == 1);
    expect(wroteFirst, isTrue);
  });
}

/// 記下什麼時候寫、寫了什麼。
class _Saves extends ChapterTraceDao {
  _Saves(super.db, this.now);

  final DateTime Function() now;
  final saves = <DateTime>[];
  Completer<void>? gate;
  List<ChapterTrace> last = const [];

  @override
  Future<List<ChapterTrace>> getByBook(String name, String author) async => [];

  @override
  Future<void> save(
    Iterable<ChapterTrace> changed, {
    Iterable<ChapterTrace> gone = const [],
  }) async {
    if (changed.isEmpty) return;
    saves.add(now());
    last = changed.toList();
    await gate?.future;
  }
}
