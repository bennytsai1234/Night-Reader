import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_find/ai_find_avoid.dart';
import 'package:night_reader/core/ai_find/ai_find_library.dart';
import 'package:night_reader/core/ai_find/ai_find_prompt.dart';
import 'package:night_reader/core/ai_find/ai_find_session.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_log.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/background_work/paused_work_file.dart';
import 'package:night_reader/core/database/dao/ai_find_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/search_keyword_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/search/ai_find_record.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/explore/explore_show_page.dart';
import 'package:night_reader/features/explore/explore_show_provider.dart';
import 'package:night_reader/features/search/ai_find/ai_find_avoid_page.dart';
import 'package:night_reader/features/search/ai_find/ai_find_page.dart';
import 'package:night_reader/features/search/ai_find/ai_find_run.dart';
import 'package:night_reader/features/search/search_page.dart';
import 'package:night_reader/features/search/search_provider.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/app_harness.dart';
import '../../../support/large_text.dart';
import '../../../support/search_capsules.dart';

const _longName = '三體之後：一部很長很長很長的書名測試';
const _wish = '主角一開始很弱、慢慢變強，後期節奏快，不要後宮，最好已經完結';

SearchBook _book(String name, {String origin = kOrigin}) => SearchBook(
  bookUrl: '$origin/find/${name.hashCode}',
  name: name,
  author: name == _longName ? '一個名字也很長很長的作者' : '沈知秋',
  kind: '玄幻奇幻,連載中',
  wordCount: '1286.5萬字',
  intro: '一匣手抄書稿，一間雨夜書鋪，一個肯在夜裡讀書的人。',
  latestChapterTitle: '第一千二百八十章 夜雨聲煩',
  origin: origin,
  originName: '範例書閣',
);

final _books = [_book('夜雨聽書'), _book(_longName), _book('山海經異聞錄')];

typedef _Loader = Future<List<SearchBook>> Function(
  BookSource source,
  String key, {
  CancelToken? cancelToken,
  int page,
});

/// 搜尋頁搜了「夜讀」；書源怎麼回照 [loader]。
OpenScreen _search(_Loader loader, {List<String> then = const []}) =>
    (tester) async {
      late SearchProvider provider;
      await page(
        () => ChangeNotifierProvider(
          create: (_) => provider = SearchProvider(
            entrance: Future<void>.value(),
            searchLoader: loader,
          ),
          child: const SearchView(),
        ),
      )(tester);
      unawaited(provider.search('夜讀'));
      await settleScreen(tester);
      for (final label in then) {
        await tapOn(tester, label);
      }
    };

Future<List<SearchBook>> _found(
  BookSource source,
  String key, {
  CancelToken? cancelToken,
  int page = 1,
}) async => page > 1
    ? []
    : source.bookSourceUrl == kOrigin
    ? _books
    : throw const SocketException('連線被對方中斷');

Future<List<SearchBook>> _waiting(
  BookSource source,
  String key, {
  CancelToken? cancelToken,
  int page = 1,
}) {
  final answer = Completer<List<SearchBook>>();
  unawaited(cancelToken?.whenCancel.then(answer.completeError));
  return answer.future;
}

OpenScreen _category(
  Future<List<SearchBook>> Function() load, {
  List<String> then = const [],
}) => page(
  () => ChangeNotifierProvider(
    create: (_) => ExploreShowProvider(
      sourceUrl: kOrigin,
      exploreUrl: '$kOrigin/category/1',
      exploreName: '玄幻奇幻・完結精選',
      entrance: Future<void>.value(),
      exploreLoader: (source, url, {page, cancelToken}) async =>
          page == 1 ? await load() : [],
      extrasLoader: (source, book, {cancelToken}) async =>
          (coverUrl: '', wordCount: ''),
    ),
    child: const ExploreShowView(exploreName: '玄幻奇幻・完結精選'),
  ),
  then: then,
);

class _Library extends Fake implements AiFindLibrary {
  @override
  final Set<String> secrets = {};

  @override
  Future<AiFindSearchResult> search(
    String keyword,
    BookSourceKind kind,
    CancelToken cancelToken,
  ) async =>
      (books: _books, tiers: [1, 1, 1], sources: 2, failed: 0, pending: 0);
}

/// 存在記憶體裡，不寫檔。
class _MemoryFile extends PausedWorkFile {
  _MemoryFile() : super('ai_find');

  @override
  Future<String?> read() async => null;

  @override
  void saveLater(String Function() encode) {}

  @override
  Future<void> flush() async {}

  @override
  Future<void> close() async {}
}

/// 搜過一輪，正在等 AI 想下一步。
AiFindRun _running() {
  var asked = 0;
  return AiFindRun(
    AiFindSession(
      description: _wish,
      depth: AiFindDepth.deep,
      library: _Library(),
      ask: (_, token) async {
        if (asked++ > 0) {
          await token.whenCancel;
          throw DioException.requestCancelled(
            requestOptions: RequestOptions(),
            reason: '已取消',
          );
        }
        return AiReply(
          content: '',
          toolCalls: [
            AiToolCall(
              id: 'c',
              name: 'search',
              arguments: jsonEncode({'keyword': '凡人流'}),
            ),
          ],
          reasoning: '',
          usage: (prompt: 30000, cached: 0, completion: 2000, reasoning: 0),
          firstData: Duration.zero,
        );
      },
      serviceLabel: 'api.ai.example · large-model-2026-preview',
      log: AiRepairLog.find(
        description: _wish,
        directory: () async => Directory.systemTemp.createTempSync('nr-find'),
      ),
    ),
    save: (_) async {},
    progress: _MemoryFile(),
    work: BackgroundWork(platform: null),
  );
}

