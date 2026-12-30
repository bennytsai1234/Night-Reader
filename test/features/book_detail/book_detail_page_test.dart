import 'dart:async';
import 'dart:ui' show Tristate;
import 'dart:io';

import 'package:drift/drift.dart'
    show QueryRow, ResultSetImplementation, Selectable, Variable;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/core/constant/book_type.dart';

import '../../support/alert_action.dart';

import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/engine/web_book/book_list_entry.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/shared/widgets/book/book_cover_widget.dart';
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';
import 'package:night_reader/features/book_detail/book_detail_provider.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/book_detail/widgets/book_cover_ambience.dart';
import 'package:night_reader/features/book_detail/widgets/book_info_header.dart';
import 'package:night_reader/features/book_detail/widgets/book_info_toc_bar.dart';
import 'package:night_reader/features/book_detail/widgets/book_read_capsule.dart';
import 'package:night_reader/features/book_detail/widgets/book_toc_chapter_row.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/later_row.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/action_tiles.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_reveal.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_text.dart';

import '../../support/skeleton_handoff.dart';
import '../../support/book_detail_fakes.dart';

import 'package:night_reader/shared/theme/app_tokens.dart';

/// 書籍資料要等 [gate] 打開才回來，用來停在載入中。
class _FakeBookDao extends Fake implements BookDao {
  _FakeBookDao(this.book);

  Book book;
  final Completer<void> gate = Completer<void>();

  @override
  Future<T> transaction<T>(
    Future<T> Function() action, {
    bool requireNew = false,
  }) => action();

  @override
  Future<Book?> getByUrl(String url) async {
    await gate.future;
    return book;
  }

  @override
  Future<void> upsert(Book book) async {}

  /// 加入書架的寫入停在這裡。
  final Completer<void> saving = Completer<void>();

  @override
  Future<void> saveJoinedShelf(Book book) => saving.future;

  /// 編輯資訊存不存得進去；false 是書已在別處移出書架。
  bool onShelf = true;

  @override
  Future<bool> upsertEditedBookInfo(
    Book previous,
    Book next, {
    BookRevision? opened,
  }) async => onShelf;

  @override
  Selectable<QueryRow> customSelect(
    String query, {
    List<Variable> variables = const [],
    Set<ResultSetImplementation> readsFrom = const {},
  }) => _NoRows();

  @override
  Future<bool> saveCover(Book book, {required BookRevision revision}) async =>
      true;
}

/// 這本書沒被移出、換掉過：版本表裡沒有它。
class _NoRows extends Fake implements Selectable<QueryRow> {
  @override
  Future<QueryRow?> getSingleOrNull() async => null;
}

class _FakeSourceDao extends Fake implements BookSourceDao {
  /// 換源停在這裡（進行中）。
  Completer<void>? hold;

  @override
  Future<BookSource?> getByUrl(String url) async => null;

  @override
  AppDatabase get attachedDatabase => _HeldDatabase(hold!);
}

/// 換源第一件事是讀兩本書的版本，停在 [hold]。
class _HeldDatabase extends Fake implements AppDatabase {
  _HeldDatabase(this.hold);

  final Completer<void> hold;

  @override
  BookDao get bookDao => _HeldBookDao(hold);
}

class _HeldBookDao extends Fake implements BookDao {
  _HeldBookDao(this.hold);

  final Completer<void> hold;

  @override
  Selectable<QueryRow> customSelect(
    String query, {
    List<Variable> variables = const [],
    Set<ResultSetImplementation> readsFrom = const {},
  }) => _HeldRows(hold);
}

class _HeldRows extends Fake implements Selectable<QueryRow> {
  _HeldRows(this.hold);

  final Completer<void> hold;

  Future<Never> _fail() async {
    await hold.future;
    throw SourceException('換不過去');
  }

  @override
  Future<QueryRow> getSingle() => _fail();

  @override
  Future<QueryRow?> getSingleOrNull() => _fail();
}

class _TocSettings extends ChangeNotifier implements SettingsProvider {
  @override
  List<String> get mineWords => const [];

  @override
  bool hideUnreadChapterTitles = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  const bookUrl = 'https://s.example/book/1';

