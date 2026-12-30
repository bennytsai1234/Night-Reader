import 'dart:async';
import 'dart:io';

import 'package:drift/isolate.dart';
import 'package:drift/native.dart';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_switch/source_switch_service.dart';
import 'package:night_reader/features/book_detail/widgets/book_detail_change_source_item.dart';
import 'package:night_reader/features/book_detail/widgets/change_source_sheet.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';

import '../../support/opener.dart';

/// 換源清單一打開就搜尋；這裡不給結果，讀書源一直等著，清單留在搜尋中。
class _PendingSourceDao extends Fake implements BookSourceDao {
  @override
  Future<List<BookSource>> getEnabledPart() =>
      Completer<List<BookSource>>().future;

  @override
  Future<List<BookSource>> readEnabled({
    required bool Function(BookSource source) wanted,
    bool Function()? stopped,
  }) => Completer<List<BookSource>>().future;
}

class _FakeSearchBookDao extends Fake implements SearchBookDao {}

void main() {
  final book = Book(
    bookUrl: 'https://old.example/book',
    origin: 'https://old.example',
    name: '夜雨聽書',
    author: '沈知秋',
  );
  final candidate = SearchBook(
    bookUrl: 'https://new.example/book',
    name: '夜雨聽書',
    author: '沈知秋',
    origin: 'https://new.example',
    originName: '新書源',
  );
  final prepared = PreparedSourceSwitch(
    searchBook: candidate,
    source: BookSource(
      bookSourceUrl: 'https://new.example',
      bookSourceName: '新書源',
    ),
    migratedBook: Book(
      bookUrl: candidate.bookUrl,
      origin: candidate.origin,
      name: candidate.name,
      author: candidate.author ?? '',
    ),
    chapters: [BookChapter(title: '第一章', bookUrl: candidate.bookUrl)],
    targetChapterIndex: 0,
    validatedContent: '這一章的正文。' * 20,
  );

  setUp(() {
    GetIt.instance
      ..registerSingleton<BookSourceDao>(_PendingSourceDao())
      ..registerSingleton<SearchBookDao>(_FakeSearchBookDao());
  });
  tearDown(() => GetIt.instance.reset());

  /// 打開換源清單，回傳清單關掉（與換完）後交回的結果。
  Future<Future<PreparedSourceSwitch?>> open(
    WidgetTester tester,
    SwitchToSource switchTo,
  ) async {
    late Future<PreparedSourceSwitch?> shown;
    await pumpOpener(
      tester,
      (context) => shown = ChangeSourceSheet.showForSwitch(
        context: context,
        book: book,
        switchTo: switchTo,
      ),
      label: '換源',
      theme: buildAppTheme(AppStyle.paper, Brightness.light),
    );
    await tester.tap(find.text('換源'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(ChangeSourceSheet), findsOneWidget);
    return shown;
  }

  /// 點了清單裡的 [candidate]（面板的選源回呼）。
  Future<ChangeSourceOutcome> select(WidgetTester tester) {
    final sheet = tester.widget<ChangeSourceSheet>(
      find.byType(ChangeSourceSheet),
    );
    return sheet.onSelectSource!(candidate, null);
  }

  /// 返回鍵關掉清單。
  Future<void> dismiss(WidgetTester tester) async {
    tester.state<NavigatorState>(find.byType(Navigator)).pop();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(ChangeSourceSheet), findsNothing);
  }

  testWidgets('字級放大時換源列可拖看完整章數，拖曳不會切換書源', (tester) async {
    var switched = false;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: MediaQuery(
            data: const MediaQueryData(textScaler: TextScaler.linear(2)),
            child: SizedBox(
              width: 316,
              child: BookDetailChangeSourceItem(
                searchBook: candidate,
                chapterCount: 123456,
                onTap: () => switched = true,
              ),
            ),
          ),
        ),
      ),
    );
    final count = find.byWidgetPredicate(
      (w) => w is DragOverflowText && w.child.data == '共 123456 章',
    );
    final scroll = tester.state<ScrollableState>(
      find.descendant(of: count, matching: find.byType(Scrollable)),
    );
    await tester.drag(count, const Offset(-180, 0));
    await tester.pumpAndSettle();
    expect(scroll.position.pixels, greaterThan(0));
    expect(switched, isFalse);
    expect(tester.takeException(), isNull);
  });

  testWidgets('換源途中關掉清單，換完照樣交回換好的書源', (tester) async {
    final switching = Completer<PreparedSourceSwitch>();
    final shown = await open(tester, (_, _) => switching.future);
    final outcome = select(tester);

    await dismiss(tester);
    var returned = false;
    unawaited(shown.then((_) => returned = true));
    await tester.pump();
    expect(returned, isFalse);

    switching.complete(prepared);
    expect(await shown, same(prepared));
    expect((await outcome).success, isTrue);
  });

  testWidgets('換好的提示寫出落在的那一章；章名是空的就只寫書源', (tester) async {
    final shown = await open(tester, (_, _) async => prepared);
    expect((await select(tester)).message, '已切換到 新書源：第一章');
    await dismiss(tester);
    await shown;

    final untitled = PreparedSourceSwitch(
      searchBook: candidate,
      source: prepared.source,
      migratedBook: prepared.migratedBook,
      chapters: [BookChapter(title: '  ', bookUrl: candidate.bookUrl)],
      targetChapterIndex: 0,
      validatedContent: prepared.validatedContent,
    );
    final again = await open(tester, (_, _) async => untitled);
    expect((await select(tester)).message, '已切換到 新書源');
    await dismiss(tester);
    await again;
  });

  testWidgets('網站抓不到時清單留著寫原因，關掉後交回 null', (tester) async {
    final failure = ContentEmptyException('正文是空的');
    final shown = await open(tester, (_, _) async => throw failure);
    final outcome = await select(tester);
    expect(outcome.success, isFalse);
    expect(find.byType(ChangeSourceSheet), findsOneWidget);

    await dismiss(tester);
    expect(await shown, isNull);
  });

  testWidgets('換源前寫進度失敗時原書不動，面板說明原因，空間恢復後可以重試', (tester) async {
    var allowWrite = false;
    final shown = await open(tester, (_, _) async {
      if (!allowWrite) {
        throw const FileSystemException('No space left on device');
      }
      return prepared;
    });
    final outcome = await select(tester);
    expect(outcome.success, isFalse);
    expect(outcome.message, '換源失敗：讀寫檔案失敗');
    expect(find.byType(ChangeSourceSheet), findsOneWidget);
    allowWrite = true;
    expect((await select(tester)).success, isTrue);
    await dismiss(tester);
    expect(await shown, same(prepared));
  });

  testWidgets('實際書庫拒絕寫入時留在換源清單，不把這次當成已換好', (tester) async {
    final error = await tester.runAsync(() async {
      final isolate = await DriftIsolate.spawn(NativeDatabase.memory);
      final db = AppDatabase.connected(await isolate.connect());
      try {
        await db.customStatement('PRAGMA query_only = ON');
        await db.bookDao.upsert(book);
      } catch (error) {
        return error;
      } finally {
        await db.close();
        await isolate.shutdownAll();
      }
      fail('唯讀書庫不應能寫入');
    });
    expect(error, isNotNull);
    final shown = await open(tester, (_, _) async => throw error!);
    final outcome = await select(tester);
    expect(outcome.success, isFalse);
    expect(outcome.message, '換源失敗：資料庫存取失敗');
    await dismiss(tester);
    expect(await shown, isNull);
  });

  testWidgets('其他程式錯誤仍往外報，沒有被當成換源失敗', (tester) async {
    final bug = StateError('wrong state');
    final shown = await open(tester, (_, _) async => throw bug);
    await expectLater(select(tester), throwsA(same(bug)));
    await dismiss(tester);
    expect(await shown, isNull);
  });

  testWidgets('沒選就關掉清單，交回 null', (tester) async {
    final shown = await open(tester, (_, _) => fail('沒有選'));
    await dismiss(tester);
    expect(await shown, isNull);
  });
}