AiFindRecord _record({AiFindOutcome outcome = AiFindOutcome.found}) =>
    AiFindRecord(
      id: outcome.name,
      description: _wish,
      depth: 'deep',
      createdAt: DateTime(2026, 10, 15, 21).millisecondsSinceEpoch,
      outcome: outcome,
      failure: outcome == AiFindOutcome.found ? '' : '沒有結果：用完 36 輪還沒交出',
      summary: '搜了凡人流、苟道與修仙完結，讀過三本的第一章。',
      picks: [
        if (outcome == AiFindOutcome.found)
          for (final book in _books) (book: book, reason: '開局很弱，節奏快，已經完結'),
      ],
      passed: [(book: _book('長安十二時辰之外'), reason: '後期節奏太慢')],
      rounds: 12,
      tokens: 213000,
    );

Future<void> _seed() async {
  final keywords = getIt<SearchKeywordDao>();
  for (final word in ['夜雨聽書', '沈知秋', _longName]) {
    await keywords.saveKeyword(word);
    // 時間相同時順序不定，每次畫的先後就不一樣。
    await Future<void>.delayed(const Duration(milliseconds: 2));
  }
  await getIt<AiFindDao>().upsertAll([
    _record(),
    _record(outcome: AiFindOutcome.unfinished),
  ]);
  await getIt<BookSourceDao>().upsertAll([
    BookSource(
      bookSourceUrl: 'https://explore.example',
      bookSourceName: '範例發現站',
      bookSourceGroup: '常用,完結小說精選',
      exploreUrl:
          '玄幻奇幻::https://explore.example/1\n'
          '都市言情::https://explore.example/2\n'
          '完結精選排行榜::https://explore.example/3',
      ruleExplore: ExploreRule(bookList: 'class.item'),
      loginUrl: 'https://explore.example/login',
    ),
  ]);
}

void main() {
  setUpAll(loadLargeTextFonts);

  testWidgets('搜尋、AI 找書與發現在最大字級下看得完、按得到', (tester) async {
    final runs = <AiFindRun>[];
    await checkLargeText(
      tester,
      reopen: {'explore_menu'},
      seed: _seed,
      prefs: const {
        AiRepairSettings.serviceKey:
            '{"baseUrl":"https://api.ai.example/v1","apiKey":"k",'
            '"model":"large-model-2026-preview"}',
      },
      {
        'explore': tapping(['發現']),
        'explore_open': tapping(['發現', '範例發現站']),
        'explore_groups': tapping(['發現', '分組']),
        'explore_kinds': tapping(['發現', '書源類型']),
        'explore_menu': (tester) async {
          await tapOn(tester, '發現');
          await tapOn(tester, '範例發現站', hold: true);
        },
        'category': _category(() async => _books),
        'category_empty': _category(() async => []),
        'category_failed': _category(
          () async => throw const SocketException('連線被對方中斷'),
        ),
        'search': page(() => const SearchPage()),
        // 頁首四顆膠囊停著時就整顆看得到，不用橫著捲才露出「精準」。
        'search_capsules': (tester) async {
          await page(() => const SearchPage())(tester);
          expectSearchCapsulesInView(tester);
        },
        'search_clear': page(() => const SearchPage(), then: ['清除搜尋紀錄']),
        'search_scope': page(() => const SearchPage(), then: ['選擇搜尋範圍：全部書源']),
        'search_kind': page(() => const SearchPage(), then: ['搜尋的類別：小說源']),
        'search_typing': (tester) async {
          await page(() => const SearchPage())(tester);
          await tester.enterText(find.byType(TextField).last, '夜');
          await settleScreen(tester);
        },
        'search_running': _search(_waiting),
        'search_results': _search(_found),
        'search_sort': _search(_found, then: ['排序：']),
        'search_filter': _search(_found, then: ['篩選']),
        'search_failures': _search(_found, then: ['個書源失敗']),
        'search_none': _search(
          (source, key, {cancelToken, page = 1}) async => [],
        ),
        'search_all_failed': _search(
          (source, key, {cancelToken, page = 1}) async =>
              throw const SocketException('連線被對方中斷'),
        ),
        'find': page(() => AiFindPage()),
        'find_depth': page(() => AiFindPage(), then: ['深度的差別']),
        'find_count': page(() => AiFindPage(), then: ['本數']),
        'find_running': (tester) async {
          final run = _running();
          runs.add(run);
          run.start();
          await page(() => AiFindPage(run: run), then: ['經過'])(tester);
        },
        'find_menu': page(() => AiFindPage(), then: ['更多']),
        'find_record': page(
          () => AiFindPage(record: _record()),
          then: ['看過沒推薦'],
        ),
        'find_unfinished': page(
          () => AiFindPage(record: _record(outcome: AiFindOutcome.unfinished)),
        ),
        'find_avoid_empty': page(
          () => AiFindAvoidPage(prefs: getIt<SharedPreferences>()),
        ),
        'find_avoid': (tester) async {
          await AiFindAvoid.write(getIt<SharedPreferences>(), [
            '後宮',
            '主角一直被虐、沒有成長的故事',
          ]);
          await page(() => AiFindAvoidPage(prefs: getIt<SharedPreferences>()))(
            tester,
          );
        },
        'find_avoid_new': page(
          () => AiFindAvoidPage(prefs: getIt<SharedPreferences>()),
          then: ['新增'],
        ),
        // 會清掉書源，放最後。
        'explore_empty': (tester) async {
          await reopenAppAfter(tester, () async {
            final dao = getIt<BookSourceDao>();
            for (final source in await dao.getAll()) {
              await dao.deleteByUrl(source.bookSourceUrl);
            }
          });
          await tapOn(tester, '發現');
        },
      },
    );
    for (final run in runs) {
      run.stop();
    }
    await settle(tester, const Duration(seconds: 1));
  });
}
