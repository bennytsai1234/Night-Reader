import 'dart:io';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/storage/source_cover_loader.dart';
import 'package:night_reader/core/utils/app_event_bus.dart';
import 'package:night_reader/features/search/hidden_books.dart';
import 'package:night_reader/features/search/search_covers.dart';
import 'package:night_reader/features/search/search_model.dart';
import 'package:night_reader/features/search/widgets/search_result_item.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/book/book_cover_widget.dart';
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/cover_site.dart';
import '../../support/picture_bytes.dart';
import '../../support/real_work.dart';
import '../../support/settle_io.dart';
import '../comic_reader/comic_test_pages.dart' show tinyGif;

const _a = 'https://a.example';
const _b = 'https://b.example';
const _c = 'https://c.example';

/// 同一本書由幾個書源給封面時，每一次抓圖都照給圖的那個書源，先顯示成功的
/// 那張在這次搜尋裡不換。
void main() {
  late Directory dir;
  late CoverSite site;
  late Uint8List png;

  setUpAll(() async => png = await solidPng(2, 2));

  setUp(() async {
    await GetIt.instance.reset();
    GetIt.instance.registerSingleton<BookSourceDao>(CoverSourceDao());
    SourceCoverLoader.clearSourcesForTest();
    BookCoverWidget.forgetFailedCovers();
    imageCache
      ..clear()
      ..clearLiveImages();
    dir = Directory.systemTemp.createTempSync('night_reader_search_covers_');
    CachedNetworkImageProvider.defaultCacheManager = site = CoverSite(dir);
  });

  tearDown(() async {
    dir.deleteSync(recursive: true);
    await GetIt.instance.reset();
  });

  /// [chapter] 越大越會被選成代表。
  SearchBook book(
    String origin, {
    int chapter = 1,
    String? cover,
    String author = '作者',
  }) => SearchBook(
    bookUrl: '$origin/book',
    name: '書名',
    author: author,
    origin: origin,
    originName: origin,
    latestChapterTitle: '第$chapter章',
    coverUrl: cover,
  );

  CoverRef ref(String origin, [String name = 'cover']) =>
      (url: '$origin/$name.jpg', origin: origin);

  Future<void> show(
    WidgetTester tester,
    SearchCovers covers,
    SearchBook card,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: Scaffold(
          body: SearchResultItem(
            result: AggregatedSearchBook(book: card, sources: const ['s']),
            covers: covers,
          ),
        ),
      ),
    );
    await settleImages(tester);
  }

  CoverRef? drawn(WidgetTester tester) {
    final widget = tester.widget<BookCoverWidget>(find.byType(BookCoverWidget));
    final url = widget.coverUrl;
    return url == null ? null : (url: url, origin: widget.origin ?? '');
  }

  testWidgets('甲是代表、乙補圖時，每一次抓圖都照乙', (tester) async {
    site.images[ref(_b)] = png;
    final card = SearchBook.aggregate([
      book(_a, chapter: 9),
      book(_b, cover: ref(_b).url),
    ]);
    expect(card.origin, _a);

    await show(tester, SearchCovers(), card);

    expect(drawn(tester), ref(_b));
    expect(site.asked, isNotEmpty);
    expect(site.asked.toSet(), {ref(_b)});
  });

  testWidgets('顯示成功的封面固定下來，換了代表來源也不換', (tester) async {
    site.images[ref(_a)] = png;
    site.images[ref(_c)] = png;
    final covers = SearchCovers();
    final first = book(_a, cover: ref(_a).url);
    await show(tester, covers, SearchBook.aggregate([first]));
    expect(drawn(tester), ref(_a));

    final newer = SearchBook.aggregate([
      first,
      book(_c, chapter: 99, cover: ref(_c).url),
    ]);
    expect(newer.origin, _c);
    await show(tester, covers, newer);
    expect(drawn(tester), ref(_a));

    // 捲出去再捲回來也是同一張。
    await tester.pumpWidget(const SizedBox());
    await show(tester, covers, newer);
    expect(drawn(tester), ref(_a));
    expect(site.asked, isNot(contains(ref(_c))));
  });

  testWidgets('載不到就換下一個書源的，一張只試一次，全都載不到畫預設封面', (tester) async {
    site.images[ref(_c)] = png;
    final covers = SearchCovers();
    final group = [
      book(_a, chapter: 9, cover: ref(_a).url),
      book(_b, cover: ref(_b).url),
      book(_c, cover: ref(_c).url),
    ];
    await show(tester, covers, SearchBook.aggregate(group));
    expect(drawn(tester), ref(_c));
    expect(site.asked.toSet(), {ref(_a), ref(_b), ref(_c)});
    expect(site.asked.where((cover) => cover == ref(_a)), hasLength(1));
    expect(site.asked.where((cover) => cover == ref(_b)), hasLength(1));

    covers.failed(ref(_c));
    await tester.pump();
    expect(drawn(tester), isNull);
  });

  testWidgets('動圖放不進搜尋列，這一列改試下一個來源', (tester) async {
    site.images[ref(_a)] = tinyGif(900, 1200, frames: 2);
    site.images[ref(_b)] = png;
    final covers = SearchCovers();
    final a = book(_a, chapter: 9, cover: ref(_a).url);
    final b = book(_b, cover: ref(_b).url);
    await show(tester, covers, SearchBook.aggregate([a, b]));
    // 第一張解碼後才開始抓第二張。先等第二張真的畫出來，再等交叉淡化結束。
    final ready = find.byWidgetPredicate(
      (widget) => widget is RawImage && widget.image != null,
    );
    await pumpUntil(
      tester,
      () => ready.evaluate().isNotEmpty,
      what: '第二張封面畫出來',
    );
    await tester.pumpAndSettle();
    expect(ready, findsOneWidget);
    expect(find.byType(DefaultBookCover), findsNothing);
    expect(drawn(tester), ref(_b));
    expect(site.asked, [ref(_a), ref(_b)]);
    expect(
      covers.of(SearchBook.aggregate([a])),
      ref(_a),
      reason: '換到其他尺寸仍能顯示，不能把這張圖記成壞圖',
    );
  });

  testWidgets('兩個書源共用同一個網址時是兩張，前一個載不到換另一個書源抓', (tester) async {
    const url = 'https://img.example/shared.jpg';
    site.images[(url: url, origin: _b)] = png;
    await show(
      tester,
      SearchCovers(),
      SearchBook.aggregate([
        book(_a, chapter: 9, cover: url),
        book(_b, cover: url),
      ]),
    );

    expect(site.asked.first, (url: url, origin: _a));
    expect(drawn(tester), (url: url, origin: _b));
  });

  testWidgets('詳情補的圖一旦畫出來，後到的搜尋圖和本機存檔都不換它', (tester) async {
    final covers = SearchCovers();
    final first = book(_a, chapter: 9);
    final card = SearchBook.aggregate([first]);
    final id = searchResultIdentity(card);
    final detail = ref(_a, 'detail');
    site.images[detail] = png;
    site.images[ref(_b)] = png;
    covers.adopt(
      id,
      BookCoverEvent(bookUrl: card.bookUrl, cover: detail.url, origin: _a),
    );
    await show(tester, covers, card);
    expect(drawn(tester), detail);
    covers.adopt(
      id,
      BookCoverEvent(
        bookUrl: card.bookUrl,
        cover: 'local:///saved.jpg',
        origin: _a,
      ),
    );
    await show(
      tester,
      covers,
      SearchBook.aggregate([first, book(_b, chapter: 12, cover: ref(_b).url)]),
    );
    expect(drawn(tester), detail);
    expect(site.asked.toSet(), {detail});
  });

  testWidgets('隱藏借圖的書源後，詳情回報也不能把那張圖放回來', (tester) async {
    final covers = SearchCovers();
    final first = book(_a, chapter: 9);
    final card = SearchBook.aggregate([first, book(_b, cover: ref(_b).url)]);
    site.images[ref(_b)] = png;
    await show(tester, covers, card);
    expect(drawn(tester), ref(_b));
    covers.adopt(
      searchResultIdentity(card),
      BookCoverEvent(bookUrl: first.bookUrl, cover: ref(_b).url, origin: _b),
    );
    await show(tester, covers, SearchBook.aggregate([first]));
    expect(drawn(tester), isNull);
  });

  testWidgets('同書源有兩筆，隱藏第一筆後只畫留下來的那筆封面', (tester) async {
    SharedPreferences.setMockInitialValues({});
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    final first = book(_a, chapter: 9, cover: ref(_a, 'first').url);
    final second = book(_a, cover: ref(_a, 'second').url)
      ..bookUrl = '$_a/other-book';
    final covers = SearchCovers();
    SearchBook regroup() =>
        SearchModel.cardsOf([first, second], '書名', false).single;
    site.images[first.cover!] = png;
    site.images[second.cover!] = (await tester.runAsync(() => solidPng(3, 4)))!;
    final before = regroup();
    expect(before.covers, [first.cover, second.cover]);
    expect(before.bookUrl, first.bookUrl);
    await show(tester, covers, before);
    expect(drawn(tester), first.cover);

    expect(await HiddenBooks.current.hide(first), isNotNull);
    final after = regroup();
    expect(after.bookUrl, second.bookUrl);
    expect(after.covers, [second.cover]);
    await show(tester, covers, after);
    await tester.pumpAndSettle();
    expect(drawn(tester), second.cover);
    expect(tester.widget<RawImage>(find.byType(RawImage)).image!.width, 3);
  });

  testWidgets('缺作者的書從詳情補圖，後來補上作者仍畫原圖', (tester) async {
    final first = book(_a, chapter: 9, author: '');
    final next = book(_b, cover: ref(_b).url);
    final detail = ref(_a, 'detail');
    site.images[detail] = png;
    site.images[next.cover!] = (await tester.runAsync(() => solidPng(3, 4)))!;
    final covers = SearchCovers();
    final before = SearchModel.cardsOf([first], '書名', false).single;
    covers.adopt(
      searchResultIdentity(before),
      BookCoverEvent(bookUrl: first.bookUrl, cover: detail.url, origin: _a),
    );
    await show(tester, covers, before);
    expect(drawn(tester), detail);
    expect(tester.widget<RawImage>(find.byType(RawImage)).image!.width, 2);

    final after = SearchModel.cardsOf([first, next], '書名', false).single;
    expect(after.bookUrl, first.bookUrl);
    expect(after.origins, contains(_a));
    expect(after.author, next.author);
    await show(tester, covers, after);
    await tester.pumpAndSettle();
    expect(drawn(tester), detail);
    expect(tester.widget<RawImage>(find.byType(RawImage)).image!.width, 2);
    expect(site.asked.toSet(), {detail});
  });

  group('選哪一張', () {
    late SearchCovers covers;
    final a = book(_a, chapter: 9);
    final b = book(_b, cover: ref(_b).url);
    final c = book(_c, cover: ref(_c).url);

    setUp(() => covers = SearchCovers());

    void showFirst(SearchBook card) => covers.shown(card, covers.of(card)!);

    test('同書源後來又有一筆給相同的圖，原本畫出來的那筆仍在就不換', () {
      final also = book(_b, cover: ref(_b).url)..bookUrl = '$_b/other';
      final newer = book(_c, chapter: 9, cover: ref(_c).url);
      showFirst(SearchModel.cardsOf([b], '書名', false).single);
      final after = SearchModel.cardsOf([b, also, newer], '書名', false).single;
      expect(after.cover, ref(_c));
      expect(covers.of(after), ref(_b));
    });

    test('給圖的書源不在這張卡裡了，就不再用它的圖', () {
      final card = SearchBook.aggregate([a, b, c]);
      showFirst(card);
      expect(covers.of(card), ref(_b));

      expect(covers.of(SearchBook.aggregate([a, c])), ref(_c));
      expect(covers.of(SearchBook.aggregate([a])), isNull);
    });

    test('卡片補上作者、身分變了，已經顯示的那張接著用', () {
      final unnamed = SearchBook.aggregate([
        book(_c, cover: ref(_c).url, author: ''),
      ]);
      showFirst(unnamed);

      final named = SearchBook.aggregate([
        b,
        book(_c, cover: ref(_c).url, author: ''),
      ]);
      expect(searchResultIdentity(named), isNot(searchResultIdentity(unnamed)));
      expect(covers.of(named), ref(_c));
    });

    BookCoverEvent event(CoverRef? cover, {bool chosen = false}) =>
        BookCoverEvent(
          bookUrl: a.bookUrl,
          cover: cover?.url ?? '',
          origin: cover?.origin ?? _a,
          chosen: chosen,
        );

    test('自動補圖不能撤銷手動選圖，讀者恢復預設才改回來', () {
      final card = SearchBook.aggregate([a, b]);
      final id = searchResultIdentity(card);
      const chosen = (url: 'local:///covers/chosen.jpg', origin: _a);
      covers.adopt(id, event(chosen, chosen: true));
      covers.adopt(id, event(ref(_a, 'detail')));
      expect(covers.of(card), chosen);
      covers.adopt(
        id,
        BookCoverEvent(
          bookUrl: a.bookUrl,
          cover: ref(_a, 'detail').url,
          origin: _a,
          changed: true,
        ),
      );
      expect(covers.of(card), ref(_b));
    });

    test('詳情讀到的封面只補空缺，讀者選的優先，恢復預設就回到原本那張', () {
      final card = SearchBook.aggregate([a, b]);
      final id = searchResultIdentity(card);
      showFirst(card);
      var changes = 0;
      covers.addListener(() => changes++);

      covers.adopt(id, event(ref(_a, 'detail')));
      expect(covers.of(card), ref(_b));

      const chosen = (url: 'local:///covers/chosen.jpg', origin: _a);
      covers.adopt(id, event(chosen, chosen: true));
      expect(covers.of(card), chosen);

      covers.adopt(id, event(null));
      expect(covers.of(card), ref(_b));
      expect(changes, 3);

      covers.failed(ref(_b));
      expect(covers.of(card), ref(_a, 'detail'));
    });
  });
}
