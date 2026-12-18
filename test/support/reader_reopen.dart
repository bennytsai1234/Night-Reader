import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/reader_text_view.dart';
import 'package:night_reader/features/reader/text_view/view/cached_block_widget.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';

import 'app_harness.dart';

typedef MiddleBlock = ({BlockKey key, double top});

final class ReaderReopenHarness {
  ReaderReopenHarness(this.tester);
  final WidgetTester tester;
  Future<bool> back() => tester.binding.handlePopRoute();

  Future<void> openLibrary() async {
    setUpPhone(tester);
    tester.view.padding = const FakeViewPadding(top: 100);
    tester.view.viewPadding = const FakeViewPadding(top: 100);
    addTearDown(tester.view.resetPadding);
    addTearDown(tester.view.resetViewPadding);
    const systemBars = MethodChannel('night_reader/system_bars');
    const readerDevice = MethodChannel('night_reader/reader_device');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      systemBars,
      (call) async => call.method == 'topCutoutExtent' ? 20.0 : 50.0,
    );
    messenger.setMockMethodCallHandler(readerDevice, (call) async {
      if (call.method != 'topCutoutExtent') return null;
      await Future<void>.delayed(const Duration(milliseconds: 100));
      return 20.0;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(systemBars, null);
      messenger.setMockMethodCallHandler(readerDevice, null);
    });
    await tester.runAsync(() async {
      await setUpApp();
      await seedLibrary();
      // 存的位置在第三章中間（不在行首），排版後要停回同一個字。
      final book = (await getIt<BookDao>().getByUrl(kBookUrl))!;
      book.charOffset = 137;
      await getIt<BookDao>().upsert(book);
    });
    await pumpApp(tester);
  }

  MiddleBlock middleBlock() {
    final center = tester.getCenter(find.byType(ReaderTextView)).dy;
    final blocks = find.byType(CachedBlockWidget).evaluate();
    return blocks
        .map((element) {
          final box = element.renderObject! as RenderBox;
          final top = box.localToGlobal(Offset.zero).dy;
          final key = (element.widget as CachedBlockWidget).blockKey;
          return (key: key, top: top, bottom: top + box.size.height);
        })
        .where((b) => b.top <= center && center < b.bottom)
        .map((b) => (key: b.key, top: b.top))
        .single;
  }

  ReaderLocation visible() => tester
      .widget<ReaderTextView>(find.byType(ReaderTextView))
      .runtime
      .state
      .visibleLocation;
  Future<(int, int)> saved() async {
    final book = (await tester.runAsync(
      () => getIt<BookDao>().getByUrl(kBookUrl),
    ))!;
    return (book.chapterIndex, book.charOffset);
  }
}
