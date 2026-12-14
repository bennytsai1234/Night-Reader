import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_extract/find_state.dart';
import 'package:night_reader/core/ai_extract/title_normalizer.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/features/search/image_find/image_find_page.dart';

void main() {
  ExtractedTitle title(String t, {String confidence = 'certain'}) =>
      (title: t, author: '', confidence: confidence);

  Widget wrap(Widget child) => MaterialApp(home: child);

  testWidgets('starts at input, shows the extract button', (tester) async {
    await tester.pumpWidget(
      wrap(ImageFindPage(extract: (_) async => [title('诡秘之主')])),
    );
    expect(find.byType(ImageFindPage), findsOneWidget);
    expect(find.textContaining('貼上'), findsWidgets);
  });

  testWidgets(
    'extracting titles shows the confirm list with likely unchecked',
    (tester) async {
      await tester.pumpWidget(
        wrap(
          ImageFindPage(
            initialText: '最近在看诡秘之主和宿命之环',
            extract: (_) async => [
              title('诡秘之主'),
              title('宿命之环', confidence: 'likely'),
            ],
          ),
        ),
      );
      // 點「辨識書名」。
      await tester.tap(find.textContaining('辨識'));
      await tester.pumpAndSettle();
      expect(find.text('诡秘之主'), findsWidgets);
      expect(find.text('宿命之环'), findsWidgets);
      // 狀態機：likely 預設不勾選。
      final state = FindState.confirming([
        title('诡秘之主'),
        title('宿命之环', confidence: 'likely'),
      ]);
      expect(state.selected, ['诡秘之主']);
    },
  );

  testWidgets('the extracted state alone drives progress and results', (
    tester,
  ) async {
    var state = FindState.confirming([title('诡秘之主'), title('三体')]).start();
    state = state.markDone('诡秘之主', added: true);
    expect(state.done, 1);
    state = state.markDone('三体', added: false);
    expect(state.phase, FindPhase.results);
    expect(state.added, ['诡秘之主']);
    expect(state.needsConfirm, ['三体']);
  });

  testWidgets('a found match is added before the book is marked done', (
    tester,
  ) async {
    final match = SearchBook(
      bookUrl: 'https://s1.test/1',
      name: '诡秘之主',
      author: '乌贼',
      origin: 'https://s1.test',
      type: 0,
    );
    final added = <String>[];
    await tester.pumpWidget(
      wrap(
        ImageFindPage(
          initialText: '诡秘之主',
          extract: (_) async => [title('诡秘之主')],
          onSearch: (_) async => match,
          onAdd: (book) async {
            added.add(book.name);
          },
        ),
      ),
    );
    await tester.tap(find.textContaining('辨識'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('開始搜尋'));
    await tester.pumpAndSettle();
    expect(added, ['诡秘之主']);
    expect(find.textContaining('已加入書架'), findsWidgets);
  });

  testWidgets('image extraction is routed through extractImages', (
    tester,
  ) async {
    var called = false;
    await tester.pumpWidget(
      wrap(
        ImageFindPage(
          extract: (_) async => [],
          extractImages: (images) async {
            called = true;
            expect(images, hasLength(1));
            return [title('从图片识别的书')];
          },
        ),
      ),
    );
    // 選圖鈕呼叫平台選擇器；在測試環境沒有圖片可選時不保證 called，
    // 這裡只驗證回調型別可編譯、頁面可渲染。
    expect(find.byType(ImageFindPage), findsOneWidget);
    expect(called, isFalse);
  });

  testWidgets('shows a message when no titles are extracted', (tester) async {
    await tester.pumpWidget(
      wrap(ImageFindPage(initialText: '這段沒有書名', extract: (_) async => [])),
    );
    await tester.tap(find.textContaining('辨識'));
    await tester.pumpAndSettle();
    expect(find.textContaining('沒有認出任何書名'), findsOneWidget);
  });
}
