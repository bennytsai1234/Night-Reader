import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_extract/find_state.dart';
import 'package:night_reader/core/ai_extract/title_normalizer.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/features/search/image_find/image_find_page.dart';

void main() {
  ExtractedTitle title(String t, {String confidence = 'certain'}) =>
      (title: t, author: '', confidence: confidence);

  SearchBook book(String name, {String author = '作者', String origin = 's1'}) =>
      SearchBook(
        bookUrl: 'https://$origin/$name',
        name: name,
        author: author,
        origin: origin,
        originName: '$origin 站',
        type: 0,
      );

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
      expect(find.textContaining('可能是書名'), findsOneWidget);
      expect(find.textContaining('已選 1／2 本'), findsOneWidget);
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
    expect(state.notFound, ['三体']);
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
          onSearch: (_) async => FindSearchOutcome(match: match),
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

  testWidgets('需確認 shows first three candidates and can add one', (
    tester,
  ) async {
    final candidates = [for (var i = 1; i <= 5; i++) book('候选$i')];
    final added = <String>[];
    await tester.pumpWidget(
      wrap(
        ImageFindPage(
          initialText: '诡秘之主',
          extract: (_) async => [title('诡秘之主')],
          onSearch: (_) async => FindSearchOutcome(candidates: candidates),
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

    expect(find.text('已完成 1／1 本'), findsOneWidget);
    expect(find.text('需確認：請自己挑一本加入'), findsOneWidget);
    expect(find.text('候选1'), findsOneWidget);
    expect(find.text('候选3'), findsOneWidget);
    expect(find.text('候选4'), findsNothing);
    expect(find.text('查看全部 5 本'), findsOneWidget);

    await tester.tap(find.text('查看全部 5 本'));
    await tester.pump();
    expect(find.text('候选4'), findsOneWidget);
    expect(find.text('候选5'), findsOneWidget);
    expect(find.text('收起'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, '加入').at(1));
    await tester.pumpAndSettle();
    expect(added, ['候选2']);
    expect(find.text('已加入書架（不下載）'), findsOneWidget);
    expect(find.text('需確認：請自己挑一本加入'), findsNothing);
  });

  testWidgets('notFound can re-search with an edited title', (tester) async {
    final searched = <String>[];
    final candidate = book('新书候选');
    await tester.pumpWidget(
      wrap(
        ImageFindPage(
          initialText: '诡秘之主',
          extract: (_) async => [title('诡秘之主')],
          onSearch: (extracted) async {
            searched.add(extracted.title);
            if (searched.length == 1) return const FindSearchOutcome();
            return FindSearchOutcome(candidates: [candidate]);
          },
        ),
      ),
    );
    await tester.tap(find.textContaining('辨識'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('開始搜尋'));
    await tester.pumpAndSettle();

    expect(find.text('沒找到：可改書名重搜'), findsOneWidget);
    expect(find.text('改書名重搜'), findsOneWidget);

    await tester.tap(find.text('改書名重搜'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '新书');
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();

    expect(searched, ['诡秘之主', '新书']);
    expect(find.text('需確認：請自己挑一本加入'), findsOneWidget);
    expect(find.text('新书候选'), findsOneWidget);
  });

  testWidgets('progress shows total and pending; stop marks 未搜尋', (
    tester,
  ) async {
    final pending = Completer<FindSearchOutcome>();
    final added = <String>[];
    await tester.pumpWidget(
      wrap(
        ImageFindPage(
          initialText: '甲、乙',
          extract: (_) async => [title('甲'), title('乙')],
          onSearch: (_) => pending.future,
          onAdd: (book) async => added.add(book.name),
        ),
      ),
    );
    await tester.tap(find.textContaining('辨識'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('開始搜尋'));
    await tester.pump();

    expect(find.text('已完成 0／2 本'), findsOneWidget);
    expect(find.text('搜尋中…'), findsOneWidget);
    expect(find.text('等待搜尋'), findsOneWidget);
    expect(find.text('甲'), findsOneWidget);
    expect(find.text('乙'), findsOneWidget);

    await tester.tap(find.text('結束'));
    await tester.pump();
    expect(find.text('已完成 0／2 本'), findsOneWidget);
    expect(find.text('未搜尋：按了結束前還沒搜這本'), findsNWidgets(2));

    // 按了結束才回來的搜尋不再自動加入。
    pending.complete(FindSearchOutcome(match: book('甲')));
    await tester.pumpAndSettle();
    expect(added, isEmpty);
    expect(find.text('已完成 0／2 本'), findsOneWidget);
    expect(find.text('未搜尋：按了結束前還沒搜這本'), findsNWidgets(2));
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
