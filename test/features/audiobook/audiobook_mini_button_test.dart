import 'dart:math';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/source_type.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/features/audiobook/audiobook_mini_button.dart';
import 'package:night_reader/features/audiobook/audiobook_player.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'audiobook_test_doubles.dart';

final _book = Book(
  bookUrl: 'https://audio.test/book/1',
  origin: 'https://audio.test',
  name: '長夜將盡',
  type: SourceType.audio,
  isInBookshelf: true,
);

/// 一個只有一集的有聲書播放器（假的播放引擎與記憶體資料庫）。
Future<(AudiobookPlayer, AppDatabase)> _player(
  WidgetTester tester, {
  FakeAudioEngine? audio,
}) async {
  SharedPreferences.setMockInitialValues({});
  final db = AppDatabase.forTesting(NativeDatabase.memory());
  final engine = audio ?? FakeAudioEngine();
  late AudiobookPlayer player;
  await tester.runAsync(() async {
    await BookSourceDao(db).upsert(
      BookSource(
        bookSourceUrl: 'https://audio.test',
        bookSourceName: '夜雨聽書',
        bookSourceType: SourceType.audio,
      ),
    );
    await BookDao(db).upsert(_book);
    await ChapterDao(db).insertChapters([
      BookChapter(
        url: 'https://audio.test/ep1',
        title: '第 1 集',
        bookUrl: _book.bookUrl,
      ),
    ]);
    player = AudiobookPlayer(
      engine: () => engine,
      bookDao: BookDao(db),
      chapterDao: ChapterDao(db),
      sourceDao: BookSourceDao(db),
      sourceService: FakeAudioSourceService(),
      sync: FakeSync(),
      playback: RecordingPlayback(),
      random: Random(1),
    );
  });
  return (player, db);
}

void main() {
  for (final brightness in Brightness.values) {
    testWidgets('the round button slides out and back with the tab bar '
        '(${brightness.name})', (tester) async {
      final semantics = tester.ensureSemantics();
      final (player, db) = await _player(tester);
      final hidden = ValueNotifier(false);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(AppStyle.paper, brightness),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomRight,
              child: ValueListenableBuilder<bool>(
                valueListenable: hidden,
                builder: (context, value, _) =>
                    AudiobookMiniButton(player: player, hidden: value),
              ),
            ),
          ),
        ),
      );
      await tester.runAsync(() async {
        await player.open(_book);
        await Future<void>.delayed(const Duration(milliseconds: 200));
      });
      await tester.pumpAndSettle();
      final button = find.bySemanticsLabel('有聲書：長夜將盡');
      final resting = tester.getTopLeft(button);
      double slid() => tester.getTopLeft(button).dx - resting.dx;
      // 讀屏看得到它（收起時不進讀屏）。
      bool announced() =>
          find.semantics.byLabel('有聲書：長夜將盡').evaluate().isNotEmpty;
      expect(announced(), isTrue);

      // 進整頁編輯：往右滑出去，不是下一幀就消失。
      hidden.value = true;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(button, findsOneWidget);
      final halfway = slid();
      expect(halfway, greaterThan(0));
      expect(button.hitTestable(), findsNothing);
      await tester.pump(const Duration(milliseconds: 60));
      expect(slid(), greaterThan(halfway));
      await tester.pumpAndSettle();
      // 收好了：不畫、按不到、不進讀屏。
      expect(
        find.byWidgetPredicate((w) => w is Visibility && !w.visible),
        findsOneWidget,
      );
      expect(button.hitTestable(), findsNothing);
      expect(announced(), isFalse);

      // 出整頁編輯：從右邊滑回原位。
      hidden.value = false;
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      expect(slid(), greaterThan(0));
      await tester.pumpAndSettle();
      expect(slid(), 0);
      expect(button.hitTestable(), findsOneWidget);
      expect(announced(), isTrue);

      // 停止後收聽進度照記，等它寫完才關資料庫。
      await tester.runAsync(() async {
        await player.stop();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pumpWidget(const SizedBox());
      await tester.runAsync(db.close);
      semantics.dispose();
    });
  }

  testWidgets('the round button slides in while a book plays, toggles on a '
      'tap, and leaves when the book is stopped by a swipe down', (
    tester,
  ) async {
    final (player, db) = await _player(tester);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomRight,
            child: AudiobookMiniButton(player: player),
          ),
        ),
      ),
    );
    final button = find.bySemanticsLabel('有聲書：長夜將盡');
    expect(button, findsNothing);

    await tester.runAsync(() async {
      await player.open(_book);
      // 先在畫面外畫好、停一下才滑進來。
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    expect(button.hitTestable(), findsOneWidget);
    expect(player.playing, isTrue);

    await tester.tap(button);
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(player.playing, isFalse);

    await tester.fling(button, const Offset(0, 120), 1000);
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    expect(player.book, isNull);
    expect(button, findsNothing);

    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
  });

  // 有些音檔開好才知道總長。停著時播放位置不會再回報，外圈要自己跟上。
  testWidgets('the ring shows the progress once the length of a paused '
      'episode is known', (tester) async {
    final engine = FakeAudioEngine()..openDuration = null;
    final (player, db) = await _player(tester, audio: engine);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(body: AudiobookMiniButton(player: player)),
      ),
    );
    await tester.runAsync(() async {
      await player.open(_book);
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    engine.advance(const Duration(milliseconds: 1200));
    await tester.runAsync(player.pause);
    await tester.pumpAndSettle();
    final ring = find
        .descendant(
          of: find.byType(AudiobookMiniButton),
          matching: find.byWidgetPredicate(
            (w) => w is CustomPaint && w.painter != null,
          ),
        )
        .last;
    expect(ring, paintsExactlyCountTimes(#drawArc, 1), reason: '只有底圈');

    engine.reportDuration(const Duration(milliseconds: 2400));
    await tester.pump();
    expect(
      ring,
      paints
        ..arc()
        ..arc(sweepAngle: pi),
    );

    await tester.runAsync(() async {
      await player.stop();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
  });

  testWidgets('the ring is only redrawn once it has moved a pixel', (
    tester,
  ) async {
    final engine = FakeAudioEngine();
    final (player, db) = await _player(tester, audio: engine);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(body: AudiobookMiniButton(player: player)),
      ),
    );
    await tester.runAsync(() async {
      await player.open(_book);
      await Future<void>.delayed(const Duration(milliseconds: 200));
    });
    await tester.pumpAndSettle();
    final circumference =
        AudiobookMiniButton.size * pi * tester.view.devicePixelRatio;

    // 20 分鐘一集播一分鐘，每半秒回報一次。
    var frames = 0;
    for (var i = 1; i <= 120; i++) {
      engine.advance(Duration(milliseconds: 60000 + i * 500));
      if (tester.binding.hasScheduledFrame) frames++;
      await tester.pump(const Duration(milliseconds: 500));
    }
    expect(frames, lessThanOrEqualTo((circumference / 20).ceil() + 1));
    expect(frames, greaterThanOrEqualTo((circumference / 20).floor() - 1));

    await tester.runAsync(() async {
      await player.stop();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    });
    await tester.pumpWidget(const SizedBox());
    await tester.runAsync(db.close);
  });
}
