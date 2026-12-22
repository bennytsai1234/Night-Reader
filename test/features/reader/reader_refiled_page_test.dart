// 閱讀頁開著時本地書換到新檔案（原檔不見了、再選一次同一個檔）：離開時
// 記下的那一頁跟著書走，下次重開載入時照上次那一頁畫骨架。
import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/storage/app_storage_paths.dart';
import 'package:night_reader/features/reader/text_view/overlay/reader_skeleton_page.dart';
import 'package:path/path.dart' as p;
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/app_harness.dart';
import '../../support/navigation_budget.dart';

void main() {
  late Directory root;

  setUp(() {
    root = Directory.systemTemp.createTempSync('reader_refiled_page');
    AppStoragePaths.useRoots((
      documents: p.join(root.path, 'docs'),
      support: p.join(root.path, 'support'),
      temporary: p.join(root.path, 'temp'),
    ));
  });
  tearDown(() => root.deleteSync(recursive: true));

  Future<Book> add() async {
    final picked = File(p.join(root.path, 'picked', '夜航.txt'));
    await picked.parent.create(recursive: true);
    await picked.writeAsString('第一章 夜航\n${chapterText(0)}\n第二章 霧\n霧散了。\n');
    return (await LocalBookService().addToShelf(
      picked.path,
      bookDao: getIt<BookDao>(),
      chapterDao: getIt<ChapterDao>(),
    ))!;
  }

  testWidgets('閱讀器開著時換檔，離開後照新位置記得這一頁', (tester) async {
    setUpPhone(tester);
    late Book book;
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary();
      book = await add();
    });
    await pumpApp(tester);
    await rest(tester);
    await openReader(tester, '夜航');
    await rest(tester);

    // 開著的閱讀器也在用資料庫：換檔與畫面要輪流推進，不能等換檔做完。
    Book? refiled;
    await tester.runAsync(() async {
      final file = File(LocalBookService.filePathOf(book));
      await file.delete();
      // 原本的位置放不回去，書才會換到新檔案。
      await Directory(file.path).create();
      unawaited(add().then((book) => refiled = book));
    });
    for (var i = 0; i < 200 && refiled == null; i++) {
      await settleRound(tester, i);
    }
    final moved = refiled!;
    expect(moved.bookUrl, isNot(book.bookUrl));
    await rest(tester);

    await goBack(tester);
    await rest(tester);
    final store = ReaderSkeletonPageStore(getIt<SharedPreferences>());
    expect(store.read(moved.bookUrl), isNotNull, reason: '重開時要找得到這一頁');

    await tearDownApp(tester);
    // 讀檔排在畫面的假時鐘裡，等它也要推進畫面。
    var closed = false;
    unawaited(LocalBookService().closeOpenFile().then((_) => closed = true));
    for (var i = 0; i < 100 && !closed; i++) {
      await settleRound(tester, i);
    }
  });
}
