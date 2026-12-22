import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/features/audiobook/audiobook_page.dart';
import 'package:night_reader/features/audiobook/audiobook_player.dart';
import 'package:night_reader/shared/navigation/book_open_route.dart';

import '../../../support/app_harness.dart';
import '../../../support/large_text.dart';
import '../../../support/media_seeds.dart';
import '../../../features/audiobook/audiobook_test_doubles.dart';

void main() {
  setUpAll(loadLargeTextFonts);

  testWidgets('漫畫閱讀器與有聲書播放器在最大字級下看得完、按得到', (tester) async {
    late Book comic;
    late (Book, AudiobookPlayer, FakeAudioEngine) audio;

    OpenScreen comicPage(List<String> then, {bool menu = true}) =>
        (tester) async {
          pushRoute(tester, BookOpenRoute(book: comic));
          for (var i = 0; i < 3; i++) {
            await settleScreen(tester);
          }
          if (!menu) return;
          final view = tester.view;
          await tester.tapAt(
            (view.physicalSize / view.devicePixelRatio).center(Offset.zero),
          );
          await settleScreen(tester);
          for (final label in then) {
            await tapOn(tester, label);
          }
        };

    OpenScreen audioPage([List<String> then = const []]) => (tester) async {
      final (book, player, engine) = audio;
      await page(() => AudiobookPage(book: book, player: player))(tester);
      engine.advance(const Duration(minutes: 8, seconds: 12));
      await settle(tester);
      for (final label in then) {
        await tapOn(tester, label);
      }
    };

    await checkLargeText(
      tester,
      seed: () async {
        comic = await seedComic();
        audio = await seedAudiobook();
      },
      {
        'comic': comicPage([], menu: false),
        'comic_menu': comicPage([]),
        'comic_toc': comicPage(['目錄']),
        'comic_preferences': comicPage(['漫畫偏好']),
        'comic_more': comicPage(['更多']),
        'audiobook': audioPage(),
        'audiobook_menu': audioPage(['更多']),
        'audiobook_speed': audioPage(['倍速']),
        'audiobook_timer': audioPage(['定時']),
      },
    );
    unawaited(audio.$2.stop());
    await tester.pump(const Duration(seconds: 1));
  });
}