  Book bookWith({String? coverUrl}) => Book(
    bookUrl: bookUrl,
    origin: 'https://s.example',
    name: '夜讀測試書',
    author: '某作者',
    coverUrl: coverUrl,
  )..isInBookshelf = true;

  late _FakeBookDao bookDao;
  late _FakeSourceDao sourceDao;

  // 這組的書都在書架上；除了專門測統一封面的那項，都看書源的封面。
  setUp(() => UnifiedCovers.enabled.value = false);
  tearDown(() => UnifiedCovers.enabled.value = UnifiedCovers.defaultEnabled);

  Future<void> pumpDetail(
    WidgetTester tester,
    Book book, {
    Widget? home,
    Book? stored,
    List<BookChapter>? chapters,
    Brightness brightness = Brightness.light,
  }) async {
    tester.view.physicalSize = const Size(1080, 2340);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    bookDao = _FakeBookDao(stored ?? book);
    replaceSingleton<BookDao>(bookDao);
    replaceSingleton<ChapterDao>(
      FixedChapterDao(
        chapters ??
            [
              for (var i = 0; i < 40; i++)
                BookChapter(
                  url: '$bookUrl/$i',
                  title: '第${i + 1}章',
                  bookUrl: bookUrl,
                  index: i,
                ),
            ],
      ),
    );
    sourceDao = _FakeSourceDao();
    replaceSingleton<BookSourceDao>(sourceDao);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, brightness),
        home: home ?? BookDetailPage(book: book),
      ),
    );
    await tester.pump();
  }

  BookReadCapsule capsule(WidgetTester tester) =>
      tester.widget<BookReadCapsule>(find.byType(BookReadCapsule));

  testWidgets(
    'while loading the header shows the book and the rest is a skeleton',
    (tester) async {
      await pumpDetail(tester, bookWith());

      // 書名與作者畫在大頁首裡。
      expect(
        find.descendant(
          of: find.byType(BookInfoHeader),
          matching: find.text('夜讀測試書'),
        ),
        // 沒有封面圖時的預設封面不放文字，書名只出現一次。
        findsOneWidget,
      );
      expect(find.text('某作者'), findsOneWidget);
      expect(find.byType(ActionTileSkeleton), findsNWidgets(3));
      expect(find.byType(CircularProgressIndicator), findsNothing);
      // 書架狀態還不確定，動作按鈕與閱讀鈕都還沒出現。
      expect(find.text('已在書架'), findsNothing);
      expect(capsule(tester).visible, isFalse);

      bookDao.gate.complete();
      await tester.pumpAndSettle();

      expect(find.byType(ActionTileSkeleton), findsNothing);
      expect(find.text('已在書架'), findsOneWidget);
      expect(find.text('目錄（共 40 章）'), findsOneWidget);
      expect(capsule(tester).visible, isTrue);
    },
  );

  group('the skeleton below the header turns into the content', () {
    const tocHeader = '目錄（共 40 章）';

    Book detailedBook() => bookWith()
      ..originName = '測試書源'
      ..latestChapterTitle = '第40章 夜深'
      ..intro = '夜讀測試書的簡介，' * 12
      ..totalChapterNum = 40;

    bool inSkeleton(Element element) {
      var found = false;
      element.visitAncestorElements((ancestor) {
        final widget = ancestor.widget;
        found =
            widget is SkeletonRevealLayer &&
            widget.side == SkeletonRevealSide.skeleton;
        return !found;
      });
      return found;
    }

    /// 骨架裡照 [text] 畫的長條（[SkeletonText]），或內容裡的那段字。
    Finder textIn(String text, {required bool skeleton}) =>
        find.byElementPredicate((element) {
          final widget = element.widget;
          final matches = skeleton
              ? widget is SkeletonText && widget.text == text
              : widget is Text && widget.data == text;
          return matches && inSkeleton(element) == skeleton;
        });

    /// 頁首以下那一段的骨架層（頁首的動作列另有自己的骨架）。
    SkeletonRevealLayer skeletonLayer(WidgetTester tester) =>
        tester.widget<SkeletonRevealLayer>(
          find
              .ancestor(
                of: textIn(tocHeader, skeleton: true),
                matching: find.byType(SkeletonRevealLayer),
              )
              .first,
        );

    /// 資料到了、內容在骨架底下排好的那一幀。
    Future<void> untilContentLaidOut(WidgetTester tester) async {
      bookDao.gate.complete();
      for (
        var frame = 0;
        frame < 100 && textIn(tocHeader, skeleton: false).evaluate().isEmpty;
        frame++
      ) {
        await tester.pump();
      }
      expect(textIn(tocHeader, skeleton: false), findsOneWidget);
      // 內容在骨架底下一幀建一段，目錄組標題之後還有目錄清單那一段，清單的列
      // 再分幾幀補完，最多三幀。
      await tester.pump();
      int count(Type type) =>
          find.byType(type, skipOffstage: false).evaluate().length;
      for (
        var frame = 0;
        frame < 3 && count(BookTocChapterRow) < count(LaterRow);
        frame++
      ) {
        await tester.pump();
      }
      expect(count(BookTocChapterRow), count(LaterRow));
    }

    testWidgets('the content is laid out under the skeleton before it shows', (
      tester,
    ) async {
      await pumpDetail(tester, detailedBook());
      final breathing = tester.state(find.byType(Skeleton).last);

      await untilContentLaidOut(tester);
      // 內容已經排好，骨架還整個蓋著；骨架沒有被重建，呼吸接著走。
      expect(textIn(tocHeader, skeleton: true), findsOneWidget);
      expect(skeletonLayer(tester).presence.value, 1);
      expect(tester.state(find.byType(Skeleton).last), same(breathing));

      // 下一幀才開始換場，照設定由左而右（預設）。
      await tester.pump();
      await tester.pump(AppMotion.skeletonReveal ~/ 2);
      expect(skeletonLayer(tester).sweep, isTrue);
      expect(skeletonLayer(tester).presence.value, inExclusiveRange(0, 1));

      await tester.pumpAndSettle();
      expect(find.byType(SkeletonShapes), findsNothing);
      expect(textIn(tocHeader, skeleton: false), findsOneWidget);
    });

    testWidgets('the small buttons beside the contents title keep their base', (
      tester,
    ) async {
      await pumpDetail(tester, detailedBook());
      // 目錄旁三顆小圓鈕：和真正的圓鈕同一個底、同一個圓，中間一塊圖示。
      final tocButtons = find.byWidgetPredicate(
        (widget) =>
            widget is SkeletonShapes &&
            widget.height == BookInfoTocBar.buttonSize,
        skipOffstage: false,
      );
      expect(tocButtons, findsNWidgets(3));
      final spots = [
        for (var i = 0; i < 3; i++) tester.getRect(tocButtons.at(i)),
      ];
      final tint = AppChrome.of(tester.element(tocButtons.first)).glassTint;
      for (final shapes in tester.widgetList<SkeletonShapes>(tocButtons)) {
        final [base, icon] = shapes.shapes(spots.first.size);
        expect(base.fill, tint);
        expect(base.rect, Offset.zero & spots.first.size);
        expect(icon.fill, isNull);
        expect(icon.rect.center, base.rect.center);
      }

      bookDao.gate.complete();
      await tester.pumpAndSettle();

      final buttons = find.descendant(
        of: find.byType(BookInfoTocBar, skipOffstage: false),
        matching: find.byType(GlassIconButton, skipOffstage: false),
        skipOffstage: false,
      );
      expect(buttons, findsNWidgets(3));
      for (var i = 0; i < 3; i++) {
        final button = tester.getRect(buttons.at(i));
        expect(button.size, spots[i].size);
        expect(button.left, closeTo(spots[i].left, 0.01));
      }
    });

    testWidgets('when the data differs the skeleton keeps its shape until '
        'the content shows', (tester) async {
      // 手上的書只有一句簡介；資料庫裡的那本簡介長得多。
      final entry = bookWith()
        ..intro = '短簡介。'
        ..totalChapterNum = 40;
      await pumpDetail(tester, entry, stored: detailedBook());
      double skeletonTop() =>
          tester.getRect(textIn(tocHeader, skeleton: true)).top;
      final before = skeletonTop();

      bookDao.gate.complete();
      // 資料到了、內容在底下排好、換場播完前，骨架一直是原本的樣子。
      for (var frame = 0; frame < 100; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        if (textIn(tocHeader, skeleton: true).evaluate().isEmpty) break;
        expect(skeletonTop(), before, reason: '第 $frame 格骨架變了形');
      }
      await tester.pumpAndSettle();
      expect(textIn(tocHeader, skeleton: true), findsNothing);
      expect(textIn(tocHeader, skeleton: false), findsOneWidget);
    });

    testWidgets('with animations disabled the content replaces it at once', (
      tester,
    ) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      await pumpDetail(tester, detailedBook());
      await untilContentLaidOut(tester);
      await tester.pump();
      await tester.pump();
      expect(textIn(tocHeader, skeleton: true), findsNothing);
      expect(textIn(tocHeader, skeleton: false), findsOneWidget);
      await tester.pumpAndSettle();
    });
  });

  group('the skeleton only draws what the stored book tells', () {
    /// 骨架從頭到尾只有一種樣子（資料到了不變形），畫出來的每一條都和
    /// 換上來的內容對得上（細節檢查同一套量法）；沒畫的地方（章名、書源
    /// 狀態）留白，不算。傳回頁首以下那一段骨架畫了幾條。
    Future<int> expectHeldSkeleton(WidgetTester tester) async {
      final watch = await watchSkeletonHandoffs(
        tester,
        () async => bookDao.gate.complete(),
      );
      final slots = watch.toJson();
      // 頁首的動作列與頁首以下那一段（清單式的換場）兩處都量得到。
      expect(slots, hasLength(2));
      var bodyBars = 0;
      for (final slot in slots) {
        expect(slot['stuck'], isNull, reason: '${slot['place']}');
        final snapshots = slot['snapshots']! as List;
        expect(snapshots, hasLength(1), reason: '${slot['place']} 變了形');
        // 頁首以下那一段在動作列下面。
        final area = slot['area']! as List;
        if ((area[1] as num) > 300) {
          bodyBars = ((snapshots.single as Map)['bars'] as List).length;
        }
        final problems = [
          for (final problem in (snapshots.single as Map)['problems'] as List)
            if ((problem as Map)['kind'] != 'missing') problem,
        ];
        expect(problems, isEmpty, reason: '${slot['place']}');
      }
      return bodyBars;
    }

    BookChapter chapter(int i, String title, {bool volume = false}) =>
        BookChapter(
          url: '$bookUrl/$i',
          title: title,
          bookUrl: bookUrl,
          index: i,
          isVolume: volume,
          isVip: i == 4,
        );

    for (final brightness in Brightness.values) {
      testWidgets('volumes, the current chapter and a paid one '
          '(${brightness.name})', (tester) async {
        final book = bookWith()
          ..originName = '測試書源'
          ..intro = '短簡介。'
          ..chapterIndex = 3
          ..totalChapterNum = 30;
        await pumpDetail(
          tester,
          book,
          brightness: brightness,
          chapters: [
            chapter(0, '第一卷 雨夜', volume: true),
            for (var i = 1; i < 12; i++) chapter(i, '第$i章 ${'書頁' * (i % 4)}'),
            chapter(12, '第二卷 晴天', volume: true),
            for (var i = 13; i < 30; i++) chapter(i, '第$i章 聽雨'),
          ],
        );
        expect(await expectHeldSkeleton(tester), greaterThan(0));
      });

      testWidgets('a book not on the shelf draws nothing below the header '
          '(${brightness.name})', (tester) async {
        // 不在書架上：詳情要向書源抓，手上的簡介不可靠。
        final entry = bookWith()
          ..intro = '搜尋結果帶的簡介，' * 6
          ..isInBookshelf = false;
        final stored = bookWith()
          ..intro = ''
          ..latestChapterTitle = '第40章 夜深'
          ..isInBookshelf = false;
        await pumpDetail(tester, entry, stored: stored, brightness: brightness);
        expect(await expectHeldSkeleton(tester), 0);
      });
    }

    testWidgets('a book from a search result draws nothing below the header', (
      tester,
    ) async {
      final result = SearchBook(
        bookUrl: bookUrl,
        origin: 'https://s.example',
        name: '夜讀測試書',
        author: '某作者',
        intro: '搜尋結果帶的簡介，' * 6,
        latestChapterTitle: '第40章 夜深',
      );
      await pumpDetail(
        tester,
        bookWith()..isInBookshelf = false,
        stored: bookWith()
          ..originName = '測試書源'
          ..intro = '書源給的簡介，' * 12
          ..totalChapterNum = 40
          ..isInBookshelf = false,
        home: BookDetailPage(
          searchBook: AggregatedSearchBook(book: result, sources: const []),
        ),
      );
      // 頁首以下那一段：骨架沒有任何一條，資料到了直接換成內容。
      expect(await expectHeldSkeleton(tester), 0);
      expect(find.text('目錄（共 40 章）'), findsOneWidget);
    });
  });

  testWidgets('預覽共用網址的另一本書，短書名和封面仍在正中，不能讀寫原書', (tester) async {
    final result = BookListEntry.restored(
      SearchBook(
        bookUrl: bookUrl,
        origin: 'https://s.example',
        name: '夜',
        author: '乙',
      ),
      missingLink: true,
    );
    await pumpDetail(
      tester,
      bookWith(),
      home: BookDetailPage(
        searchBook: AggregatedSearchBook(book: result, sources: const []),
      ),
    );
    bookDao.gate.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('獨立連結'), findsOneWidget);
    expect(capsule(tester).visible, isFalse);
    expect(find.text('加入書架'), findsNothing);
    final center =
        tester.view.physicalSize.width / tester.view.devicePixelRatio / 2;
    final header = find.byType(BookInfoHeader);
    for (final item in [
      find.byType(BookCoverWidget),
      find.text('夜'),
      find.text('乙'),
    ]) {
      expect(
        tester.getCenter(find.descendant(of: header, matching: item)).dx,
        closeTo(center, 0.5),
      );
    }
  });

  testWidgets('占用同一網址的書在書架上，從預覽打開它，返回不再經過預覽', (tester) async {
    final result = BookListEntry.restored(
      SearchBook(
        bookUrl: bookUrl,
        origin: 'https://s.example',
        name: '夜',
        author: '乙',
      ),
      missingLink: true,
    );
    await pumpDetail(
      tester,
      bookWith()..isInBookshelf = true,
      home: BookDetailPage(
        searchBook: AggregatedSearchBook(book: result, sources: const []),
      ),
    );
    bookDao.gate.complete();
    await tester.pumpAndSettle();
    expect(find.textContaining('無法確認是不是書架上的'), findsOneWidget);

    await tester.tap(find.text('打開'));
    await tester.pumpAndSettle();

    expect(find.textContaining('獨立連結'), findsNothing);
    expect(capsule(tester).visible, isTrue);
    expect(find.byType(BookDetailPage, skipOffstage: false), findsOneWidget);
  });

  testWidgets('從最新章退回早一章再回到詳情，頁首和目錄都跟著進度遮住章名', (tester) async {
    final book = bookWith()
      ..totalChapterNum = 40
      ..durChapterTime = 1
      ..chapterIndex = 39
      ..durChapterTitle = '第40章'
      ..latestChapterTitle = '第40章';
    await pumpDetail(
      tester,
      book,
      home: ChangeNotifierProvider<SettingsProvider>(
        create: (_) => _TocSettings(),
        child: BookDetailPage(book: book),
      ),
    );
    bookDao.gate.complete();
    await tester.pumpAndSettle();
    final detail = tester
        .element(find.byType(BookReadCapsule))
        .read<BookDetailProvider>();
    expect(find.text('最新章節'), findsOneWidget);
    expect(detail.tocTitleAt(39), '第40章');
    bookDao.book = book.copyWith(chapterIndex: 38, durChapterTitle: '第39章');
    await detail.reloadAfterReading();
    await tester.pumpAndSettle();
    expect(detail.tocTitleAt(39), '第 40 章');
    expect(find.text('最新章節'), findsNothing);
    expect(find.text('第40章'), findsNothing);
    bookDao.book = book;
    await detail.reloadAfterReading();
    await tester.pumpAndSettle();
    expect(find.text('最新章節'), findsOneWidget);
    expect(detail.tocTitleAt(39), '第40章');
  });

  testWidgets('reading is a floating capsule the chapter list ends above', (
    tester,
  ) async {
    await pumpDetail(tester, bookWith());
    bookDao.gate.complete();
    await tester.pumpAndSettle();

    // 「開始閱讀」只在底部膠囊，資訊區裡沒有第二顆。
    expect(find.text('開始閱讀'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(BookReadCapsule),
        matching: find.text('開始閱讀'),
      ),
      findsOneWidget,
    );

    await tester.fling(
      find.byType(CustomScrollView),
      const Offset(0, -20000),
      5000,
    );
    await tester.pumpAndSettle();

    final capsuleTop = tester
        .getRect(
          find.descendant(
            of: find.byType(BookReadCapsule),
            matching: find.byType(GlassSurface),
          ),
        )
        .top;
    expect(capsule(tester).visible, isTrue);
    expect(tester.getRect(find.text('第40章')).bottom, lessThan(capsuleTop));
  });

  testWidgets('opened from the reader, a chapter returns its URL', (
    tester,
  ) async {
    final result = Completer<String?>();
    final book = bookWith();
    await pumpDetail(
      tester,
      book,
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => result.complete(
            Navigator.of(context).push<String>(
              MaterialPageRoute(
                builder: (_) => BookDetailPage(book: book, fromReader: true),
              ),
            ),
          ),
          child: const Text('閱讀器'),
        ),
      ),
    );
    bookDao.gate.complete();
    await tester.tap(find.text('閱讀器'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('第3章'));
    await tester.pumpAndSettle();

    // 回傳網址而不是序號：詳情的目錄可能比閱讀器手上的新。
    expect(await result.future, '$bookUrl/2');
  });

  testWidgets('the cover ambience fades out before the title', (tester) async {
    await pumpDetail(tester, bookWith(coverUrl: 'file:///no/such/cover.jpg'));

    final ambience = tester.getRect(find.byType(BookCoverAmbience));
    final title = tester.getRect(
      find.descendant(
        of: find.byType(BookInfoHeader),
        matching: find.text('夜讀測試書'),
      ),
    );
    expect(ambience.top, 0);
    expect(ambience.bottom, lessThanOrEqualTo(title.top));
    // 頁頂的玻璃頁首是透明的，氛圍鋪到它後面。
    final header = tester.widget<GlassNavHeader>(find.byType(GlassNavHeader));
    expect(header.backgroundColor!.a, 0);

    bookDao.gate.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('without a cover the ambience comes from the default cover', (
    tester,
  ) async {
    await pumpDetail(tester, bookWith());

    expect(
      find.descendant(
        of: find.byType(BookCoverAmbience),
        matching: find.byType(DefaultBookCover),
      ),
      findsOneWidget,
    );
    final header = tester.widget<GlassNavHeader>(find.byType(GlassNavHeader));
    expect(header.backgroundColor!.a, 0);

    bookDao.gate.complete();
    await tester.pumpAndSettle();
  });

  testWidgets(
    'a cover only held in memory has no ambience and a full-strength header fade',
    (tester) async {
      await pumpDetail(tester, bookWith(coverUrl: 'memory://cover'));

      expect(find.byType(BookCoverAmbience), findsNothing);
      final header = tester.widget<GlassNavHeader>(find.byType(GlassNavHeader));
      expect(header.backgroundColor!.a, 1);

      bookDao.gate.complete();
      await tester.pumpAndSettle();
    },
  );

  testWidgets('unified covers draw the default cover for shelf books only', (
    tester,
  ) async {
    UnifiedCovers.enabled.value = true;
    const cover = 'file:///no/such/cover.jpg';

    String? headerCover() => tester
        .widget<BookCoverWidget>(
          find.descendant(
            of: find.byType(BookInfoHeader),
            matching: find.byType(BookCoverWidget),
          ),
        )
        .coverUrl;

    await pumpDetail(tester, bookWith(coverUrl: cover));
    expect(headerCover(), isNull);
    expect(
      find.descendant(
        of: find.byType(BookCoverAmbience),
        matching: find.byType(DefaultBookCover),
      ),
      findsOneWidget,
    );
    bookDao.gate.complete();
    await tester.pumpAndSettle();

    // 換一本不在書架上的書：先拆掉上一頁，免得沿用它的 provider。
    await tester.pumpWidget(const SizedBox());
    await pumpDetail(tester, bookWith(coverUrl: cover)..isInBookshelf = false);
    expect(headerCover(), cover);
    bookDao.gate.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('加入書架還在處理時按鈕灰掉，做完才能再按', (tester) async {
    final book = bookWith()..isInBookshelf = false;
    await pumpDetail(tester, book);
    bookDao.gate.complete();
    await tester.pumpAndSettle();
    VoidCallback? toggle() => tester
        .widget<BookInfoHeader>(find.byType(BookInfoHeader))
        .onToggleBookshelf;
    expect(toggle(), isNotNull);

    await tester.tap(find.text('加入書架'));
    await tester.pumpAndSettle();
    expect(toggle(), isNull);

    bookDao.saving.completeError(StateError('寫不進去'));
    await tester.pumpAndSettle();
    expect(find.text('加入書架'), findsOneWidget);
    expect(toggle(), isNotNull);
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
  });

  testWidgets('換源還在進行時「換源」與「檢查更新」灰掉，做完才能再按', (tester) async {
    await pumpDetail(tester, bookWith());
    bookDao.gate.complete();
    await tester.pumpAndSettle();
    BookInfoHeader header() =>
        tester.widget<BookInfoHeader>(find.byType(BookInfoHeader));
    Future<bool> checkUpdateEnabled() async {
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      final state = tester
          .getSemantics(find.text('檢查更新').last)
          .flagsCollection
          .isEnabled;
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      return state != Tristate.isFalse;
    }

    expect(header().onChangeSource, isNotNull);
    expect(await checkUpdateEnabled(), isTrue);

    sourceDao.hold = Completer<void>();
    unawaited(
      header().provider.changeSource(
        SearchBook(
          bookUrl: 'https://new.example/book',
          origin: 'https://new.example',
          name: '夜讀測試書',
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(header().onChangeSource, isNull);
    expect(await checkUpdateEnabled(), isFalse);

    sourceDao.hold!.complete();
    await tester.pumpAndSettle();
    expect(header().onChangeSource, isNotNull);
    expect(await checkUpdateEnabled(), isTrue);
  });

  testWidgets('清除已下載還在進行時那一項灰掉', (tester) async {
    await pumpDetail(tester, bookWith()..type = BookType.audio);
    bookDao.gate.complete();
    await tester.pumpAndSettle();
    final provider = tester
        .widget<BookInfoHeader>(find.byType(BookInfoHeader))
        .provider;
    final root = await tester.runAsync(
      () => Directory.systemTemp.createTemp('book_detail_page'),
    );
    AppStoragePaths.useRoots((
      documents: root!.path,
      support: root.path,
      temporary: root.path,
    ));
    addTearDown(() => root.delete(recursive: true));

    // 刪檔要真的讀寫，在這裡一直停在進行中。
    final clearing = provider.clearStoredContent();
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pumpAndSettle();
    expect(
      tester.getSemantics(find.text('清除已下載的音訊')).flagsCollection.isEnabled,
      Tristate.isFalse,
    );
    final again = await provider.clearStoredContent();
    expect(again.message, '正在清除，請稍候');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    for (
      var i = 0;
      i < 100 && provider.isRunning(BookDetailAction.clearContent);
      i++
    ) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 10)),
      );
      await tester.pump();
    }
    expect((await clearing).message, isNotEmpty);
    await tester.pumpAndSettle();
  });

  testWidgets('編輯資訊沒有自訂標籤欄', (tester) async {
    await pumpDetail(tester, bookWith());
    bookDao.gate.complete();
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('編輯資訊'));
    await tester.pumpAndSettle();

    expect(find.text('編輯書籍資訊'), findsOneWidget);
    expect(find.text('自訂標籤'), findsNothing);
    expect(find.text('分類'), findsOneWidget);
  });

  testWidgets('編輯資訊：書名清空時「儲存」灰著，填回去就能按', (tester) async {
    await pumpDetail(tester, bookWith());
    bookDao.gate.complete();
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('編輯資訊'));
    await tester.pumpAndSettle();

    VoidCallback? savePressed() => tester
        .widget<GlassTextButton>(find.widgetWithText(GlassTextButton, '儲存'))
        .onPressed;
    expect(savePressed(), isNotNull);

    final nameField = find.byType(TextField).first;
    await tester.enterText(nameField, '');
    await tester.pump();
    expect(savePressed(), isNull);

    // 只有空白也算沒填。
    await tester.enterText(nameField, '  ');
    await tester.pump();
    expect(savePressed(), isNull);

    await tester.enterText(nameField, '新書名');
    await tester.pump();
    expect(savePressed(), isNotNull);
  });

  testWidgets('指定下載範圍：有一格空著時「加入佇列」灰著，範圍不對才寫紅字', (tester) async {
    await pumpDetail(tester, bookWith()..type = BookType.audio);
    bookDao.gate.complete();
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.more_horiz_rounded));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下載音訊'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('指定範圍'));
    await tester.pumpAndSettle();
    expect(alertActionEnabled(tester, '加入佇列'), isTrue);

    final last = find.byType(TextField).last;
    await tester.enterText(last, '');
    await tester.pump();
    expect(alertActionEnabled(tester, '加入佇列'), isFalse);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('指定下載範圍'), findsOneWidget);
    expect(find.text('請輸入有效的集數範圍'), findsNothing);

    await tester.enterText(last, '0');
    await tester.pump();
    await tester.tap(find.text('加入佇列'));
    await tester.pumpAndSettle();
    expect(find.text('請輸入有效的集數範圍'), findsOneWidget);
  });

  group('編輯書籍資訊離開', () {
    Future<void> openSheet(WidgetTester tester) async {
      await tester.tap(find.byIcon(Icons.more_horiz_rounded));
      await tester.pumpAndSettle();
      await tester.tap(find.text('編輯資訊'));
      await tester.pumpAndSettle();
      expect(find.text('編輯書籍資訊'), findsOneWidget);
    }

    Future<void> openEdit(WidgetTester tester) async {
      await pumpDetail(tester, bookWith());
      bookDao.gate.complete();
      await tester.pumpAndSettle();
      await openSheet(tester);
    }

    Future<void> rename(WidgetTester tester) async {
      await tester.enterText(find.widgetWithText(TextField, '夜讀測試書'), '改過的書名');
      await tester.pump();
    }

    testWidgets('沒改任何欄位：返回、點外面、往下拉都直接收起', (tester) async {
      await openEdit(tester);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('編輯書籍資訊'), findsNothing);

      await openSheet(tester);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(find.text('編輯書籍資訊'), findsNothing);
      expect(find.text('放棄這次的修改？'), findsNothing);
    });

    testWidgets('改過：返回、叉叉、點外面、往下拉都先問「放棄這次的修改？」', (tester) async {
      await openEdit(tester);
      await rename(tester);

      Future<void> expectAsked(Future<void> Function() leave) async {
        await leave();
        await tester.pumpAndSettle();
        expect(find.text('放棄這次的修改？'), findsOneWidget);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(find.text('編輯書籍資訊'), findsOneWidget);
        expect(find.text('改過的書名'), findsOneWidget, reason: '取消後改的字還在');
      }

      await expectAsked(() => tester.binding.handlePopRoute());
      await expectAsked(() => tester.tap(find.byTooltip('關閉')));
      await expectAsked(() => tester.tapAt(const Offset(10, 10)));
      await expectAsked(
        () => tester.fling(find.text('編輯書籍資訊'), const Offset(0, 600), 2000),
      );

      // 問的框是按返回跳出來的：再按一次返回就放棄。
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('放棄這次的修改？'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('編輯書籍資訊'), findsNothing);
    });

    testWidgets('書已在別台移出書架：底部提示說明，面板與打的字都還在', (tester) async {
      await openEdit(tester);
      await rename(tester);
      bookDao.onShelf = false;

      await tester.tap(find.text('儲存'));
      await tester.pumpAndSettle();

      // 底下的頁面也排了一份，看得到、點得到的是面板上那一份。
      expect(find.text('這本書已移出書架').hitTestable(), findsOneWidget);
      expect(find.text('編輯書籍資訊'), findsOneWidget);
      expect(find.widgetWithText(TextField, '改過的書名'), findsOneWidget);
      expect(find.text('儲存'), findsOneWidget, reason: '還能再按');
      await tester.pump(AppNotice.duration);
      await tester.pumpAndSettle();
    });

    testWidgets('改了又改回原樣：不問', (tester) async {
      await openEdit(tester);
      await rename(tester);
      await tester.enterText(find.widgetWithText(TextField, '改過的書名'), '夜讀測試書');
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text('放棄這次的修改？'), findsNothing);
      expect(find.text('編輯書籍資訊'), findsNothing);
    });
  });
}
