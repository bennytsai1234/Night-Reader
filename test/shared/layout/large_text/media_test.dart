import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/source_type.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/features/audiobook/audiobook_page.dart';
import 'package:night_reader/features/audiobook/audiobook_player.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/comic_reader/comic_chapter_transition.dart';
import 'package:night_reader/features/comic_reader/comic_page_view.dart';
import 'package:night_reader/features/source_login/source_failure_remedy.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_style.dart';
import 'package:night_reader/shared/navigation/book_open_route.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/widgets/popups/popup_routes.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';

import '../../../support/app_harness.dart';
import '../../../support/large_text.dart';
import '../../../support/login_wall_seeds.dart';
import '../../../support/media_seeds.dart';
import '../../../features/audiobook/audiobook_test_doubles.dart';

/// 漫畫閱讀器的紙。
Widget _paper(Widget child) => Builder(
  builder: (context) => Scaffold(
    backgroundColor: StylePalette.of(context).readerBackground,
    body: child,
  ),
);

/// 漫畫兩話之間那一塊，下一話載入失敗。
OpenScreen _transition(
  ComicTransitionContent content, {
  SourceFailureRemedy? remedy,
}) => page(
  () => _paper(
    SingleChildScrollView(
      child: Builder(
        builder: (context) => ComicChapterTransition(
          content: content,
          foreground: StylePalette.of(context).readerText,
          accent: Theme.of(context).colorScheme.primary,
          onRetry: () {},
          remedy: remedy,
        ),
      ),
    ),
  ),
);

const _failed = ComicTransitionContent(
  fromTitle: '第 12 話 星港的最後一班船（上）',
  toTitle: '第 14 話 沒有人記得的航線與燈塔',
  gap: 1,
  status: ComicTransitionFailed('書源要登入，登入書源後重試'),
);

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
        await getIt<BookSourceDao>().upsert(
          lockedSource(type: SourceType.image),
        );
      },
      {
        'comic': comicPage([], menu: false),
        'comic_menu': comicPage([]),
        'comic_toc': comicPage(['目錄']),
        'comic_preferences': comicPage(['漫畫偏好']),
        'comic_more': comicPage(['更多']),
        'comic_end': _transition(
          const ComicTransitionContent(fromTitle: '第 12 話', toTitle: null),
        ),
        'comic_failed': _transition(_failed),
        'comic_failed_remedy': _transition(
          _failed,
          remedy: SourceFailureRemedy(
            label: '前往驗證',
            icon: Icons.open_in_browser_rounded,
            run: (_) async => false,
          ),
        ),
        'audio_detail': (tester) =>
            page(() => BookDetailPage(book: audio.$1))(tester),
        'audio_detail_download': (tester) => page(
          () => BookDetailPage(book: audio.$1),
          then: ['更多', '下載音訊'],
        )(tester),
        'audio_detail_range': (tester) => page(
          () => BookDetailPage(book: audio.$1),
          then: ['更多', '下載音訊', '指定範圍'],
        )(tester),
        'audiobook': audioPage(),
        // 捲到底時最後一集要在倍速那排圓鈕上面，不被蓋住。
        'audiobook_end': (tester) async {
          await audioPage()(tester);
          await tester.drag(
            find.byType(CustomScrollView).last,
            const Offset(0, -5000),
          );
          await settleScreen(tester);
          expect(
            tester.getBottomLeft(find.text('第 12 集 天明')).dy,
            lessThan(tester.getTopLeft(find.byTooltip('倍速')).dy),
          );
        },
        'audiobook_menu': audioPage(['更多']),
        'audiobook_speed': audioPage(['倍速']),
        'audiobook_timer': audioPage(['定時']),
        'audiobook_timer_custom': audioPage(['定時', '自訂']),
        'comic_page_failed': page(
          () => _paper(
            DerivedTheme(
              derive: ReaderMenuStyle.paperThemeOf,
              child: ComicLoadError.view(
                title: '這張圖載不到',
                error: StateError('書源要登入，登入書源後重試'),
                onRetry: () {},
                remedy: null,
                more: [
                  AppStateAction(
                    label: '用網頁開啟',
                    icon: Icons.public_rounded,
                    onPressed: () {},
                  ),
                ],
              ),
            ),
          ),
        ),
        // 沒存目錄、書源也刪了。
        'comic_open_failed': (tester) async {
          pushRoute(
            tester,
            BookOpenRoute(
              book: lockedBook('失落的漫畫', type: SourceType.image)
                ..origin = 'https://gone.example',
            ),
          );
          for (var i = 0; i < 3; i++) {
            await settleScreen(tester);
          }
        },
        'comic_open_failed_login': (tester) async {
          await tester.runAsync(installLoginWall);
          pushRoute(
            tester,
            BookOpenRoute(book: lockedBook('上鎖的漫畫', type: SourceType.image)),
          );
          for (var i = 0; i < 3; i++) {
            await settleScreen(tester);
          }
        },
        // 沒存目錄、書源也抓不到；會換掉正在播的書，放最後。
        'audiobook_failed': page(
          () => AudiobookPage(
            book: Book(
              bookUrl: 'https://audio.example.com/book/9',
              origin: audio.$1.origin,
              originName: audio.$1.originName,
              name: '失落的有聲書',
              author: '佚名',
              type: audio.$1.type,
            ),
            player: audio.$2,
          ),
        ),
      },
    );
    unawaited(audio.$2.stop());
    await tester.pump(const Duration(seconds: 1));
  });
}
