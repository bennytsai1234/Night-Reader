// 點了桌面捷徑：在整個 App 上打開那本書（小說、漫畫、有聲書），手上那本先照
// 平常離開。

import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/app_lock/app_lock.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/constant/source_type.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/platform/continue_shortcut.dart';
import 'package:night_reader/core/playback/audio_focus.dart';
import 'package:night_reader/features/association/continue_shortcut_opener.dart';
import 'package:night_reader/features/audiobook/audiobook_page.dart';
import 'package:night_reader/features/audiobook/audiobook_player.dart';
import 'package:night_reader/features/comic_reader/comic_reader_page.dart';
import 'package:night_reader/features/reader/screen/reader_page.dart';
import 'package:night_reader/shared/navigation/book_open_route.dart';
import 'package:night_reader/shared/navigation/open_book_routes.dart';
import 'package:night_reader/shared/navigation/root_navigator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';
import '../audiobook/audiobook_test_doubles.dart';

const _other = 'https://www.example.com/book/2000/';
const _comic = 'local://comic/1';
const _audioOrigin = 'https://audio.test';
const _audio = '$_audioOrigin/book/1';

class _FakePlatform implements ContinueShortcutPlatform {
  String? _opened;
  VoidCallback? _handler;

  void tap(String bookUrl) {
    _opened = bookUrl;
    _handler?.call();
  }

  @override
  Future<String?> takeOpened() async {
    final opened = _opened;
    _opened = null;
    return opened;
  }

  @override
  set onOpened(VoidCallback? handler) => _handler = handler;

  @override
  Future<bool> show({required String label, required String bookUrl}) async =>
      true;

  @override
  Future<bool> hide({required String label}) async => true;
}

class _FakeLockPlatform extends Fake implements AppLockPlatform {
  final answer = Completer<AppLockAuthResult>();

  @override
  Future<AppLockAuthResult> authenticate() => answer.future;

  @override
  Future<bool> supported() async => true;

  @override
  Future<void> configure({required bool cover, required bool locked}) async {}

  @override
  Future<int?> coverId() async => null;

  @override
  void onRetryUncover(VoidCallback? retry) {}
}

