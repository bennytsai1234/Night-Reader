/// 用真的書源與使用者自己的 AI 服務跑 AI 找書（ADR 0060），一件一個描述，
/// 看每件走了幾輪、花多久、交出什麼；迭代找書的工具與提示詞時拿來比前後
/// （`docs/agents/ai-find-runs.md`）。會呼叫 AI 服務、花使用者的額度。
///
/// ```sh
/// NR_SOURCES=<書源 JSON> NR_CASES=<主資料夾>/.local/live/ai_find_cases.json \
///   NR_AI_KEY_FILE=<只放金鑰的檔> NR_OUT=<結果 JSON> \
///   tool/flutter_test.sh --run-skipped -t live test/live/ai_find_live_test.dart
/// ```
///
/// - `NR_SOURCES` 是使用者的整份匯出檔，整份存進暫存資料庫，搜尋範圍是全部
///   書源（同搜尋頁預設）。
/// - `NR_CASES` 是案件集，放主資料夾的 `.local/live/`（git 忽略、不上傳；
///   格式見 `test/live/ai_find_cases.example.json`）：每件 `id`、
///   `description`、`depth`（quick、normal、deep），可以有 `shelf`（書架與閱讀紀錄，欄位同 `AiFindShelfEntry`，
///   `kind` 寫 novel、comic、audio，可以寫 `category`、`intro`；沒有書源，
///   AI 要看詳情得自己搜書名）。`NR_ONLY=<id,id>` 只跑這幾件。
/// - 只給 `NR_SEARCH=<關鍵字,關鍵字>`、不給 `NR_CASES` 時不問 AI：照找書的
///   搜尋工具搜，印出每次送了幾個書源、幾個出錯、花多久、搜到幾本，與全部
///   花多久（量搜尋要等多久用）。`NR_SEARCH_PARALLEL=1` 時幾個一起搜（同一輪
///   的幾個搜尋一起送時是不是比較快）。`NR_SEARCH_KIND` 給 comic、audio 換類別。
/// - `NR_THREADS=<個數>` 改一次搜尋同時送幾個書源（`SearchModel.threadCount`，
///   沒給時同 App 是 16），量並行數改了以後的搜尋與找書。
/// - 給了 `NR_FIRST_ROUND=<次數>` 時不跑工具：每件只照現在的提示詞問第一輪
///   這麼多次，印出 AI 的思考開頭與呼叫了什麼（改了開場或提示詞，先看第一步
///   有沒有改過來，比整件重跑便宜；agent-harness 第 5 步「重放」）。
/// - `NR_AI_URL`、`NR_AI_MODEL`、`NR_AI_EFFORT` 同修書源的實跑
///   （`docs/agents/ai-repair-runs.md`）。
/// - `NR_CONCURRENCY=<件數>` 同時跑幾件，預設 1（一件接一件）。同時跑時每件的
///   搜尋都送全部書源、互搶書源 isolate，逾時的書源變多、每件的時間比使用者
///   碰到的長：比回合數與做法，時間只跟同樣件數的批次比（使用者 2026-11-15：
///   測試時要並行，整批快一點）。
/// - 每件的完整紀錄寫在最後印出的資料夾，統計那一行開頭是
///   `NR-AI-FIND-STATS`。
///
/// 書源的拿法同 `source_check_live_test.dart` 檔頭。金鑰固定放在主資料夾的
/// `.local/ai-repair.key`（git 忽略、不上傳）。
@Tags(['live'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/ai_find/ai_find_library.dart';
import 'package:night_reader/core/ai_find/ai_find_prompt.dart';
import 'package:night_reader/core/ai_find/ai_find_session.dart';
import 'package:night_reader/core/ai_repair/ai_repair_log.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/app_database.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/engine/source_isolate/source_isolate.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/diagnostics/crash_handler.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/features/search/ai_find/app_ai_find_library.dart';
import 'package:night_reader/features/search/models/search_scope.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:pool/pool.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../support/pending_searches.dart';
import '../test_helper.dart';
import 'live_input.dart';

class _MinimalServicesBinding extends BindingBase
    with SchedulerBinding, ServicesBinding {
  static _MinimalServicesBinding? _instance;
  static _MinimalServicesBinding ensureInitialized() =>
      _instance ??= _MinimalServicesBinding();
}

class _TempPaths extends PathProviderPlatform {
  _TempPaths(this.root);
  final String root;
  @override
  Future<String?> getApplicationSupportPath() async => root;
  @override
  Future<String?> getApplicationDocumentsPath() async => root;
  @override
  Future<String?> getTemporaryPath() async => root;
  @override
  Future<String?> getApplicationCachePath() async => root;
  @override
  Future<String?> getExternalStoragePath() async => root;
}

/// 正式書庫，書架換成案件給的那一份（暫存資料庫裡沒有書架）。
class _CaseLibrary implements AiFindLibrary {
  _CaseLibrary(this._real, this._shelf);
  final AppAiFindLibrary _real;
  final List<AiFindShelfEntry> _shelf;

  @override
  Future<AiFindSearchResult> search(
    String keyword,
    BookSourceKind kind,
    CancelToken cancelToken,
  ) => _real.search(keyword, kind, cancelToken);

  @override
  Future<Book> detail(SearchBook book, CancelToken cancelToken) =>
      _real.detail(book, cancelToken);

  @override
  Future<AiFindChapter> chapter(
    SearchBook book,
    int number,
    CancelToken cancelToken,
  ) => _real.chapter(book, number, cancelToken);

  @override
  Future<List<AiFindExploreSource>> exploreSources() => _real.exploreSources();

  @override
  Future<List<String>> exploreCategories(
    AiFindExploreSource source,
    CancelToken cancelToken,
  ) => _real.exploreCategories(source, cancelToken);

  @override
  Future<List<SearchBook>> exploreBooks(
    AiFindExploreSource source,
    int category,
    int page,
    CancelToken cancelToken,
  ) => _real.exploreBooks(source, category, page, cancelToken);

  @override
  Future<AiFindWorkNames?> workNames(String name, CancelToken cancelToken) =>
      _real.workNames(name, cancelToken);

  @override
  Future<List<AiFindShelfEntry>> shelf() async => _shelf;

  @override
  Set<String> get secrets => _real.secrets;
}

const Map<String, BookSourceKind> _kinds = {
  'novel': BookSourceKind.novel,
  'comic': BookSourceKind.comic,
  'audio': BookSourceKind.audio,
};

List<AiFindShelfEntry> _shelfOf(Object? json) => [
  for (final item in (json as List?) ?? const [])
    (
      name: (item as Map)['name'] as String,
      author: item['author'] as String? ?? '',
      kind: _kinds[item['kind']],
      onShelf: item['onShelf'] as bool? ?? true,
      local: item['local'] as bool? ?? false,
      readSeconds: item['readSeconds'] as int? ?? 0,
      chapter: item['chapter'] as String?,
      chapterIndex: item['chapterIndex'] as int?,
      chapterTotal: item['chapterTotal'] as int?,
      category: item['category'] as String?,
      intro: item['intro'] as String?,
      book: null,
    ),
];

void main() {
  final env = Platform.environment;
  if (!hasLiveInputs(env, ['NR_SOURCES'])) return;
  if (env['NR_CASES'] != null &&
      !hasLiveInputs(env, ['NR_AI_KEY_FILE', 'NR_OUT'])) {
    return;
  }
  final path = env['NR_SOURCES']!;
  _MinimalServicesBinding.ensureInitialized();
  final root = Directory.systemTemp.createTempSync('night_reader_ai_find_');
  setUpAll(() async {
    quickJsUnavailableReason();
    PathProviderPlatform.instance = _TempPaths(root.path);
    // NR_THREADS 改一次搜尋同時送幾個書源（SearchModel.threadCount，預設 16）。
    final threads = env.containsKey('NR_THREADS')
        ? positiveSetting(env, 'NR_THREADS', 16)
        : null;
    SharedPreferences.setMockInitialValues({PreferKey.threadCount: ?threads});
    await GetIt.instance.reset();
    registerDatabase(AppDatabase());
    GetIt.instance.registerSingleton<SharedPreferences>(
      await SharedPreferences.getInstance(),
    );
    await NetworkService().init(ephemeral: true);
    SourceIsolate.enabled = true;
    SourceIsolate.start();
  });
  final searches = PendingSearches();
  AppAiFindLibrary newLibrary() =>
      AppAiFindLibrary(scope: SearchScope(), onSearchSettled: searches.track);
  tearDownAll(() async {
    try {
      await searches.wait();
    } finally {
      await SourceIsolate.stop();
      await AppDatabase().close();
    }
  });

  final sources = [
    for (final json in (jsonDecode(File(path).readAsStringSync()) as List))
      BookSource.fromJson(json as Map<String, dynamic>),
  ];
  if (sources.isEmpty) throw StateError('NR_SOURCES 沒有書源');
  final casesPath = env['NR_CASES'];
  final searchOnly = env['NR_SEARCH'];

  if (casesPath == null) {
    if (searchOnly == null ||
        searchOnly.split(',').any((s) => s.trim().isEmpty)) {
      throw StateError('要給 NR_CASES 或非空的 NR_SEARCH 關鍵字');
    }
    test('只搜「$searchOnly」', () async {
      await getIt<BookSourceDao>().upsertAll(sources);
      final kind = _kinds[env['NR_SEARCH_KIND'] ?? 'novel']!;
      final library = newLibrary();
      final keywords = searchOnly.split(',').map((k) => k.trim()).toList();
      final parallel = env['NR_SEARCH_PARALLEL'] == '1';
      final total = Stopwatch()..start();
      Future<void> one(String keyword) async {
        final watch = Stopwatch()..start();
        final result = await library.search(keyword, kind, CancelToken());
        debugPrint(
          '##### 搜尋「$keyword」${kind.name}：送了 ${result.sources} 個書源，'
          '${result.failed} 個出錯或逾時，${result.pending} 個到時限沒回來，花 '
          '${(watch.elapsedMilliseconds / 1000).toStringAsFixed(1)} 秒，'
          '合併後 ${result.books.length} 本',
        );
        final counts = [0, 0, 0];
        for (final tier in result.tiers) {
          counts[tier.clamp(0, 2)]++;
        }
        debugPrint(
          '#####   完全相符 ${counts[0]}、部分相符 ${counts[1]}、其他結果 ${counts[2]}',
        );
        for (final (i, book) in result.books.indexed) {
          if (result.tiers[i] == 2) {
            debugPrint(
              '#####   其他結果第一本：${book.name}｜${book.origins.length} 個書源｜${(book.intro ?? '').replaceAll('\n', ' ').substring(0, (book.intro ?? '').length.clamp(0, 40))}',
            );
            break;
          }
        }
        for (final book in result.books.take(5)) {
          debugPrint(
            '#####   ${book.name}｜${book.author}｜${book.origins.length} 個書源',
          );
        }
      }

      if (parallel) {
        await Future.wait(keywords.map(one));
      } else {
        for (final keyword in keywords) {
          await one(keyword);
        }
      }
      debugPrint(
        '##### ${keywords.length} 個搜尋${parallel ? '同時' : '一個接一個'}，共 '
        '${(total.elapsedMilliseconds / 1000).toStringAsFixed(1)} 秒',
      );
    }, timeout: const Timeout(Duration(minutes: 20)));
    return;
  }

  final key = File(env['NR_AI_KEY_FILE']!).readAsStringSync().trim();
  final out = env['NR_OUT']!;
  final only = env['NR_ONLY']?.split(',').map((id) => id.trim()).toSet();
  final cases = [
    for (final item
        in (jsonDecode(File(casesPath).readAsStringSync())
                as Map<String, dynamic>)['cases']
            as List)
      if (only == null || only.contains((item as Map)['id']))
        item as Map<String, dynamic>,
  ];
  final unmatched = {
    ...?only?.difference({for (final item in cases) item['id']}),
  };
  if (unmatched.isNotEmpty) {
    throw StateError('NR_ONLY 在案件集裡找不到：${unmatched.join('、')}');
  }
  if (cases.isEmpty) throw StateError('案件集裡沒有案件');

  final firstRounds = env.containsKey('NR_FIRST_ROUND')
      ? positiveSetting(env, 'NR_FIRST_ROUND', 1)
      : null;
  if (firstRounds != null) {
    test('只問第一輪 ${cases.length} 件 × $firstRounds 次', () async {
      final ask = AiFindSession.askService((
        baseUrl: env['NR_AI_URL'] ?? 'https://api.deepseek.com',
        apiKey: key,
        model: env['NR_AI_MODEL'] ?? 'deepseek-flash',
        effort: env['NR_AI_EFFORT'] ?? '',
      ));
      for (final item in cases) {
        for (var i = 1; i <= firstRounds; i++) {
          final reply = await ask(
            aiFindOpening(
              description: item['description'] as String,
              depth: AiFindDepth.fromName(item['depth'] as String?),
            ),
            CancelToken(),
          );
          debugPrint(
            '##### ${item['id']} 第 $i 次：'
            '${[for (final call in reply.toolCalls) '${call.name} ${call.arguments}'].join('；')}',
          );
          debugPrint(
            '#####   思考：${reply.reasoning.replaceAll('\n', ' ').substring(0, reply.reasoning.length.clamp(0, 600))}',
          );
        }
      }
    }, timeout: const Timeout(Duration(minutes: 20)));
    return;
  }

  test('AI 找書 ${cases.length} 件', () async {
    await getIt<BookSourceDao>().upsertAll(sources);
    final service = (
      baseUrl: env['NR_AI_URL'] ?? 'https://api.deepseek.com',
      apiKey: key,
      model: env['NR_AI_MODEL'] ?? 'deepseek-flash',
      effort: env['NR_AI_EFFORT'] ?? '',
    );
    final logs = '${(await CrashHandler.logDirectory()).path}/ai-repair';
    debugPrint('##### 完整找書紀錄：$logs');
    final rows = <Map<String, Object?>>[];
    final watch = Stopwatch()..start();
    final concurrency = positiveSetting(env, 'NR_CONCURRENCY', 1);
    final slots = Pool(concurrency);
    debugPrint('##### 同時跑 $concurrency 件');
    Future<void> runCase(Map<String, dynamic> item) async {
      final id = item['id'] as String;
      final description = item['description'] as String;
      final session = AiFindSession(
        description: description,
        depth: AiFindDepth.fromName(item['depth'] as String?),
        library: _CaseLibrary(newLibrary(), _shelfOf(item['shelf'])),
        ask: AiFindSession.askService(service),
        serviceLabel:
            '${Uri.tryParse(service.baseUrl)?.host ?? service.baseUrl} · '
            '${service.model} · 案件 $id',
        log: AiRepairLog.find(description: '[$id] $description'),
      );
      var lastRounds = 0;
      session.addListener(() {
        if (session.rounds.length != lastRounds) {
          lastRounds = session.rounds.length;
          debugPrint('##### $id 第 $lastRounds 輪');
        }
      });
      final caseWatch = Stopwatch()..start();
      await session.start();
      // 紀錄是排隊寫進檔案的：等最後幾段（結果、統計）寫完。
      final file = await session.log.file();
      final row = {
        'id': id,
        'description': description,
        'depth': session.depth.name,
        'outcome': session.outcome?.name,
        'failure': session.failure,
        'picks': [
          for (final pick in session.picks)
            {
              'name': pick.book.name,
              'author': pick.book.author,
              'origin': pick.book.originName,
              'reason': pick.reason,
            },
        ],
        'summary': session.summary,
        'tokens': session.tokens,
        'ms': caseWatch.elapsedMilliseconds,
        'stats': session.stats?.toMap(),
        'log': file?.path,
      };
      rows.add(row);
      debugPrint(
        '##### $id => ${row['outcome']} ${session.rounds.length} 輪 '
        '${(caseWatch.elapsedMilliseconds / 1000).round()} 秒 '
        '推薦 ${session.picks.map((p) => p.book.name).join('、')}'
        '${session.failure == null ? '' : '（${session.failure}）'}',
      );
      // 每件跑完就寫一次：整批中途停了，跑完的那幾件還在。
      File(out).writeAsStringSync(
        const JsonEncoder.withIndent('  ')
            .convert({'ms': watch.elapsedMilliseconds, 'items': rows}),
      );
      session.dispose();
    }

    await Future.wait([
      for (final item in cases) slots.withResource(() => runCase(item)),
    ]);
    debugPrint('##### 完整找書紀錄：$logs');
  }, timeout: const Timeout(Duration(hours: 3)));
}
