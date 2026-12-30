import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/bookmark_dao.dart';
import 'package:night_reader/core/database/dao/highlight_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/reading/bookmark.dart';
import 'package:night_reader/core/models/reading/highlight.dart';
import 'package:night_reader/features/reader/features/bookmark/reader_bookmarks.dart';
import 'package:night_reader/features/reader/features/highlight/reader_highlights.dart';
import 'package:night_reader/features/reader/screen/reader_chapters_drawer.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';

/// 只攔住這次點擊要的暫存位置，讓下一次匯出能先完成。
class _HeldPath extends PathProviderPlatform {
  final previous = PathProviderPlatform.instance;
  final _path = Completer<String?>();
  int requests = 0;

  @override
  Future<String?> getTemporaryPath() {
    requests++;
    return _path.future;
  }

  void release() => _path.complete(previous.getTemporaryPath());
  void fail() => _path.completeError(const FileSystemException());
}

Future<_HeldPath> _holdExport(WidgetTester tester) async {
  final held = _HeldPath();
  PathProviderPlatform.instance = held;
  try {
    await tester.tap(find.byTooltip('匯出'));
    await tester.pump(const Duration(milliseconds: 160));
    expect(held.requests, 1);
    return held;
  } finally {
    PathProviderPlatform.instance = held.previous;
  }
}

Future<void> _openMarks(WidgetTester tester, String tab) async {
  await showReaderMenu(tester);
  await tester.tap(find.text('目錄'));
  await rest(tester);
  await tester.tap(find.text(tab));
  await rest(tester);
}

/// 實際刪除及查詢照常完成，只把結果晚一點交回閱讀器。
class _ChangingBookmarks extends BookmarkDao {
  _ChangingBookmarks(super.db);
  Completer<void>? hold;
  bool rejectDelete = false;
  bool rejectRead = false;

  @override
  Stream<List<Bookmark>> watchByBook(String bookName, String bookAuthor) =>
      super.watchByBook(bookName, bookAuthor).asyncMap((items) async {
        if (rejectRead) throw const FileSystemException();
        if (hold case final gate?) await gate.future;
        return items;
      });

  @override
  Future<void> deleteByIds(Iterable<int> ids) async {
    if (rejectDelete) throw const FileSystemException();
    await super.deleteByIds(ids);
  }
}

class _ChangingHighlights extends HighlightDao {
  _ChangingHighlights(super.db);
  Completer<void>? hold;
  bool rejectDelete = false;
  bool rejectRead = false;

  @override
  Stream<List<Highlight>> watchByBook(String bookName, String bookAuthor) =>
      super.watchByBook(bookName, bookAuthor).asyncMap((items) async {
        if (rejectRead) throw const FileSystemException();
        if (hold case final gate?) await gate.future;
        return items;
      });

  @override
  Future<void> deleteByIds(Iterable<int> ids) async {
    if (rejectDelete) throw const FileSystemException();
    await super.deleteByIds(ids);
  }
}