void main() {
  late _FakePlatform platform;
  late ContinueShortcutOpener opener;

  /// 開 App、播完進場，捷徑接好。
  Future<void> open(
    WidgetTester tester, {
    Future<void>? launchSettled,
    AppLock? lock,
    String? tappedBefore,
    Future<void> Function()? seed,
  }) async {
    setUpPhone(tester);
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary();
      // 沒有目錄的書會連書源抓：測試裡一律回 400，閱讀器開成取不到正文。
      await getIt<NetworkService>().init(ephemeral: true);
      await seed?.call();
    });
    await pumpApp(tester);
    platform = _FakePlatform();
    if (tappedBefore != null) platform.tap(tappedBefore);
    opener = ContinueShortcutOpener(
      platform: platform,
      books: getIt<BookDao>(),
      launchSettled: launchSettled ?? Future<void>.value(),
      lock: lock ?? AppLock(platform: _FakeLockPlatform()),
    )..start();
    addTearDown(opener.dispose);
  }

  Future<void> until(WidgetTester tester, bool Function() done) async {
    for (var i = 0; i < 200 && !done(); i++) {
      await settle(tester, const Duration(milliseconds: 50));
    }
    expect(done(), isTrue, reason: '推進 10 秒仍沒等到');
  }

  String? readingUrl() => openBookRoutes.reading?.book.bookUrl;

  testWidgets('點捷徑開 App：進場播完才打開，停在上次的地方', (tester) async {
    final settled = Completer<void>();
    await open(tester, launchSettled: settled.future, tappedBefore: kBookUrl);
    await settle(tester);
    expect(find.byType(ReaderPage), findsNothing);

    settled.complete();
    await until(tester, readerSettled);
    final page = tester.widget<ReaderPage>(find.byType(ReaderPage));
    expect(page.book.bookUrl, kBookUrl);
    expect(page.openTarget!.location.chapterIndex, 2);
    await tearDownApp(tester);
  });

  testWidgets('要解鎖的先解鎖，解鎖前不換頁', (tester) async {
    SharedPreferences.setMockInitialValues({
      PreferKey.appLockMode: AppLockMode.onLeave.name,
    });
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final lockPlatform = _FakeLockPlatform();
    final lock = AppLock(platform: lockPlatform)
      ..start(await SharedPreferences.getInstance());
    addTearDown(lock.dispose);
    await open(tester, lock: lock);
    platform.tap(kBookUrl);
    await settle(tester);
    expect(readingUrl(), isNull);

    lockPlatform.answer.complete(AppLockAuthResult.passed);
    await tester.pump();
    lock.markOpened();
    await until(tester, () => readingUrl() == kBookUrl);
    await tearDownApp(tester);
  });

  testWidgets('在別的頁面也直接打開，返回回到那一頁', (tester) async {
    await open(tester);
    unawaited(
      rootNavigatorKey.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('別的頁面')),
        ),
      ),
    );
    await settle(tester);
    platform.tap(kBookUrl);
    await until(tester, readerSettled);
    await rootNavigatorKey.currentState!.maybePop();
    await until(tester, () => readingUrl() == null);
    await settle(tester);
    expect(find.text('別的頁面').hitTestable(), findsOneWidget);
    await tearDownApp(tester);
  });

  testWidgets('正在看同一本就留在原位置', (tester) async {
    await open(tester);
    await openReader(tester);
    final route = openBookRoutes.reading;
    platform.tap(kBookUrl);
    await settle(tester);
    expect(openBookRoutes.reading, same(route));
    expect(find.byType(ReaderPage), findsOneWidget);
    await tearDownApp(tester);
  });

  testWidgets('正在看另一本：選單開著也先離開、存好進度再換過去', (tester) async {
    await open(tester);
    await openReader(tester);
    final before = await tester.runAsync(
      () => getIt<BookDao>().getByUrl(kBookUrl),
    );
    await showReaderMenu(tester);
    platform.tap(_other);
    await until(tester, () => readingUrl() == _other);
    await settle(tester);
    expect(find.byType(ReaderPage), findsOneWidget);
    final after = await tester.runAsync(
      () => getIt<BookDao>().getByUrl(kBookUrl),
    );
    expect(after!.durChapterTime, greaterThan(before!.durChapterTime));
    expect(after.chapterIndex, before.chapterIndex);
    await tearDownApp(tester);
  });

  testWidgets('手上的書沒加入書架：照平常問，取消就留著', (tester) async {
    const unshelved = 'https://www.example.com/book/9000/';
    await open(tester);
    unawaited(
      rootNavigatorKey.currentState!.push(
        BookOpenRoute(
          book: Book(bookUrl: unshelved, origin: kOrigin, name: '試讀的書'),
        ),
      ),
    );
    await settle(tester);
    platform.tap(kBookUrl);
    await until(tester, () => find.text('把《試讀的書》加入書架？').evaluate().isNotEmpty);
    await settle(tester);
    await tester.tap(find.text('取消'));
    await settle(tester);
    expect(readingUrl(), unshelved);
    await tearDownApp(tester);
  });

  testWidgets('點捷徑時已經開著「加入書架？」：等使用者回答，不替人選不加入', (tester) async {
    const unshelved = 'https://www.example.com/book/9000/';
    final book = Book(bookUrl: unshelved, origin: kOrigin, name: '試讀的書');
    await open(tester);
    // 開 App 會清掉上次留下的未上架書，之後才放進去。
    await settle(tester);
    await tester.runAsync(() => getIt<BookDao>().upsert(book));
    unawaited(rootNavigatorKey.currentState!.push(BookOpenRoute(book: book)));
    await settle(tester);
    final question = find.text('把《試讀的書》加入書架？');
    unawaited(rootNavigatorKey.currentState!.maybePop());
    await until(tester, () => question.evaluate().isNotEmpty);
    await settle(tester);

    platform.tap(kBookUrl);
    await settle(tester);
    await settle(tester);
    expect(question, findsOneWidget);
    expect(readingUrl(), unshelved);
    final kept = await tester.runAsync(
      () => getIt<BookDao>().getByUrl(unshelved),
    );
    expect(kept, isNotNull);

    await tester.tap(find.text('加入書架').last);
    await until(tester, () => readingUrl() == kBookUrl);
    final added = await tester.runAsync(
      () => getIt<BookDao>().getByUrl(unshelved),
    );
    expect(added!.isInBookshelf, isTrue);
    await settle(tester);
    await tearDownApp(tester);
  });

  testWidgets('指著已經移出書架的書：提示，不換頁', (tester) async {
    await open(tester);
    platform.tap('https://www.example.com/book/gone/');
    await until(tester, () => find.text('這本書已移出書架').evaluate().isNotEmpty);
    expect(readingUrl(), isNull);
    await tearDownApp(tester);
  });

  testWidgets('漫畫開漫畫閱讀器', (tester) async {
    await open(
      tester,
      seed: () => getIt<BookDao>().upsert(
        Book(
          bookUrl: _comic,
          origin: 'local',
          name: '夜行漫畫',
          type: SourceType.image,
          isInBookshelf: true,
        ),
      ),
    );
    platform.tap(_comic);
    await until(
      tester,
      () => find.byType(ComicReaderPage).evaluate().isNotEmpty,
    );
    await settle(tester);
    await tearDownApp(tester);
  });

  testWidgets('有聲書開播放器，不自己出聲', (tester) async {
    final engine = FakeAudioEngine();
    await open(
      tester,
      seed: () async {
        await getIt<BookSourceDao>().upsert(
          BookSource(
            bookSourceUrl: _audioOrigin,
            bookSourceName: '聽書',
            bookSourceType: SourceType.audio,
          ),
        );
        await getIt<BookDao>().upsert(
          Book(
            bookUrl: _audio,
            origin: _audioOrigin,
            name: '長夜將盡',
            type: SourceType.audio,
            chapterIndex: 1,
            charOffset: 95000,
            totalChapterNum: 3,
            isInBookshelf: true,
          ),
        );
        await getIt<ChapterDao>().insertChapters([
          for (var i = 0; i < 3; i++)
            BookChapter(
              url: '$_audioOrigin/ep$i',
              title: '第 ${i + 1} 集',
              bookUrl: _audio,
              index: i,
            ),
        ]);
      },
    );
    final player = AudiobookPlayer(
      engine: () => engine,
      bookDao: getIt<BookDao>(),
      chapterDao: getIt<ChapterDao>(),
      sourceDao: getIt<BookSourceDao>(),
      sourceService: FakeAudioSourceService(),
      sync: FakeSync(),
      playback: RecordingPlayback(),
      audioFocus: AudioFocus(platform: FakeAudioFocusSession()),
      random: Random(1),
    );
    AudiobookPlayer.instance = player;
    addTearDown(() => AudiobookPlayer.instance = null);

    platform.tap(_audio);
    await until(tester, () => player.phase == AudiobookPhase.paused);
    await settle(tester);
    expect(find.byType(AudiobookPage), findsOneWidget);
    expect(engine.opened.single.$2, const Duration(milliseconds: 95000));
    expect(player.playing, isFalse);
    unawaited(player.stop());
    await settle(tester);
    await tearDownApp(tester);
  });
}
