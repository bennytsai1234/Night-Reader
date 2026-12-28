import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/background_work/reading_fetches.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/constant/source_type.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/web_book/book_list_parser.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/sync/settings_sync.dart';
import 'package:night_reader/features/search/hidden_books.dart';
import 'package:night_reader/features/search/search_model.dart';
import 'package:night_reader/features/search/search_results_file.dart';
import 'package:night_reader/features/search/search_run.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../test_helper.dart';

const _origin = 'https://books.test';

Future<List<SearchBook>> _parse(
  String extra, {
  int kind = SourceType.book,
  bool aggregate = false,
  bool search = true,
  int normal = 2,
}) => BookListParser.parse(
  source: BookSource(
    bookSourceUrl: _origin,
    bookSourceName: '書屋',
    bookSourceType: kind,
    jsLib: aggregate ? 'function setKind() { book.type = 64; }' : null,
    ruleSearch: SearchRule(
      bookList: 'class.item',
      name: 'a@text',
      author: 'span@text',
      bookUrl: 'a@href',
    ),
  ),
  body: [
    for (var i = 0; i < normal; i++)
      '<div class="item"><a href="/$i">夜色$i</a><span>星星</span></div>',
    extra,
  ].join(),
  baseUrl: '$_origin/list?q=abc',
  isSearch: search,
);

String _row(String name, String url, [String author = '']) =>
    '<div class="item"><a href="$url">$name</a><span>$author</span></div>';

class _FailedWrite extends Fake implements SharedPreferences {
  Object? stored;

  @override
  Object? get(String key) => stored;

  @override
  Future<bool> setStringList(String key, List<String> value) async {
    stored = value;
    return false;
  }

  @override
  Future<bool> remove(String key) async {
    stored = null;
    return true;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    await getIt.reset();
    setupTestDI();
    SharedPreferences.setMockInitialValues({});
    getIt.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
  });
  tearDown(() => getIt.reset());

  for (final link in ['/local', 'https://offer.test/1', '']) {
    for (final author in ['', '遠山']) {
      for (final name in ['夜風', '廣告立即下載']) {
        test('連結「$link」、作者「$author」、書名「$name」', () async {
          final books = await _parse(_row(name, link, author));
          final hidden =
              (link != '/local') && (author.isEmpty || name == '廣告立即下載');
          expect(books, hasLength(3));
          expect(HiddenBooks.current.hides(books.last), hidden);
          expect(
            SearchModel.cardsOf(books, '夜', false).map((b) => b.name),
            hidden ? isNot(contains(name)) : contains(name),
          );
          expect(
            SearchModel.cardsOf(books, ' $name ', false).map((b) => b.name),
            contains(name),
          );
        });
      }
    }
  }

  test('少數外站不代表廣告，聚合源和沒有多數網站的書單都保留', () async {
    final extra = _row('夜風', 'https://other.test/1');
    for (final books in [
      await _parse(extra, aggregate: true),
      await _parse(extra, normal: 0),
      await _parse(extra, normal: 1),
      await _parse(extra + _row('夜月', 'https://third.test/2'), normal: 1),
    ]) {
      expect(books.where(HiddenBooks.current.hides), isEmpty);
    }
  });

  test('發現的小說、漫畫和有聲書使用相同判斷，缺連結仍能分別放回', () async {
    for (final kind in [SourceType.book, SourceType.image, SourceType.audio]) {
      final books = await _parse(
        _row('夜風$kind', '') + _row('夜月$kind', ''),
        kind: kind,
        normal: 3,
        search: false,
      );
      final choices = HiddenBooks.current;
      expect(books.where(choices.hides), hasLength(2));
      await choices.setHidden(books.last, false);
      expect(books.where(choices.hides).single.name, '夜風$kind');
      expect(SearchModel.cardsOf(books, '夜', false), hasLength(4));
    }
  });

  test('同源同外站一起藏，另一來源與站內書不連帶，重開仍記得單筆放回', () async {
    final books = await _parse(
      _row('夜甲', 'https://offer.test/1', '雲') +
          _row('夜乙', 'https://OFFER.test/2', '風'),
    );
    final choices = HiddenBooks.current;
    final first = books[2];
    final second = books.last;
    final alternate = SearchBook(
      bookUrl: first.bookUrl,
      origin: 'https://second.test',
      name: first.name,
      author: first.author,
    );
    await Future.wait([
      choices.setHidden(first, true),
      choices.setHidden(first, true),
      choices.setHidden(books.first, true),
    ]);
    expect(choices.hides(alternate), isFalse);
    expect(choices.hides(books[1]), isFalse);
    expect(choices.hides(second), isTrue);
    expect(
      SearchModel.cardsOf(
        [...books, alternate],
        '夜',
        false,
      ).singleWhere((b) => b.name == first.name).origins,
      {alternate.origin},
    );
    await choices.setHidden(second, false);
    final prefs = getIt<SharedPreferences>();
    final stored = prefs.getStringList(PreferKey.hiddenBooks)!;
    expect(stored.join(), isNot(contains('offer.test')));
    expect(stored.join(), isNot(contains('夜')));
    SharedPreferences.setMockInitialValues({PreferKey.hiddenBooks: stored});
    final reopened = HiddenBooks(await SharedPreferences.getInstance());
    addTearDown(reopened.dispose);
    expect(books.where(reopened.hides), [books.first, first]);
    final sync = SettingsSync(prefs: prefs);
    final records = await sync.local();
    expect(records, contains(PreferKey.hiddenBooks));
    await choices.setHidden(first, false);
    expect(choices.hides(first), isFalse);
    await sync.apply(records);
    expect(choices.hides(first), isTrue);
  });

  test('寫入失敗保留原本結果，不把未儲存的設定帶進同步', () async {
    final prefs = _FailedWrite();
    final choices = HiddenBooks(prefs);
    addTearDown(choices.dispose);
    final book = (await _parse('')).first;
    expect(await choices.setHidden(book, true), isFalse);
    expect(choices.hides(book), isFalse);
    expect(prefs.stored, isNull);
  });

  test('背景搜尋只留下精準相符的那筆，重開不用剩下的結果重新猜', () async {
    final books = await _parse(_row('夜風', ''));
    final dir = Directory.systemTemp.createTempSync('hidden-books-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/search');
    final run = SearchRun.restored(
      readingFetches: ReadingFetches(),
      key: '風',
      conditions: (
        kind: BookSourceKind.novel,
        byKind: true,
        scope: '',
        precision: true,
      ),
      sourceUrls: [_origin],
      searched: {
        _origin: [books.last],
      },
      failed: {},
    );
    addTearDown(run.dispose);
    await SearchResultsFile(() async => file).save(run);
    final restored = (await SearchResultsFile.read(file))!;
    final raw = restored.searched[_origin]!;
    expect(SearchModel.cardsOf(raw, restored.key, true), isEmpty);
    await HiddenBooks.current.setHidden(raw.single, false);
    expect(SearchModel.cardsOf(books, restored.key, true).single.name, '夜風');
    expect(SearchModel.cardsOf(raw, restored.key, true).single.name, '夜風');
  });
}