void main() {
  late _ChangingBookmarks changedBookmarks;
  late _ChangingHighlights changedHighlights;
  final shares = <({File file, String title, String text})>[];
  final highlightText =
      '# 夜雨聽書\n\n沈知秋\n\n## ${kChapterTitles[1]}\n\n'
      '> 這本書的標註\n\n這本書的備忘\n';
  final both = '$highlightText\n## ${kChapterTitles[2]}\n\n> 這本書的書籤\n';

  /// 匯出真的會寫檔：機器忙時照固定時間推進等不到，還沒分享就多等幾輪。
  Future<void> untilShared(WidgetTester tester) async {
    await rest(tester);
    for (var round = 0; shares.isEmpty && round < 100; round++) {
      await settleRound(tester, round);
    }
  }

  void testExport(
    String name,
    WidgetTesterCallback run, {
    String tab = '書籤',
    bool failRead = false,
  }) {
    testWidgets(name, (tester) async {
      setUpPhone(tester);
      await tester.runAsync(() async {
        await setUpApp();
        await seedLibrary();
        changedBookmarks = _ChangingBookmarks(getIt<AppDatabase>());
        changedHighlights = _ChangingHighlights(getIt<AppDatabase>());
        await getIt.unregister<BookmarkDao>();
        await getIt.unregister<HighlightDao>();
        getIt.registerSingleton<BookmarkDao>(changedBookmarks);
        getIt.registerSingleton<HighlightDao>(changedHighlights);
        await getIt<BookmarkDao>().upsertAll([
          Bookmark(
            id: 100,
            bookName: '夜雨聽書',
            bookAuthor: '沈知秋',
            chapterIndex: 2,
            chapterTitle: kChapterTitles[2],
            excerpt: '這本書的書籤',
          ),
          Bookmark(
            id: 200,
            bookName: '孤帆',
            bookAuthor: '作者',
            excerpt: '另一本書的書籤',
          ),
        ]);
        await getIt<HighlightDao>().upsertAll([
          Highlight(
            id: 300,
            bookName: '夜雨聽書',
            bookAuthor: '沈知秋',
            chapterIndex: 1,
            chapterTitle: kChapterTitles[1],
            quote: '這本書的標註',
            note: '這本書的備忘',
          ),
        ]);
        if (failRead) {
          if (tab == '書籤') {
            await changedHighlights.deleteByIds([300]);
            changedBookmarks.rejectRead = true;
          } else {
            await changedBookmarks.deleteByIds([100]);
            changedHighlights.rejectRead = true;
          }
        }
      });
      shares.clear();
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(
            const MethodChannel('dev.fluttercommunity.plus/share'),
            (call) async {
              final args = call.arguments as Map;
              final file = File((args['paths'] as List).single as String);
              shares.add((
                file: file,
                title: args['text'] as String,
                text: file.readAsStringSync(),
              ));
              return 'dev.fluttercommunity.plus/share/unavailable';
            },
          );
      await pumpApp(tester);
      try {
        await openReader(tester);
        await rest(tester);
        await _openMarks(tester, tab);
        await run(tester);
      } finally {
        await tearDownApp(tester);
      }
    });
  }

  for (final tab in ['書籤', '標註']) {
    testExport(
      '只有$tab，第一次讀取失敗時原頁可重試，恢復後能匯出',
      (tester) async {
        expect(find.text('沒有$tab'), findsNothing);
        expect(find.text('讀取$tab失敗'), findsOneWidget);
        expect(find.byTooltip('匯出'), findsNothing);
        await tester.tap(find.text('重試'));
        await rest(tester);
        expect(find.text('讀取$tab失敗'), findsOneWidget);
        changedHighlights.rejectRead = changedBookmarks.rejectRead = false;
        await tester.tap(find.text('重試'));
        await rest(tester);
        expect(find.text('這本書的$tab'), findsOneWidget);
        await tester.tap(find.byTooltip('匯出'));
        await untilShared(tester);
        expect(shares.single.text, contains('這本書的$tab'));
      },
      tab: tab,
      failRead: true,
    );
  }

  testExport('書籤與標註共用一次匯出，連按或另一本書更新不重送也不漏送', (tester) async {
    final first = await _holdExport(tester);
    await tester.tap(find.byTooltip('匯出'));
    await tester.runAsync(() => getIt<BookmarkDao>().deleteByIds([200]));
    await tester.tap(find.text('標註'));
    await rest(tester);
    await tester.tap(find.byTooltip('匯出'));
    await rest(tester);
    expect(shares, isEmpty);
    first.release();
    await untilShared(tester);
    expect(shares.single.title, '夜雨聽書 書籤與標註');
    expect(shares.single.file.uri.pathSegments.last, '夜雨聽書_書籤與標註.md');
    expect(shares.single.text, both);
  });

  testExport('已刪除標註但清單晚到，按一次等最新清單，不交出備忘', (tester) async {
    final gate = changedHighlights.hold = Completer<void>();
    await tester.drag(find.text('這本書的標註'), const Offset(-400, 0));
    await rest(tester);
    expect(find.text('已刪除標註'), findsOneWidget);
    expect(await tester.runAsync(changedHighlights.getAll), isEmpty);
    await tester.tap(find.byTooltip('匯出'));
    await rest(tester);
    expect(shares, isEmpty);
    gate.complete();
    await untilShared(tester);
    expect(shares.single.text, contains('這本書的書籤'));
    expect(shares.single.text, isNot(contains('標註')));
    expect(shares.single.text, isNot(contains('備忘')));
  }, tab: '標註');

  testExport('舊檔準備好時，已經刪除的書籤還沒從畫面消失，重按只分享一次新檔', (tester) async {
    final first = await _holdExport(tester);
    final gate = changedBookmarks.hold = Completer<void>();
    await tester.drag(find.text('這本書的書籤'), const Offset(-400, 0));
    await rest(tester);
    expect(find.text('已刪除書籤'), findsOneWidget);
    first.release();
    await rest(tester);
    expect(shares, isEmpty);
    await tester.tap(find.byTooltip('匯出'));
    await rest(tester);
    expect(shares, isEmpty);
    gate.complete();
    await untilShared(tester);
    expect(shares.single.text, highlightText);
  });

  testExport('其他地方刪了標註，交出前等清單回來，撤掉含舊備忘的檔案', (tester) async {
    final first = await _holdExport(tester);
    final gate = changedHighlights.hold = Completer<void>();
    await tester.runAsync(() => changedHighlights.deleteByIds([300]));
    await rest(tester);
    first.release();
    await rest(tester);
    expect(shares, isEmpty);
    gate.complete();
    await rest(tester);
    expect(shares, isEmpty);
    await tester.tap(find.byTooltip('匯出'));
    await untilShared(tester);
    expect(shares.single.text, isNot(contains('備忘')));
  });

  for (final tab in ['書籤', '標註']) {
    testExport('刪除$tab失敗如實提示，原來的內容仍可匯出', (tester) async {
      changedBookmarks.rejectDelete = true;
      changedHighlights.rejectDelete = true;
      await tester.drag(find.text('這本書的$tab'), const Offset(-400, 0));
      await rest(tester);
      expect(find.text('已刪除$tab'), findsNothing);
      expect(find.textContaining('刪除$tab失敗'), findsOneWidget);
      await tester.tap(find.byTooltip('匯出'));
      await untilShared(tester);
      expect(shares.single.text, both);
    }, tab: tab);
  }

  testExport('準備匯出時滑掉書籤，重按只分享標註和備忘，舊檔晚到也不能覆蓋', (tester) async {
    final first = await _holdExport(tester);
    await tester.drag(find.text('這本書的書籤'), const Offset(-400, 0));
    await rest(tester);
    expect(find.text('這本書的書籤'), findsNothing);
    final saved = await tester.runAsync(() => getIt<BookmarkDao>().getAll());
    expect(saved!.map((b) => b.id), [200]);
    await tester.tap(find.byTooltip('匯出'));
    await untilShared(tester);
    expect(shares.single.text, highlightText);
    first.release();
    await untilShared(tester);
    expect(shares.single.file.readAsStringSync(), highlightText);
  });

  testExport('改備忘後可立即重按，舊要求報錯不提示也不解除這次的防重複', (tester) async {
    final first = await _holdExport(tester);
    final drawer = tester.widget<ReaderChaptersDrawer>(
      find.byType(ReaderChaptersDrawer),
    );
    final highlights = drawer.highlights! as ReaderHighlights;
    await tester.runAsync(
      () => highlights.save(highlights.value.single.copyWith(note: '新備忘')),
    );
    await rest(tester);
    expect(find.textContaining('新備忘'), findsOneWidget);
    final second = await _holdExport(tester);
    first.fail();
    await rest(tester);
    expect(find.textContaining('匯出失敗'), findsNothing);
    await tester.tap(find.byTooltip('匯出'));
    await rest(tester);
    expect(shares, isEmpty);
    second.release();
    await untilShared(tester);
    expect(shares.single.text, both.replaceFirst('這本書的備忘', '新備忘'));
  }, tab: '標註');

  testExport('準備時加入書籤，沒重按也不分享舊清單', (tester) async {
    final first = await _holdExport(tester);
    final drawer = tester.widget<ReaderChaptersDrawer>(
      find.byType(ReaderChaptersDrawer),
    );
    final bookmarks = drawer.bookmarks! as ReaderBookmarks;
    await tester.runAsync(
      () => bookmarks.add(
        location: const ReaderLocation(chapterIndex: 0, charOffset: 0),
        chapterTitle: kChapterTitles.first,
        excerpt: '新書籤',
      ),
    );
    await rest(tester);
    expect(find.text('新書籤'), findsOneWidget);
    first.release();
    await rest(tester);
    expect(shares, isEmpty);
    await tester.tap(find.byTooltip('匯出'));
    await untilShared(tester);
    expect(
      shares.single.text,
      stringContainsInOrder(['> 新書籤', '> 這本書的標註', '> 這本書的書籤']),
    );
  });

  testExport('清空後只新增標註，留在書籤頁也能一次匯出新標註', (tester) async {
    final drawer = tester.widget<ReaderChaptersDrawer>(
      find.byType(ReaderChaptersDrawer),
    );
    final marks = drawer.bookmarks! as ReaderBookmarks;
    final highlights = drawer.highlights! as ReaderHighlights;
    final first = await _holdExport(tester);
    await tester.runAsync(() => highlights.remove(highlights.value.single));
    await rest(tester);
    await tester.runAsync(() => marks.remove(marks.value.single));
    await rest(tester);
    expect(find.byTooltip('匯出'), findsNothing);
    first.release();
    await rest(tester);
    expect(shares, isEmpty);
    await tester.runAsync(
      () => highlights.add(
        location: const ReaderLocation(chapterIndex: 1, charOffset: 0),
        chapterTitle: kChapterTitles[1],
        quote: '新標註',
      ),
    );
    await rest(tester);
    expect(highlights.value.single.quote, '新標註');
    expect(find.byTooltip('匯出'), findsOneWidget);
    await tester.tap(find.byTooltip('匯出'));
    await untilShared(tester);
    expect(
      shares.single.text,
      '# 夜雨聽書\n\n沈知秋\n\n## ${kChapterTitles[1]}\n\n> 新標註\n',
    );
    await tester.runAsync(() => highlights.remove(highlights.value.single));
    await rest(tester);
    expect(find.byTooltip('匯出'), findsNothing);
  });

  testExport('切到別頁又回來可立即重按，前次晚到不影響新匯出', (tester) async {
    final first = await _holdExport(tester);
    final navigator = Navigator.of(
      tester.element(find.byType(ReaderChaptersDrawer)),
    );
    unawaited(
      navigator.push(
        MaterialPageRoute<void>(builder: (_) => const Text('另一頁')),
      ),
    );
    await rest(tester);
    expect(find.text('另一頁'), findsOneWidget);
    navigator.pop();
    await rest(tester);
    final second = await _holdExport(tester);
    first.release();
    await rest(tester);
    expect(shares, isEmpty);
    second.release();
    await untilShared(tester);
    expect(shares.single.text, both);
  });

  testExport('收起目錄再打開，舊要求失效，匯出失敗可提示並重試', (tester) async {
    final first = await _holdExport(tester);
    await tester.binding.handlePopRoute();
    await rest(tester);
    expect(find.byTooltip('匯出'), findsNothing);
    await _openMarks(tester, '標註');
    first.release();
    await rest(tester);
    expect(shares, isEmpty);
    final next = await _holdExport(tester);
    next.fail();
    await rest(tester);
    expect(find.text('匯出失敗：讀寫檔案失敗'), findsOneWidget);
    await tester.tap(find.byTooltip('匯出'));
    await untilShared(tester);
    expect(shares.single.text, both);
  });

  testExport('書的身分或章名次序已換，舊匯出作廢，重按照新章序', (tester) async {
    final runtime = readerRuntimeOf(tester);
    final first = await _holdExport(tester);
    final url = runtime.book.bookUrl;
    runtime.book.bookUrl = 'https://other.test/book';
    first.release();
    await rest(tester);
    expect(shares, isEmpty);

    // 前一次要到讀寫檔案後才發現作廢。磁碟慢時它還沒收尾，這時換回原本的
    // 網址會讓它又算數、擋掉重按，所以用新的網址重按，最後才換回來。
    final second = await _holdExport(tester);
    runtime.chapterAt(1)!.title = kChapterTitles[2];
    runtime.chapterAt(2)!.title = kChapterTitles[1];
    second.release();
    await rest(tester);
    expect(shares, isEmpty);
    await tester.tap(find.byTooltip('匯出'));
    await untilShared(tester);
    expect(
      shares.single.text,
      stringContainsInOrder(['> 這本書的書籤', '> 這本書的標註', '這本書的備忘']),
    );
    runtime.book.bookUrl = url;
  });
}
