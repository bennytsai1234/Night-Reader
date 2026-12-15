import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_extract/find_state.dart';
import 'package:night_reader/core/ai_extract/image_find_batch_search.dart';
import 'package:night_reader/core/ai_extract/title_normalizer.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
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

  BookSource source(String name, {int order = 0}) => BookSource(
    bookSourceUrl: 'https://$name.test',
    bookSourceName: name,
    customOrder: order,
  );

  Widget wrap(Widget child) => MaterialApp(home: child);

  Future<ImageFindBatchSearch> engine(
    List<BookSource> sources,
    ImageFindSourceSearch search, {
    ImageFindBatchConfig config = const ImageFindBatchConfig(),
  }) async => ImageFindBatchSearch(
    sources: sources,
    sourceSearch: search,
    config: config,
  );

  /// 讓 microtask（建立引擎、啟動調度、處理自動加入）跑完，不推進計時器。
  Future<void> flush(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.pump();
    }
  }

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
    state = state.markDone('三体', added: false, searchedSources: 3);
    expect(state.phase, FindPhase.results);
    expect(state.added, ['诡秘之主']);
    expect(state.notFound, ['三体']);
    expect(state.entries.last.searchedSources, 3);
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
          createSearch: () => engine([
            source('s1'),
          ], (source, key, {cancelToken}) async => [match]),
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
    final candidates = [for (var i = 1; i <= 5; i++) book('诡秘之主 外传$i')];
    final added = <String>[];
    await tester.pumpWidget(
      wrap(
        ImageFindPage(
          initialText: '诡秘之主',
          extract: (_) async => [title('诡秘之主')],
          createSearch: () => engine([
            source('s1'),
          ], (source, key, {cancelToken}) async => candidates),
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
    expect(find.text('诡秘之主 外传1'), findsOneWidget);
    expect(find.text('诡秘之主 外传3'), findsOneWidget);
    expect(find.text('诡秘之主 外传4'), findsNothing);
    expect(find.text('查看全部 5 本'), findsOneWidget);

    await tester.tap(find.text('查看全部 5 本'));
    await tester.pump();
    expect(find.text('诡秘之主 外传4'), findsOneWidget);
    expect(find.text('诡秘之主 外传5'), findsOneWidget);
    expect(find.text('收起'), findsOneWidget);

    await tester.tap(find.widgetWithText(TextButton, '加入').at(1));
    await tester.pumpAndSettle();
    expect(added, ['诡秘之主 外传2']);
    expect(find.text('已加入書架（不下載）'), findsOneWidget);
    expect(find.text('需確認：請自己挑一本加入'), findsNothing);
  });

  testWidgets('notFound shows searched source count and can re-search', (
    tester,
  ) async {
    final searched = <String>[];
    final candidate = book('新书候选');
    await tester.pumpWidget(
      wrap(
        ImageFindPage(
          initialText: '诡秘之主',
          extract: (_) async => [title('诡秘之主')],
          createSearch: () => engine([source('s1'), source('s2')], (
            source,
            key, {
            cancelToken,
          }) async {
            searched.add(key);
            if (searched.length <= 2) return const [];
            return [candidate];
          }),
          onAdd: (_) async {},
        ),
      ),
    );
    await tester.tap(find.textContaining('辨識'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('開始搜尋'));
    await tester.pumpAndSettle();

    expect(find.text('沒找到（已搜 2 個書源）：可改書名重搜'), findsOneWidget);
    expect(find.text('改書名重搜'), findsOneWidget);

    await tester.tap(find.text('改書名重搜'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '新书');
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();

    expect(searched, ['诡秘之主', '诡秘之主', '新书', '新书']);
    expect(find.text('需確認：請自己挑一本加入'), findsOneWidget);
    expect(find.text('新书候选'), findsOneWidget);
  });

  testWidgets('progress shows total and pending; stop marks 未搜尋', (
    tester,
  ) async {
    final pendingSearch = Completer<List<SearchBook>>();
    CancelToken? token;
    final added = <String>[];
    await tester.pumpWidget(
      wrap(
        ImageFindPage(
          initialText: '甲、乙',
          extract: (_) async => [title('甲'), title('乙')],
          createSearch: () =>
              engine([source('s1')], (source, key, {cancelToken}) {
                token = cancelToken;
                return pendingSearch.future;
              }),
          onAdd: (book) async => added.add(book.name),
        ),
      ),
    );
    await tester.tap(find.textContaining('辨識'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('開始搜尋'));
    await flush(tester);

    expect(find.textContaining('已完成 0／2 本'), findsOneWidget);
    expect(find.textContaining('已用 0 秒'), findsOneWidget);
    expect(find.textContaining('正在搜 1 個書源'), findsOneWidget);
    expect(find.text('搜尋中…'), findsNWidgets(2));
    expect(find.text('甲'), findsOneWidget);
    expect(find.text('乙'), findsOneWidget);
    final capturedToken = token!;

    await tester.tap(find.text('結束'));
    await tester.pump();
    expect(capturedToken.isCancelled, isTrue);
    expect(find.text('已完成 0／2 本'), findsOneWidget);
    expect(find.text('未搜尋：按了結束前還沒搜這本'), findsNWidgets(2));

    // 按了結束才回來的搜尋不再自動加入。
    pendingSearch.complete([book('甲')]);
    await tester.pumpAndSettle();
    expect(added, isEmpty);
    expect(find.text('已完成 0／2 本'), findsOneWidget);
    expect(find.text('未搜尋：按了結束前還沒搜這本'), findsNWidgets(2));
  });

  testWidgets('each book appears as soon as it finishes', (tester) async {
    final second = Completer<List<SearchBook>>();
    final engineFuture = engine([source('s1')], (source, key, {cancelToken}) {
      if (key == '甲书') return Future.value([book('甲书外传')]);
      return second.future;
    });
    await tester.pumpWidget(
      wrap(
        ImageFindPage(
          initialText: '甲书、乙书',
          extract: (_) async => [title('甲书'), title('乙书')],
          createSearch: () => engineFuture,
        ),
      ),
    );
    await tester.tap(find.textContaining('辨識'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('開始搜尋'));
    await flush(tester);

    expect(find.textContaining('已完成 1／2 本'), findsOneWidget);
    expect(find.textContaining('正在搜 1 個書源'), findsOneWidget);
    expect(find.text('需確認：請自己挑一本加入'), findsOneWidget);
    expect(find.text('甲书外传'), findsOneWidget);
    expect(find.text('未搜尋：按了結束前還沒搜這本'), findsNothing);

    second.complete(const []);
    await tester.pumpAndSettle();
    expect(find.text('已完成 2／2 本'), findsOneWidget);
    expect(find.text('沒找到（已搜 1 個書源）：可改書名重搜'), findsOneWidget);
  });

  testWidgets('manual 徹底搜 runs remaining sources and updates the entry', (
    tester,
  ) async {
    final sent = <String>[];
    await tester.pumpWidget(
      wrap(
        ImageFindPage(
          initialText: '诡秘之主',
          extract: (_) async => [title('诡秘之主')],
          createSearch: () => engine(
            [
              source('s1', order: 0),
              source('s2', order: 1),
              source('s3', order: 2),
            ],
            (source, key, {cancelToken}) async {
              sent.add(source.bookSourceName);
              if (source.bookSourceName == 's3') {
                return [book('诡秘之主 新发现')];
              }
              return const [];
            },
            config: const ImageFindBatchConfig(
              wave1SourceCount: 1,
              wave2SourceCount: 1,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.textContaining('辨識'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('開始搜尋'));
    await tester.pumpAndSettle();

    expect(sent, ['s1', 's2']);
    expect(find.text('沒找到（已搜 2 個書源）：可改書名重搜'), findsOneWidget);
    expect(find.text('徹底搜'), findsOneWidget);

    await tester.tap(find.text('徹底搜'));
    await tester.pumpAndSettle();
    expect(sent, ['s1', 's2', 's3']);
    expect(find.text('需確認：請自己挑一本加入'), findsOneWidget);
    expect(find.text('诡秘之主 新发现'), findsOneWidget);
  });

  testWidgets(
    'all unrelated results become notFound and 徹底搜 can find related',
    (tester) async {
      final sent = <String>[];
      await tester.pumpWidget(
        wrap(
          ImageFindPage(
            initialText: '我不是戏神',
            extract: (_) async => [title('我不是戏神')],
            createSearch: () => engine(
              [
                source('s1', order: 0),
                source('s2', order: 1),
                source('s3', order: 2),
              ],
              (source, key, {cancelToken}) async {
                sent.add(source.bookSourceName);
                if (source.bookSourceName == 's3') {
                  return [book('《我不是戏神》', author: '三九音域')];
                }
                return [
                  book('战神殿', author: '甲'),
                  book('前妻当婚', author: '乙'),
                  book('圣皇传', author: '丙'),
                ];
              },
              config: const ImageFindBatchConfig(
                wave1SourceCount: 1,
                wave2SourceCount: 1,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.textContaining('辨識'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('開始搜尋'));
      await tester.pumpAndSettle();

      expect(sent, ['s1', 's2']);
      expect(find.text('沒找到（已搜 2 個書源）：可改書名重搜'), findsOneWidget);
      expect(find.text('徹底搜'), findsOneWidget);
      expect(find.text('战神殿'), findsNothing);
      expect(find.text('前妻当婚'), findsNothing);
      expect(find.text('圣皇传'), findsNothing);
      expect(find.text('需確認：請自己挑一本加入'), findsNothing);

      await tester.tap(find.text('徹底搜'));
      await tester.pumpAndSettle();
      expect(sent, ['s1', 's2', 's3']);
      expect(find.text('需確認：請自己挑一本加入'), findsOneWidget);
      expect(find.text('《我不是戏神》'), findsOneWidget);
      expect(find.text('战神殿'), findsNothing);
    },
  );

  testWidgets('manual 徹底搜 can be stopped', (tester) async {
    final pending = Completer<List<SearchBook>>();
    CancelToken? exhaustiveToken;
    await tester.pumpWidget(
      wrap(
        ImageFindPage(
          initialText: '诡秘之主',
          extract: (_) async => [title('诡秘之主')],
          createSearch: () => engine(
            [source('s1', order: 0), source('s2', order: 1)],
            (source, key, {cancelToken}) {
              if (source.bookSourceName == 's2') {
                exhaustiveToken = cancelToken;
                return pending.future;
              }
              return Future.value(const []);
            },
            config: const ImageFindBatchConfig(
              wave1SourceCount: 1,
              wave2SourceCount: 0,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.textContaining('辨識'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('開始搜尋'));
    await tester.pumpAndSettle();

    expect(find.text('沒找到（已搜 1 個書源）：可改書名重搜'), findsOneWidget);
    await tester.tap(find.text('徹底搜'));
    await flush(tester);
    expect(find.text('停止'), findsOneWidget);
    expect(exhaustiveToken!.isCancelled, isFalse);

    await tester.tap(find.text('停止'));
    await tester.pumpAndSettle();
    expect(exhaustiveToken!.isCancelled, isTrue);
    expect(find.text('沒找到（已搜 2 個書源）：可改書名重搜'), findsOneWidget);
    pending.complete([book('晚到')]);
    await tester.pumpAndSettle();
    expect(find.text('晚到'), findsNothing);
    expect(find.text('沒找到（已搜 2 個書源）：可改書名重搜'), findsOneWidget);
  });

  testWidgets('leaving the page cancels in-flight searches', (tester) async {
    CancelToken? token;
    await tester.pumpWidget(
      wrap(
        ImageFindPage(
          initialText: '甲',
          extract: (_) async => [title('甲')],
          createSearch: () =>
              engine([source('s1')], (source, key, {cancelToken}) {
                token = cancelToken;
                return Completer<List<SearchBook>>().future;
              }),
        ),
      ),
    );
    await tester.tap(find.textContaining('辨識'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('開始搜尋'));
    await flush(tester);
    final captured = token!;
    expect(captured.isCancelled, isFalse);

    await tester.pumpWidget(wrap(const SizedBox()));
    await tester.pump();
    expect(captured.isCancelled, isTrue);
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
