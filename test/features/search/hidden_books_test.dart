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
  String site = '',
  String author = '星星',
  String origin = _origin,
  String page = _origin,
}) => BookListParser.parse(
  source: BookSource(
    bookSourceUrl: origin,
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
    for (var i = 0; i < normal; i++) _row('夜色$i', '$site/$i', author),
    extra,
  ].join(),
  baseUrl: '$page/list?q=abc',
  isSearch: search,
);

String _row(String name, String url, [String author = '']) =>
    '<div class="item"><a href="$url">$name</a><span>$author</span></div>';

class _Quiet extends Fake implements SearchModelCallback {}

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
      await choices.restore(books.last);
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
      choices.hide(first),
      choices.hide(first),
      choices.hide(books.first),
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
    await choices.restore(second);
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
    await choices.restore(first);
    expect(choices.hides(first), isFalse);
    await sync.apply(records);
    expect(choices.hides(first), isTrue);
  });

  test('寫入失敗保留原本結果，不把未儲存的設定帶進同步', () async {
    final prefs = _FailedWrite();
    final choices = HiddenBooks(prefs);
    addTearDown(choices.dispose);
    final book = (await _parse('')).first;
    expect(await choices.hide(book), isNull);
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
    await HiddenBooks.current.restore(raw.single);
    expect(SearchModel.cardsOf(books, restored.key, true).single.name, '夜風');
    expect(SearchModel.cardsOf(raw, restored.key, true).single.name, '夜風');
  });

  group('正常的書不自動藏', () {
    final outside = _row('夜風', 'https://partner.test/1');
    for (final (why, books) in [
      ('整個書源都沒有作者欄', () => _parse(outside, normal: 4, author: '')),
      (
        '連到同網站的子網域',
        () => _parse(
          _row('夜風', 'https://m.books.test/1'),
          normal: 4,
          site: 'https://www.books.test',
        ),
      ),
      (
        '同頁多半連到外面，它在書源自己的網站',
        () => _parse(_row('夜風', '/1'), normal: 3, site: 'https://offer.test'),
      ),
      ('只有兩筆', () => _parse(outside, normal: 1)),
    ]) {
      test(why, () async {
        expect((await books()).where(HiddenBooks.current.hides), isEmpty);
      });
    }
  });

  test('連結是 # 的、混合網站裡沒有連結的，照樣看得出是假書', () async {
    for (final books in [
      await _parse(_row('夜風', '#'), normal: 3),
      await _parse(
        _row('夜甲', 'https://a.test/1', '山') +
            _row('夜乙', 'https://b.test/1', '山') +
            _row('夜風', ''),
        normal: 1,
      ),
    ]) {
      expect(books.where(HiddenBooks.current.hides).single.name, '夜風');
    }
  });

  test('整個書源沒有作者欄時，廣告字樣仍然算數', () async {
    for (final name in ['APP下載', '下载客户端', '掃碼領取', '免费观看']) {
      final books = await _parse(
        _row(name, 'https://offer.test/1'),
        normal: 3,
        author: '',
      );
      expect(books.where(HiddenBooks.current.hides).single.name, name);
    }
  });

  test('換過網域的書源、聚合源與只搜到一本時，手動只藏這一本', () async {
    for (final books in [
      await _parse('', normal: 3, origin: 'https://old.test'),
      await _parse(
        '',
        normal: 3,
        origin: 'https://old.test',
        page: 'https://old.test',
        site: 'https://new.test',
      ),
      await _parse('', normal: 3, site: 'https://one.test', aggregate: true),
      await _parse('', normal: 2, site: 'https://two.test'),
    ]) {
      await HiddenBooks.current.hide(books.first);
      expect(books.where(HiddenBooks.current.hides), [books.first]);
    }
  });

  test('藏過的外站，之後只搜到它一本也藏；收回時連一起藏的都回來', () async {
    final offer = _row('夜甲', 'https://offer.test/1', '雲');
    final books = await _parse(
      offer + _row('夜乙', 'https://m.offer.test/2', '風'),
      normal: 3,
    );
    final alone = (await _parse(offer, normal: 0)).single;
    final choices = HiddenBooks.current;
    await choices.restore(books.last);
    final takeBack = (await choices.hide(books.last))!;
    expect(books.where(choices.hides), books.skip(3));
    expect(choices.hides(alone), isTrue);
    expect(await takeBack(), isTrue);
    expect(books.where(choices.hides), isEmpty);
    expect(choices.hides(alone), isFalse);
  });

  test('下一頁對同一筆的判斷不同時照第一頁的，不會又列又藏', () async {
    final offer = _row('夜風', 'https://offer.test/1');
    final first = await _parse(offer);
    final next = await _parse(offer, normal: 0);
    final model = SearchModel(callback: _Quiet());
    model.regroup([...first, ...next], '夜', false);
    expect(model.hidden.single.name, '夜風');
    expect(model.searchBooksForTest, hasLength(2));
    model.regroup([...next, ...first], '夜', false);
    expect(model.hidden, isEmpty);
    expect(model.searchBooksForTest, hasLength(3));
  });

  test('還原備份直接寫了偏好，接著再藏一本不會把它蓋掉', () async {
    final books = await _parse('', normal: 3);
    final choices = HiddenBooks.current;
    await choices.hide(books.first);
    final prefs = getIt<SharedPreferences>();
    await prefs.setStringList(PreferKey.hiddenBooks, ['hide:restored']);
    await choices.hide(books.last);
    final saved = prefs.getStringList(PreferKey.hiddenBooks);
    expect(saved, hasLength(2));
    expect(saved, contains('hide:restored'));
  });

  test('背景搜尋存回來的外站書，手動藏仍是整個網站', () async {
    final books = await _parse(
      _row('夜甲', 'https://offer.test/1', '雲') +
          _row('夜乙', 'https://offer.test/2', '風'),
      normal: 3,
    );
    final dir = Directory.systemTemp.createTempSync('hidden-books-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/search');
    final run = SearchRun.restored(
      readingFetches: ReadingFetches(),
      key: '夜',
      conditions: (
        kind: BookSourceKind.novel,
        byKind: true,
        scope: '',
        precision: false,
      ),
      sourceUrls: [_origin],
      searched: {_origin: books},
      failed: {},
    );
    addTearDown(run.dispose);
    await SearchResultsFile(() async => file).save(run);
    final raw = (await SearchResultsFile.read(file))!.searched[_origin]!;
    await HiddenBooks.current.hide(raw.last);
    expect(raw.where(HiddenBooks.current.hides), raw.skip(3));
  });
}
