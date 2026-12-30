import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/lists/expandable_rows.dart';
import 'package:night_reader/shared/widgets/lists/later_row.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/glass/glass_segmented.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/core/ai_find/ai_find_avoid.dart';
import 'package:night_reader/core/ai_find/ai_find_library.dart';
import 'package:night_reader/core/ai_find/ai_find_prompt.dart';
import 'package:night_reader/core/ai_find/ai_find_privacy.dart';
import 'package:night_reader/core/ai_find/ai_find_session.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/ai_repair/ai_task_preference.dart';
import 'package:night_reader/core/models/search/ai_find_record.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/background_work/paused_work_file.dart';
import 'package:night_reader/features/search/ai_find/ai_find_page.dart';
import 'package:night_reader/features/search/ai_find/ai_find_run.dart';
import 'package:night_reader/features/search/models/search_scope.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../../support/ai_logs.dart';
import '../../../support/text_layout.dart' show loadMixedWidthFont;

SearchBook _book(String name) => SearchBook(
  bookUrl: 'https://a.test/$name',
  name: name,
  author: '作者',
  origin: 'https://a.test',
  originName: 'A 站',
  wordCount: '120萬字',
  kind: '玄幻',
);

class _Library implements AiFindLibrary {
  @override
  final Set<String> secrets = {};

  @override
  Future<void> learnSecrets(Iterable<String> origins) async {}

  @override
  Future<AiFindSearchResult> search(
    String keyword,
    BookSourceKind kind,
    CancelToken cancelToken,
  ) async =>
      (books: [_book('獵影人')], tiers: [1], sources: 2, failed: 0, pending: 0);

  @override
  Future<Book> detail(SearchBook book, CancelToken cancelToken) async =>
      Book(name: book.name, author: '作者', intro: '穿越後獵影');

  @override
  Future<AiFindChapter> chapter(
    SearchBook book,
    int number,
    CancelToken cancelToken,
  ) async => (title: '第一章', text: '正文', number: 1, total: 1);

  @override
  Future<List<AiFindExploreSource>> exploreSources() async => const [];

  @override
  Future<List<String>> exploreCategories(
    AiFindExploreSource source,
    CancelToken cancelToken,
  ) async => const [];

  @override
  Future<List<SearchBook>> exploreBooks(
    AiFindExploreSource source,
    int category,
    int page,
    CancelToken cancelToken,
  ) async => const [];

  @override
  Future<AiFindWorkNames?> workNames(
    String name,
    CancelToken cancelToken,
  ) async => name == '鐵鋸人'
      ? (
          title: '鐵鋸人',
          names: {'台灣': '鐵鋸人', '中國大陸': '钢锯人'},
          aliases: ['鋼鋸人', 'Sawblade Man'],
          intro: '《鐵鋸人》是由日本漫畫家黑川樹所創作的黑暗奇幻少年漫畫。',
          others: ['鐵鋸人角色列表'],
        )
      : null;

  @override
  Future<List<AiFindShelfEntry>> shelf() async => const [];
}

/// 結果一看得到就怎麼捲。
enum _Scroll { some, end, flick }

/// 搜到 [names] 這幾本。
class _ManyBooks extends _Library {
  _ManyBooks(this.names);

  final List<String> names;

  @override
  Future<AiFindSearchResult> search(
    String keyword,
    BookSourceKind kind,
    CancelToken cancelToken,
  ) async => (
    books: [for (final name in names) _book(name)..author = '作者${name[0]}'],
    tiers: [for (final _ in names) 1],
    sources: 2,
    failed: 0,
    pending: 0,
  );
}

AiReply _call(String name, Map<String, Object?> args) => AiReply(
  content: '',
  toolCalls: [AiToolCall(id: 'c', name: name, arguments: jsonEncode(args))],
  reasoning: '',
  usage: (prompt: 30000, cached: 0, completion: 2000, reasoning: 0),
  firstData: Duration.zero,
);

/// 交出頭 [count] 本。
AiReply _submit(int count, String Function(int i) reason) => _call('submit', {
  'books': [
    for (var i = 1; i <= count; i++) {'book': 'b$i', 'reason': reason(i)},
  ],
  'summary': '這幾本都合。',
});

String _mixedReason(int i) => switch (i % 3) {
  0 => '題材相符，讀起來也合。' * 8,
  1 => '題材相符。',
  _ => _englishReason(4),
};

String _englishReason(int times) =>
    'It fits what you asked for and reads well. ' * times;

/// 整段中文，剛好 [length] 個字。
String _chineseReason(int length) {
  const text = '主角從漁村出發，一路往南尋找失散的家人，節奏舒緩但每一章都有新的線索。';
  return (text * (length ~/ text.length + 1)).substring(0, length);
}

/// 最後兩個各由好幾個碼組成，看起來都是一個字。
String _emojiReason(int times) => '😀🎉📚👍🏽👨‍👩‍👧' * times * 3;

/// 存在記憶體裡的暫停存檔（元件測試的假時間裡不碰真的檔案）。
class _MemoryFile extends PausedWorkFile {
  _MemoryFile([this.text]) : super('ai_find');
  String? text;
  bool closed = false;

  @override
  bool get isClosed => closed;

  @override
  PausedWorkFile fresh() => _MemoryFile();

  @override
  Future<String?> read() async => text;

  @override
  void saveLater(String Function() encode) {
    if (!closed) text = encode();
  }

  /// 給了時寫完要等它（手機存檔慢）。
  Completer<void>? writing;

  @override
  Future<void> flush() async => writing?.future;

  @override
  Future<void> close() async {
    closed = true;
    text = null;
  }
}

/// 收到取消才回來的假 AI 回覆（暫停、結束時正在等 AI）。
Future<AiReply> _untilCancelled(CancelToken token) async {
  await token.whenCancel;
  throw DioException.requestCancelled(
    requestOptions: RequestOptions(),
    reason: '已取消',
  );
}

class _Platform implements BackgroundWorkPlatform {
  @override
  Future<bool> show(BackgroundWorkStatus status) async => true;
  @override
  Future<void> hide() async {}
  @override
  set onAction(void Function(String action)? handler) {}
}

/// 等 [done]：找書在假時間裡開始，計時器要 pump 才走、寫紀錄檔要真的時間，
/// 輪流給（進行中那一輪的圖示一直轉，pumpAndSettle 等不到停）。假時間最多走
/// 200 次 50ms；之後只給真的時間（pump 不再推進假時間），最多 10 秒：CI 機器忙時
/// 寫檔會超過 200 次 5ms 的真實時間。
Future<void> settle(WidgetTester tester, bool Function() done) async {
  final real = Stopwatch()..start();
  for (var i = 0; !done() && real.elapsed < const Duration(seconds: 10); i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 5)),
    );
    await tester.pump(
      i < 200 ? const Duration(milliseconds: 50) : Duration.zero,
    );
  }
  expect(done(), isTrue);
}

/// 還沒建好的列：[LaterRow] 還在佔位。
List<RenderBox> _unbuilt() => [
  for (final row in find.byType(LaterRow, skipOffstage: false).evaluate())
    if (row.renderObject case final RenderBox box
        when box.hasSize && _isHolder(row))
      box,
];

bool _isHolder(Element row) {
  Widget? child;
  row.visitChildElements((element) => child = element.widget);
  return child is SizedBox;
}

/// 還沒建好、上緣卻已經露在 [bottom] 之上的列，露出多高。
double _blank(WidgetTester tester, double bottom) {
  var blank = 0.0;
  for (final box in _unbuilt()) {
    final top = box.localToGlobal(Offset.zero).dy;
    blank += (math.min(bottom, top + box.size.height) - math.max(0, top)).clamp(
      0,
      double.infinity,
    );
  }
  return blank;
}

void main() {
  setUp(() => AiAgentKnobs.debugResendDelay = Duration.zero);
  tearDown(() => AiAgentKnobs.debugResendDelay = null);
  late AiLogs logs;

  setUp(() => logs = useAiLogs());

  Future<SharedPreferences> prefs({bool service = true}) async {
    SharedPreferences.setMockInitialValues({
      if (service)
        AiRepairSettings.serviceKey:
            '{"baseUrl":"https://ai.example/v1","apiKey":"k","model":"m"}',
    });
    return SharedPreferences.getInstance();
  }

  Future<void> show(WidgetTester tester, Widget page) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
        home: page,
      ),
    );
    await tester.pumpAndSettle();
  }

  // ADR 0060：AI 找書照搜尋頁的範圍。從「在此書源中搜尋」進來時範圍只有
  // 那一個書源（不存進設定），不能改用存著的範圍。
  testWidgets('找書偏好存下次、可以清空，不動這次的描述', (tester) async {
    final settings = await prefs();
    await show(tester, AiFindPage(prefs: settings));
    await tester.enterText(find.byType(TextField), '推理小說');
    await tester.pumpAndSettle();
    await tester.tap(find.text('找書偏好'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '  偏好已完結  ');
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    expect(settings.getString(AiTaskPreference.find.key), '偏好已完結');
    await tester.pumpWidget(const SizedBox.shrink());
    await show(tester, AiFindPage(prefs: settings));
    expect(find.text('偏好已完結'), findsOneWidget);
    expect(find.text('推理小說'), findsOneWidget);
    await tester.tap(find.text('找書偏好'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '');
    await tester.pumpAndSettle();
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    expect(settings.getString(AiTaskPreference.find.key), isNull);
    expect(find.text('偏好已完結'), findsNothing);
  });

  testWidgets('服務要求等很久：暫停的那一列寫出幾點可以再試，不顯示服務的原話', (tester) async {
    final file = _MemoryFile();
    final log = logs.find('穿越');
    late AiFindRun run;
    var asked = 0;
    await show(
      tester,
      AiFindPage(
        prefs: await prefs(),
        startRun:
            ({
              required description,
              required depth,
              required count,
              required avoid,
              required preference,
              required service,
              required scope,
            }) => run = AiFindRun(
              AiFindSession(
                description: description,
                depth: depth,
                serviceLabel: 'ai.example · m',
                library: _Library(),
                log: log,
                ask: (_, _) async {
                  if (asked++ == 0) return _call('search', {'keyword': '穿越'});
                  throw const AiServiceException(
                    '合成帳戶說明',
                    retryable: true,
                    retryAfter: Duration(hours: 1),
                  );
                },
              ),
              save: (_) async {},
              progress: file,
              work: BackgroundWork(platform: _Platform()),
              reopen: (progress, log) async => AiFindSession.restore(
                progress,
                library: (_) => _Library(),
                log: log,
                ask: (_, _) async => throw StateError('不該再問'),
              ),
            ),
      ),
    );
    await tester.enterText(find.byType(TextField), '穿越');
    await tester.pumpAndSettle();
    await tester.tap(find.text('開始找書'));
    await tester.pump();
    await settle(tester, () => run.canResume);
    await tester.pumpAndSettle();

    expect(find.textContaining('後再試，到時再繼續，或先換別的服務'), findsOneWidget);
    expect(find.textContaining('合成帳戶說明'), findsNothing);
    expect(file.text, isNot(contains('合成帳戶說明')));
    expect(asked, 2, reason: '要等很久的不自動補送');
    await tester.tap(find.text('結束'));
    await settle(tester, () => run.isFinished);
    await logs.leave(tester);
  });

  testWidgets('服務中斷繼續，交件後可補條件；換服務取消不送，確認才接著找，原報告保留', (tester) async {
    final settings = await prefs();
    await settings.setString(AiTaskPreference.find.key, '需要已完結');
    final saved = <AiFindRecord>[];
    final file = _MemoryFile();
    final work = BackgroundWork(platform: _Platform());
    final sent = <List<AiMessage>>[];
    late AiFindRun run;
    var changed = false;
    await show(
      tester,
      AiFindPage(
        prefs: settings,
        startRun:
            ({
              required description,
              required depth,
              required count,
              required avoid,
              required preference,
              required service,
              required scope,
            }) {
              expect(preference, '需要已完結');
              return run = AiFindRun(
                AiFindSession(
                  description: description,
                  depth: depth,
                  preference: preference,
                  serviceLabel: 'ai.example · m',
                  library: _Library(),
                  log: logs.find(description),
                  ask: (messages, _) async {
                    sent.add([...messages]);
                    if (sent.length == 1) {
                      return _call('search', {'keyword': '穿越'});
                    }
                    throw const AiServiceException('服務暫時連不上', retryable: true);
                  },
                ),
                save: (record) async => saved.add(record),
                progress: file,
                work: work,
                reopen: (progress, log) async => AiFindSession.restore(
                  progress,
                  library: (_) => _Library(),
                  log: log ?? logs.find('補充'),
                  serviceLabel: changed ? 'new.example · m' : 'ai.example · m',
                  ask: (messages, _) async {
                    sent.add([...messages]);
                    return _call('submit', {
                      'books': [],
                      'summary': changed ? '再次找完' : '第一份推薦',
                    });
                  },
                ),
              );
            },
      ),
    );
    await tester.enterText(find.byType(TextField), '穿越');
    await tester.pumpAndSettle();
    await tester.tap(find.text('開始找書'));
    await tester.pump();
    await settle(tester, () => run.canResume);
    await tester.pumpAndSettle();
    expect(file.text, isNotNull);
    expect(work.isBusy, isFalse);
    expect(saved, isEmpty);
    expect(find.text('已暫停'), findsOneWidget);
    expect(find.textContaining('AI 服務中斷'), findsOneWidget);
    expect(find.text('補充條件'), findsNothing);
    final tag = run.session.conversationId;
    await tester.tap(find.text('繼續'));
    await settle(tester, () => run.isFinished);
    await tester.pumpAndSettle();
    expect(run.session.conversationId, tag);
    // 斷線時同一輪補送一次，按「繼續」又問一次，三次問的都一樣。
    expect(sent[2].last.content, sent[1].last.content);
    expect(sent[3].last.content, sent[1].last.content);
    expect(file.closed, isTrue);
    expect(saved.single.description, '穿越');
    expect(find.text('第一份推薦'), findsOneWidget);
    changed = true;
    Future<void> askAgain() async {
      await tester.tap(find.text('補充條件'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField).last, '找短篇');
      await tester.pumpAndSettle();
      await tester.tap(find.text('接著找'));
      await tester.pumpAndSettle();
      expect(find.textContaining('new.example'), findsOneWidget);
    }

    await askAgain();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(sent, hasLength(4));
    expect(saved, hasLength(1));
    expect(find.text('第一份推薦'), findsOneWidget);
    await askAgain();
    await tester.tap(find.text('繼續'));
    await settle(tester, () => saved.length == 2 && run.isFinished);
    await tester.pumpAndSettle();
    expect(sent.last.last.content, contains('找短篇'));
    expect(sent.last[1].content, contains('需要已完結'));
    expect(run.session.conversationId, isNot(tag));
    expect(saved.first.id, isNot(saved.last.id));
    expect(saved.first.description, '穿越');
    expect(saved.last.description, '穿越\n補充：找短篇');
    expect(saved.last.rounds, 1);
    expect(saved.first.rounds, 2);
    expect(find.text('再次找完'), findsOneWidget);
    expect(work.isBusy, isFalse);
    await logs.leave(tester);
  });

  testWidgets('寫了描述、選了深度就退出：回來還在，開始找書送出後才清掉', (tester) async {
    final settings = await prefs();
    await show(tester, AiFindPage(prefs: settings));
    await tester.enterText(find.byType(TextField), '爽文、穿越');
    await tester.pump();
    await tester.tap(find.text('深入'));
    await tester.pumpAndSettle();

    // 退出再進來（返回、被系統收掉都一樣）。
    await tester.pumpWidget(const SizedBox.shrink());
    await show(tester, AiFindPage(prefs: settings));
    expect(find.text('爽文、穿越'), findsOneWidget);
    expect(
      tester
          .widget<GlassSegmented<AiFindDepth>>(
            find.byType(GlassSegmented<AiFindDepth>),
          )
          .selected,
      AiFindDepth.deep,
    );

    // 全部清空就是沒有草稿。
    await tester.enterText(find.byType(TextField), '');
    await tester.pumpAndSettle();
    expect(settings.getString(aiFindDescriptionKey), isNull);
  });

  testWidgets('開始找書送出後，描述草稿清掉；深度停在上次選的', (tester) async {
    final settings = await prefs();
    await show(
      tester,
      AiFindPage(
        prefs: settings,
        startRun:
            ({
              required description,
              required depth,
              required count,
              required avoid,
              required preference,
              required service,
              required scope,
            }) => AiFindRun(
              AiFindSession(
                description: description,
                depth: depth,
                library: _Library(),
                ask: (_, _) async =>
                    _call('submit', {'books': <Object>[], 'summary': '沒有'}),
                log: logs.find(description),
              ),
              save: (_) async {},
              progress: _MemoryFile(),
              work: BackgroundWork(platform: _Platform()),
            ),
      ),
    );
    await tester.enterText(find.byType(TextField), '穿越');
    await tester.pump();
    await tester.tap(find.text('深入'));
    await tester.pumpAndSettle();
    expect(settings.getString(aiFindDescriptionKey), '穿越');
    expect(settings.getString(aiFindDepthKey), 'deep', reason: '一選就存');

    await tester.tap(find.text('開始找書'));
    await tester.pump();
    await tester.pump();
    expect(settings.getString(aiFindDescriptionKey), isNull);
    expect(settings.getString(aiFindDepthKey), 'deep');
    await tester.pumpWidget(const SizedBox.shrink());
    await logs.leave(tester);
  });

  testWidgets('the result can be closed only once it is kept', (tester) async {
    final saving = Completer<void>();
    late AiFindRun run;
    await show(
      tester,
      AiFindPage(
        prefs: await prefs(),
        startRun:
            ({
              required description,
              required depth,
              required count,
              required avoid,
              required preference,
              required service,
              required scope,
            }) => run = AiFindRun(
              AiFindSession(
                description: description,
                depth: depth,
                library: _Library(),
                ask: (_, _) async =>
                    _call('submit', {'books': <Object>[], 'summary': '沒有'}),
                log: logs.find(description),
              ),
              save: (_) => saving.future,
              progress: _MemoryFile(),
              work: BackgroundWork(platform: _Platform()),
            ),
      ),
    );
    await tester.enterText(find.byType(TextField), '穿越');
    await tester.pump();
    await tester.tap(find.text('開始找書'));
    await settle(tester, () => find.text('完成').evaluate().isNotEmpty);
    await tester.pumpAndSettle();
    GroupedRow done() => tester.widget<GroupedRow>(
      find.ancestor(of: find.text('完成'), matching: find.byType(GroupedRow)),
    );
    expect(run.isFinished, isFalse);
    expect(done().enabled, isFalse);

    saving.complete();
    await tester.pumpAndSettle();
    expect(run.isFinished, isTrue);
    expect(done().enabled, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await logs.leave(tester);
  });

  testWidgets('starting from a page that searches one source uses that '
      'source, not the saved scope', (tester) async {
    final settings = await prefs();
    await settings.setString('search_scope', '乙::https://b.example');
    String? started;
    await show(
      tester,
      AiFindPage(
        prefs: settings,
        scope: SearchScope('甲::https://a.example'),
        startRun:
            ({
              required description,
              required depth,
              required count,
              required avoid,
              required preference,
              required service,
              required scope,
            }) {
              started = scope.toString();
              final session = AiFindSession(
                description: description,
                depth: depth,
                library: _Library(),
                ask: (_, _) async =>
                    _call('submit', {'books': <Object>[], 'summary': '沒有'}),
                log: logs.find(description),
              );
              return AiFindRun(
                session,
                save: (_) async {},
                progress: _MemoryFile(),
                work: BackgroundWork(platform: _Platform()),
              );
            },
      ),
    );
    await tester.enterText(find.byType(TextField), '穿越');
    await tester.pumpAndSettle();
    await tester.tap(find.text('開始找書'));
    await tester.pumpAndSettle();

    expect(started, '甲::https://a.example');
    await logs.leave(tester);
  });

  testWidgets('typing a wish and starting runs the find with the chosen '
      'depth, then shows the picks, the explanation and a saved report', (
    tester,
  ) async {
    final settings = await prefs();
    ({String description, AiFindDepth depth})? started;
    late AiFindSession session;
    late AiFindRun run;
    final saved = <AiFindRecord>[];
    await show(
      tester,
      AiFindPage(
        prefs: settings,
        startRun:
            ({
              required description,
              required depth,
              required count,
              required avoid,
              required preference,
              required service,
              required scope,
            }) {
              started = (description: description, depth: depth);
              final replies = [
                _call('search', {'keyword': '穿越'}),
                _call('detail', {'book': 'b1'}),
                _call('read', {'book': 'b1'}),
                _call('submit', {
                  'books': [
                    {'book': 'b1', 'reason': '穿越後獵影，節奏快'},
                  ],
                  'summary': '搜了穿越，讀過第一章',
                }),
              ];
              session = AiFindSession(
                description: description,
                depth: depth,
                library: _Library(),
                ask: (_, _) async => replies.removeAt(0),
                serviceLabel: 'ai.example · m',
                log: logs.find(description),
              );
              return run = AiFindRun(
                session,
                save: (record) async => saved.add(record),
                progress: _MemoryFile(),
                work: BackgroundWork(platform: _Platform()),
              );
            },
      ),
    );
    // 送到哪個服務是卡片裡的一列（ADR 0076）。
    expect(find.widgetWithText(GroupedRow, 'ai.example · m'), findsOneWidget);
    await tester.tap(find.text('開始找書'));
    await tester.pumpAndSettle();
    expect(started, isNull, reason: '沒打字時按不了');

    await tester.enterText(find.byType(TextField), '爽文、穿越');
    await tester.pump();
    await tester.tap(find.text('深入'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('開始找書'));
    await tester.pump();
    await tester.pump();
    await settle(tester, () => run.isFinished);
    // 下一格才換成結果，之後一格建一段：書、再來是說明，這時都還看不到。
    for (var i = 0; i < 4; i++) {
      await tester.pump();
    }

    expect(started, (description: '爽文、穿越', depth: AiFindDepth.deep));
    expect(settings.getString(aiFindDepthKey), 'deep', reason: '下次停在深入');
    expect(find.text('推薦 · 1'), findsOneWidget);
    expect(find.text('獵影人'), findsOneWidget);
    expect(find.text('穿越後獵影，節奏快'), findsOneWidget);
    expect(find.text('搜了穿越，讀過第一章'), findsOneWidget);
    expect(find.text('深度：深入 · 12.8 萬 token'), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);

    final record = saved.single;
    expect(record.id, session.id);
    expect(record.picks.single.book.name, '獵影人');
    await logs.leave(tester);
  });

  testWidgets('while it runs, the page shows what the AI is doing now and '
      'keeps the earlier rounds folded under 經過', (tester) async {
    final first = Completer<AiReply>();
    final hold = Completer<AiReply>();
    var asked = 0;
    late AiFindRun run;
    await show(
      tester,
      AiFindPage(
        prefs: await prefs(),
        startRun:
            ({
              required description,
              required depth,
              required count,
              required avoid,
              required preference,
              required service,
              required scope,
            }) => run = AiFindRun(
              AiFindSession(
                description: description,
                depth: depth,
                library: _Library(),
                ask: (_, _) async => ++asked == 1 ? first.future : hold.future,
                log: logs.find(description),
              ),
              save: (_) async {},
              progress: _MemoryFile(),
              work: BackgroundWork(platform: _Platform()),
            ),
      ),
    );
    await tester.enterText(find.byType(TextField), '穿越');
    await tester.pumpAndSettle();
    await tester.tap(find.text('開始找書'));
    await settle(tester, () => asked == 1);
    await tester.pump(const Duration(seconds: 1));
    double pauseTop() => tester.getTopLeft(find.text('暫停')).dy;
    final start = pauseTop();
    first.complete(_call('search', {'keyword': '穿越'}));
    await settle(tester, () => find.text('經過').evaluate().isNotEmpty);
    expect(pauseTop(), start, reason: '第一筆經過不能讓暫停直接跳到下一列');
    await tester.pump(AppMotion.sheetIn ~/ 2);
    final midway = pauseTop();
    await tester.pump(AppMotion.sheetIn);
    expect(midway, inExclusiveRange(start, pauseTop()));
    await settle(tester, () => asked >= 2);
    await tester.pump();

    expect(find.text('想下一步…'), findsOneWidget);
    expect(find.text('經過'), findsOneWidget);
    expect(find.text('1 步'), findsOneWidget);
    expect(find.text('搜尋「穿越」小說，找到 1 本'), findsNothing, reason: '預設收起');
    expect(find.textContaining('輪'), findsNothing);
    expect(find.text('3.2 萬 token'), findsOneWidget);

    await tester.tap(find.text('經過'));
    await tester.pump();
    expect(find.text('搜尋「穿越」小說，找到 1 本'), findsOneWidget);

    run.session.stop();
    hold.complete(_call('submit', {'books': [], 'summary': ''}));
    await settle(tester, () => run.isFinished);
    await logs.leave(tester);
  });

  testWidgets('under the depth switch, a row opens a panel saying how far '
      'each depth checks a book', (tester) async {
    await show(tester, AiFindPage(prefs: await prefs()));
    // 說明不放在畫面上（ADR 0076）。
    expect(find.text('每本都去看詳情（簡介、分類、字數）再推薦'), findsNothing);

    await tester.tap(find.text('深度的差別'));
    await tester.pumpAndSettle();
    // 三種深度各一段，寫每本查到哪裡。
    for (final heading in ['快速', '一般', '深入']) {
      expect(
        find.descendant(
          of: find.byType(AppBottomSheet),
          matching: find.text(heading),
        ),
        findsOneWidget,
      );
    }
    expect(find.text('從搜尋結果的書名、字數與簡介開頭挑'), findsOneWidget);
    expect(find.text('每本都去看詳情（簡介、分類、字數）再推薦'), findsOneWidget);
    expect(find.text('小說再讀第一章與最後一章，看是不是太監'), findsOneWidget);

    await tester.tap(find.byTooltip('關閉'));
    await tester.pumpAndSettle();
    expect(find.byType(AppBottomSheet), findsNothing);
    expect(find.text('深度的差別'), findsOneWidget);
  });

  testWidgets('the book count and the avoid list: the rows sum them up, the '
      'count takes 1 to 30, the list page adds, edits and deletes, and '
      'starting sends both', (tester) async {
    final settings = await prefs();
    List<String>? sent;
    int? sentCount;
    late AiFindRun run;
    await show(
      tester,
      AiFindPage(
        prefs: settings,
        startRun:
            ({
              required description,
              required depth,
              required count,
              required avoid,
              required preference,
              required service,
              required scope,
            }) {
              sent = avoid;
              sentCount = count;
              final replies = [
                _call('submit', {'books': <Object?>[], 'summary': '沒找到'}),
              ];
              return run = AiFindRun(
                AiFindSession(
                  description: description,
                  depth: depth,
                  count: count,
                  avoid: avoid,
                  library: _Library(),
                  ask: (_, _) async => replies.removeAt(0),
                  log: logs.find(description),
                ),
                save: (_) async {},
                progress: _MemoryFile(),
                work: BackgroundWork(platform: _Platform()),
              );
            },
      ),
    );
    expect(find.text('沒有'), findsOneWidget);
    expect(find.text('10 本'), findsOneWidget, reason: '預設找 10 本');

    await tester.tap(find.text('本數'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).last, '31');
    await tester.pump();
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    expect(find.text('請輸入 1 到 30'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, '5');
    await tester.pump();
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    expect(find.text('5 本'), findsOneWidget);

    Future<void> type(String text) async {
      await tester.tap(find.text('新增'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), text);
      await tester.pump();
      await tester.tap(find.text('確定'));
      await tester.pumpAndSettle();
    }

    await tester.tap(find.text('不想看的'));
    await tester.pumpAndSettle();
    await type('女頻、後宮');
    await type('無限流，後宮');
    expect(AiFindAvoid.read(settings), [
      '女頻',
      '後宮',
      '無限流',
    ], reason: '頓號、逗號分開是幾項，已有的不重複加');

    await tester.tap(find.text('無限流'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '系統文');
    await tester.pump();
    await tester.tap(find.text('確定'));
    await tester.pumpAndSettle();
    expect(AiFindAvoid.read(settings), ['女頻', '後宮', '系統文']);

    await tester.drag(find.text('後宮'), const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(AiFindAvoid.read(settings), ['女頻', '系統文'], reason: '往左滑刪除');

    Navigator.of(tester.element(find.text('女頻'))).pop();
    await tester.pumpAndSettle();
    expect(find.text('2 項'), findsOneWidget);

    await tester.enterText(find.byType(TextField), '爽文');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('開始找書'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('開始找書'));
    await tester.pump();
    await tester.pump();
    await settle(tester, () => run.isFinished);
    expect(sent, ['女頻', '系統文']);
    expect(sentCount, 5);
    expect(settings.getInt(aiFindCountKey), 5, reason: '下次停在 5 本');
    await tester.pumpWidget(const SizedBox.shrink());
    // 點別處收起的「復原」還在合併時窗裡，等它到期。
    await tester.pump(AppNotice.duration);
    await logs.leave(tester);
  });

  // 從這一頁進 AI 服務設定改了服務，返回時「送到」就是新的（頁面一關上
  // 就讀，設定頁要等返回動畫播完才拆掉）。
  testWidgets('changing the service in the settings shows the new one on '
      'coming back', (tester) async {
    await show(tester, AiFindPage(prefs: await prefs()));
    expect(find.widgetWithText(GroupedRow, 'ai.example · m'), findsOneWidget);

    await tester.tap(find.byType(GlassMenuButton<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('AI 服務設定'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.widgetWithText(TextField, 'https://ai.example/v1'),
      'https://other.example/v1',
    );
    await tester.state<NavigatorState>(find.byType(Navigator)).maybePop();
    await tester.pumpAndSettle();

    expect(
      find.widgetWithText(GroupedRow, 'other.example · m'),
      findsOneWidget,
    );
  });

  testWidgets('starting without an AI service asks to set one up', (
    tester,
  ) async {
    var started = false;
    await show(
      tester,
      AiFindPage(
        prefs: await prefs(service: false),
        startRun:
            ({
              required description,
              required depth,
              required count,
              required avoid,
              required preference,
              required service,
              required scope,
            }) {
              started = true;
              throw StateError('不該開始');
            },
      ),
    );
    await tester.enterText(find.byType(TextField), '修仙');
    await tester.pumpAndSettle();
    await tester.tap(find.text('開始找書'));
    await tester.pumpAndSettle();
    expect(find.text('還沒設定 AI 服務。'), findsOneWidget);
    expect(find.text('設定 AI 服務'), findsOneWidget);
    expect(started, isFalse);
  });

  testWidgets('a past find shows its report without the done button; one that '
      'did not finish says why', (tester) async {
    final shown = AiFindRecord(
      id: 'x',
      description: '修仙，完結',
      depth: 'normal',
      createdAt: 0,
      outcome: AiFindOutcome.found,
      summary: '搜了修仙',
      picks: [(book: _book('山野修行傳'), reason: '完結的修仙')],
      rounds: 9,
      tokens: 213000,
    );
    await show(tester, AiFindPage(prefs: await prefs(), record: shown));
    expect(find.text('深度：一般 · 21.3 萬 token'), findsOneWidget);
    expect(find.text('山野修行傳'), findsOneWidget);
    expect(find.text('完成'), findsNothing);
    expect(find.text('補充條件'), findsNothing);

    await show(
      tester,
      AiFindPage(
        prefs: await prefs(),
        record: AiFindRecord(
          id: 'y',
          description: '無限流',
          depth: 'quick',
          createdAt: 0,
          outcome: AiFindOutcome.unfinished,
          failure: '沒有結果：用完 36 輪還沒交出',
        ),
      ),
    );
    expect(find.text('沒有找完'), findsOneWidget);
    expect(find.text('沒有結果：用完 36 輪還沒交出'), findsOneWidget);
  });

  testWidgets('拉開「看過沒推薦」時先建前幾本、之後一格兩本', (tester) async {
    await show(
      tester,
      AiFindPage(
        prefs: await prefs(),
        record: AiFindRecord(
          id: 'x',
          description: '修仙',
          depth: 'normal',
          createdAt: 0,
          outcome: AiFindOutcome.found,
          passed: [
            for (var i = 0; i < 30; i++) (book: _book('書$i'), reason: '不合'),
          ],
        ),
      ),
    );
    final books = find.textContaining(RegExp(r'^書\d+$'), skipOffstage: false);
    await tester.tap(find.text('看過沒推薦'));
    await tester.pump();
    var built = books.evaluate().length;
    expect(built, 5);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      final now = books.evaluate().length;
      expect(now - built, lessThanOrEqualTo(2));
      built = now;
    }
    await tester.pumpAndSettle();
    expect(books.evaluate().length, 30);
  });

  for (final interval in [8, 16, 33, 50, 120]) {
    testWidgets('拉開「看過沒推薦」，每格隔 $interval 毫秒時露出來的書都已建好', (tester) async {
      tester.view
        ..physicalSize = const Size(393, 1200)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await show(
        tester,
        AiFindPage(
          prefs: await prefs(),
          record: AiFindRecord(
            id: 'x',
            description: '修仙',
            depth: 'normal',
            createdAt: 0,
            outcome: AiFindOutcome.found,
            passed: [
              for (var i = 0; i < 30; i++) (book: _book('書$i'), reason: '不合'),
            ],
          ),
        ),
      );
      await tester.tap(find.text('看過沒推薦'));
      await tester.pump();
      final card = find.ancestor(
        of: find.text('看過沒推薦'),
        matching: find.byType(GroupedSection),
      );
      final seen = <double>[];
      for (var at = 0; at < 600; at += interval) {
        await tester.pump(Duration(milliseconds: interval));
        final bottom = tester.getBottomLeft(card).dy;
        seen.add(_blank(tester, math.min(1200, bottom)));
      }
      expect(seen, everyElement(0), reason: '每格露出但沒內容的高度');
      await tester.pumpAndSettle();
    });
  }

  /// 找完、交出 [count] 本的那一刻；理由長短不一，有的整段英文。[again] 是
  /// 補充條件送出後 AI 的回覆。[saved] 是存成過去的找書要等多久。
  Future<AiFindRun> finishFind(
    WidgetTester tester,
    int count, {
    String Function(int i) reason = _mixedReason,
    Completer<AiReply>? again,
    Future<void>? saved,
    double height = 900,
  }) async {
    tester.view
      ..physicalSize = Size(393, height)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final names = [
      for (var i = 0; i < count; i++)
        '${String.fromCharCode('一'.codeUnitAt(0) + i * 7)}山錄',
    ];
    final submitted = Completer<AiReply>();
    var asked = 0;
    late AiFindRun run;
    await show(
      tester,
      AiFindPage(
        prefs: await prefs(),
        startRun:
            ({
              required description,
              required depth,
              required count,
              required avoid,
              required preference,
              required service,
              required scope,
            }) => run = AiFindRun(
              reopen: again == null
                  ? null
                  : (progress, log) async => AiFindSession.restore(
                      progress,
                      library: (_) => _ManyBooks(names),
                      log: log ?? logs.find('補充'),
                      ask: (_, _) => again.future,
                    ),
              AiFindSession(
                description: description,
                depth: AiFindDepth.quick,
                count: names.length,
                library: _ManyBooks(names),
                ask: (_, _) async => ++asked == 1
                    ? _call('search', {'keyword': '山'})
                    : submitted.future,
                log: logs.find(description),
              ),
              save: (_) => saved ?? Future.value(),
              progress: _MemoryFile(),
              work: BackgroundWork(platform: _Platform()),
            ),
      ),
    );
    await tester.enterText(find.byType(TextField), '穿越');
    await tester.pumpAndSettle();
    await tester.tap(find.text('開始找書'));
    await settle(tester, () => asked == 2);
    await tester.pump(const Duration(seconds: 1));
    submitted.complete(_submit(count, reason));
    return run;
  }

  final foundBooks = find.textContaining('山錄', skipOffstage: false);

  /// 結果淡入到多不透明；還沒換上，或先畫好、還看不出來（255 分之 1）時是 0。
  double arrivedOpacity(WidgetTester tester) {
    if (foundBooks.evaluate().isEmpty) return 0;
    final opacity = tester
        .widgetList<FadeTransition>(
          find.ancestor(
            of: foundBooks.first,
            matching: find.byType(FadeTransition),
          ),
        )
        .map((fade) => fade.opacity.value)
        .reduce(math.min);
    return opacity <= 1 / 255 ? 0 : opacity;
  }

  for (final (name, count, scroll) in <(String, int, _Scroll?)>[
    ('1 本，不動', 1, null),
    ('5 本，不動', 5, null),
    ('10 本，不動', 10, null),
    ('30 本，捲 600 點', 30, _Scroll.some),
    ('30 本，捲到底', 30, _Scroll.end),
    ('30 本，手指甩', 30, _Scroll.flick),
  ]) {
    testWidgets('找完時推薦的書一格建一本，看得到的都已建好：$name', (tester) async {
      for (final interval in [8, 16, 33, 50, 120]) {
        final run = await finishFind(tester, count);
        final position = tester
            .state<ScrollableState>(
              find
                  .descendant(
                    of: find.byType(AiFindPage),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position;
        final seen = <double>[];
        var built = 0;
        TestGesture? finger;
        var moves = 0;
        for (var i = 0; i < 60; i++) {
          final shown = arrivedOpacity(tester) > 0;
          if (shown) {
            switch (scroll) {
              case _Scroll.some when moves++ == 0:
                position.jumpTo(600);
              case _Scroll.end when moves++ < 40:
                position.jumpTo(position.maxScrollExtent);
              case _Scroll.flick when moves < 3:
                finger ??= await tester.startGesture(const Offset(200, 850));
                await finger.moveBy(
                  // 一格捲過好幾本：放手後照慣性捲時，一格建一本跟不上。
                  const Offset(0, -400),
                  timeStamp: Duration(milliseconds: interval * ++moves),
                );
                if (moves == 3) {
                  await finger.up(
                    timeStamp: Duration(milliseconds: interval * moves),
                  );
                }
              case _:
            }
          }
          await tester.pump(Duration(milliseconds: interval));
          final now = foundBooks.evaluate().length;
          if (interval == 8 && scroll == null) {
            expect(now - built, lessThanOrEqualTo(1));
          }
          built = now;
          seen.add(arrivedOpacity(tester) == 0 ? 0 : _blank(tester, 900));
        }
        expect(run.isFinished, isTrue);
        expect(built, count);
        if (scroll != null) expect(position.pixels, greaterThan(300));
        expect(seen, everyElement(0), reason: '每格隔 $interval 毫秒，看得到但沒內容的高度');
        await tester.pumpAndSettle();
        await logs.leave(tester);
      }
    });
  }

  testWidgets('後面的書一本本補上時，前面畫好的不跟著重畫', (tester) async {
    await finishFind(tester, 5);
    while (foundBooks.evaluate().isEmpty) {
      await tester.pump(const Duration(milliseconds: 8));
    }
    final first = tester.renderObject(foundBooks.first);
    var painted = 0;
    debugOnProfilePaint = (object) {
      if (identical(object, first)) painted++;
    };
    addTearDown(() => debugOnProfilePaint = null);
    while (foundBooks.evaluate().length < 5) {
      await tester.pump(const Duration(milliseconds: 8));
    }
    debugOnProfilePaint = null;
    expect(painted, 0);
    await tester.pumpAndSettle();
    await logs.leave(tester);
  });

  testWidgets('找完那一格照原樣畫、不重建，下一格才換成結果', (tester) async {
    final run = await finishFind(tester, 5);
    final built = <String>[];
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) =>
        built.add('${element.widget.runtimeType}');
    addTearDown(() => debugOnRebuildDirtyWidget = previous);
    while (run.session.outcome == null) {
      built.clear();
      await tester.pump(const Duration(milliseconds: 8));
    }
    debugOnRebuildDirtyWidget = previous;
    expect(built, contains('AiFindPage'));
    expect(built, isNot(contains('AiRunList')));
    expect(find.text('補充條件', skipOffstage: false), findsNothing);
    await tester.pump(const Duration(milliseconds: 8));
    expect(find.text('補充條件', skipOffstage: false), findsOneWidget);
    final books = <int>[];
    for (var i = 0; i < 7; i++) {
      books.add(foundBooks.evaluate().length);
      await tester.pump(const Duration(milliseconds: 8));
    }
    expect(books, [0, 0, 1, 2, 3, 4, 5], reason: '外框先畫，之後一格一本');
    await tester.pumpAndSettle();
    await logs.leave(tester);
  });

  testWidgets('結果淡入途中收尾才做完：整頁不重建，「補充條件」跟著變成能按', (tester) async {
    final saved = Completer<void>();
    final run = await finishFind(tester, 5, saved: saved.future);
    while (foundBooks.evaluate().isEmpty) {
      await tester.pump(const Duration(milliseconds: 8));
    }
    bool followUp() => tester
        .widget<GroupedRow>(
          find.ancestor(
            of: find.text('補充條件', skipOffstage: false),
            matching: find.byType(GroupedRow, skipOffstage: false),
          ),
        )
        .enabled;
    expect(run.isFinished, isFalse);
    expect(followUp(), isFalse);
    var pages = 0;
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) {
      if (element.widget is AiFindPage) pages++;
    };
    addTearDown(() => debugOnRebuildDirtyWidget = previous);
    saved.complete();
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 8));
    }
    debugOnRebuildDirtyWidget = previous;
    expect(run.isFinished, isTrue);
    expect(followUp(), isTrue);
    expect(pages, 0);
    await tester.pumpAndSettle();
    await logs.leave(tester);
  });

  testWidgets('結果淡入到一半按「補充條件」或離開頁面，不出錯，回來時都建好', (tester) async {
    for (final leave in [false, true]) {
      // 離開時後面的書還沒建完。
      await finishFind(tester, leave ? 30 : 5);
      while (arrivedOpacity(tester) == 0) {
        await tester.pump(const Duration(milliseconds: 8));
      }
      expect(arrivedOpacity(tester), lessThan(1));
      if (!leave) {
        final position = tester
            .state<ScrollableState>(
              find
                  .descendant(
                    of: find.byType(AiFindPage),
                    matching: find.byType(Scrollable),
                  )
                  .first,
            )
            .position;
        position.jumpTo(position.maxScrollExtent);
        await tester.pump(const Duration(milliseconds: 8));
        expect(arrivedOpacity(tester), lessThan(1));
        await tester.tap(find.text('補充條件'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('取消').last);
        await tester.pumpAndSettle();
        expect(foundBooks.evaluate().length, 5);
        expect(_blank(tester, 10000), 0);
      }
      // 離開後淡入還沒走完，往下走幾格不能再碰已經拆掉的頁面。
      await tester.pumpWidget(const SizedBox.shrink());
      for (var i = 0; i < 5; i++) {
        await tester.pump(const Duration(milliseconds: 8));
      }
      await logs.leave(tester);
    }
  });

  testWidgets('結果淡入到一半真的送出補充條件：照常接著找，新的結果都建好', (tester) async {
    final again = Completer<AiReply>();
    final run = await finishFind(tester, 5, again: again);
    while (arrivedOpacity(tester) == 0) {
      await tester.pump(const Duration(milliseconds: 8));
    }
    final position = tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(AiFindPage),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position;
    position.jumpTo(position.maxScrollExtent);
    await tester.pump(const Duration(milliseconds: 8));
    await tester.tap(find.text('補充條件'));
    await tester.pump(const Duration(milliseconds: 8));
    await tester.enterText(find.byType(TextField).last, '找短篇');
    await tester.pump(const Duration(milliseconds: 8));
    expect(arrivedOpacity(tester), lessThan(1), reason: '還在淡入');
    await tester.tap(find.text('接著找'));
    for (var i = 0; i < 10 && run.isFinished; i++) {
      await tester.pump(const Duration(milliseconds: 8));
    }
    expect(run.isFinished, isFalse, reason: '補充條件送出了');
    expect(arrivedOpacity(tester), lessThan(1), reason: '送出時仍在淡入');
    await settle(tester, () => foundBooks.evaluate().isEmpty);
    again.complete(_submit(5, _mixedReason));
    await settle(tester, () => run.isFinished);
    for (var i = 0; i < 60; i++) {
      await tester.pump(const Duration(milliseconds: 8));
      if (arrivedOpacity(tester) > 0) expect(_blank(tester, 900), 0);
    }
    await tester.pumpAndSettle();
    expect(foundBooks.evaluate().length, 5);
    expect(_blank(tester, 10000), 0);
    expect(find.textContaining('補充：找短篇'), findsOneWidget);
    await logs.leave(tester);
  });

  // 拉開途中每一格都會補露出來的；播完之後、後面的還沒建完就捲過去，只剩捲動
  // 那一刻能補，手機忙、一格隔得久時才碰得到。
  for (final (name, opened) in [
    ('拉開途中一路往下捲', false),
    ('拉開播完就捲到還沒建好的那幾本', true),
  ]) {
    testWidgets('「看過沒推薦」$name，露出來的書都已建好', (tester) async {
      var hurried = 0;
      for (final interval in [8, 16, 33, 50, 120]) {
        tester.view
          ..physicalSize = const Size(393, 900)
          ..devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await show(
          tester,
          AiFindPage(
            prefs: await prefs(),
            record: AiFindRecord(
              id: 'x',
              description: '修仙',
              depth: 'normal',
              createdAt: 0,
              outcome: AiFindOutcome.found,
              passed: [
                for (var i = 0; i < 60; i++)
                  (book: _book('書$i'), reason: '不合' * (i % 4 * 20 + 1)),
              ],
            ),
          ),
        );
        final position = tester
            .state<ScrollableState>(find.byType(Scrollable).first)
            .position;
        await tester.tap(find.text('看過沒推薦'));
        final seen = <double>[];
        final card = find.ancestor(
          of: find.text('看過沒推薦', skipOffstage: false),
          matching: find.byType(GroupedSection, skipOffstage: false),
        );
        // 播完後箭頭換成另一個不動的值，每次重新讀。
        bool revealed() =>
            tester
                .widget<ExpandChevron>(
                  find.byType(ExpandChevron, skipOffstage: false),
                )
                .turn!
                .value >=
            1;
        final frames = 40 + AppMotion.sheetIn.inMilliseconds ~/ interval;
        for (var i = 0; i < frames; i++) {
          await tester.pump(Duration(milliseconds: interval));
          final bottom = tester.getBottomLeft(card).dy;
          seen.add(_blank(tester, math.min(900, bottom)));
          if (!opened) {
            position.jumpTo(
              math.min(position.pixels + 300, position.maxScrollExtent),
            );
          } else if (revealed() && position.pixels == 0) {
            final waiting = _unbuilt();
            if (waiting.isEmpty) continue;
            hurried++;
            position.jumpTo(waiting.first.localToGlobal(Offset.zero).dy - 100);
          }
        }
        if (opened) {
          position.jumpTo(position.maxScrollExtent);
          await tester.pump();
          seen.add(_blank(tester, 900));
        }
        expect(position.pixels, greaterThan(400));
        expect(seen, everyElement(0), reason: '每格隔 $interval 毫秒');
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
      }
      if (opened) expect(hurried, greaterThan(0), reason: '捲的時候後面還沒建完');
    });
  }

  testWidgets('在這一頁找完後，上面推入別頁時報告不重建', (tester) async {
    late AiFindRun run;
    await show(
      tester,
      AiFindPage(
        prefs: await prefs(),
        startRun:
            ({
              required description,
              required depth,
              required count,
              required avoid,
              required preference,
              required service,
              required scope,
            }) => run = AiFindRun(
              AiFindSession(
                description: description,
                depth: depth,
                library: _Library(),
                ask: (_, _) async =>
                    _call('submit', {'books': [], 'summary': '沒找到想要的'}),
                log: logs.find(description),
              ),
              save: (_) async {},
              progress: _MemoryFile(),
              work: BackgroundWork(platform: _Platform()),
            ),
      ),
    );
    await tester.enterText(find.byType(TextField), '穿越');
    await tester.pumpAndSettle();
    await tester.tap(find.text('開始找書'));
    await settle(tester, () => run.isFinished);
    await tester.pumpAndSettle();
    expect(find.text('沒找到想要的'), findsOneWidget);

    final rebuilt = <Widget>[];
    final previous = debugOnRebuildDirtyWidget;
    debugOnRebuildDirtyWidget = (element, _) => rebuilt.add(element.widget);
    addTearDown(() => debugOnRebuildDirtyWidget = previous);
    unawaited(
      Navigator.of(tester.element(find.byType(AiFindPage)))
          .push(MaterialPageRoute<void>(builder: (_) => const Scaffold())),
    );
    await tester.pumpAndSettle();
    expect(rebuilt.whereType<AiFindPage>(), isEmpty);
    expect(rebuilt.whereType<GroupedSection>(), isEmpty);
    debugOnRebuildDirtyWidget = previous;
    await logs.leave(tester);
  });

  testWidgets('a report with no picks still lists the books it saw but did not '
      'recommend; collapsed by default, expands and opens details', (
    tester,
  ) async {
    final opened = <String>[];
    await show(
      tester,
      AiFindPage(
        prefs: await prefs(),
        record: AiFindRecord(
          id: 'x',
          description: '修仙，完結',
          depth: 'normal',
          createdAt: 0,
          outcome: AiFindOutcome.found,
          summary: '看過這些',
          passed: [
            (book: _book('誅仙'), reason: '文筆不合'),
            (book: _book('山野修行傳'), reason: '節奏太慢'),
          ],
        ),
        bookPage: (book) {
          final name = (book.book as SearchBook).name;
          opened.add(name);
          return Scaffold(body: Center(child: Text('詳情：$name')));
        },
      ),
    );

    expect(find.textContaining('推薦 ·'), findsNothing, reason: '零推薦不畫推薦卡');
    expect(find.text('看過沒推薦'), findsOneWidget);
    expect(find.text('2 本'), findsOneWidget);
    expect(find.text('誅仙'), findsNothing, reason: '預設收起');
    expect(find.text('文筆不合'), findsNothing);

    await tester.tap(find.text('看過沒推薦'));
    await tester.pumpAndSettle();
    expect(find.text('誅仙'), findsOneWidget);
    expect(find.text('文筆不合'), findsOneWidget);
    expect(find.text('山野修行傳'), findsOneWidget);

    await tester.tap(find.text('誅仙'));
    await tester.pumpAndSettle();
    expect(find.text('詳情：誅仙'), findsOneWidget);
    expect(opened, ['誅仙']);

    Navigator.of(tester.element(find.text('詳情：誅仙'))).pop();
    await tester.pumpAndSettle();
    await tester.tap(find.text('看過沒推薦'));
    await tester.pumpAndSettle();
    expect(find.text('誅仙'), findsNothing, reason: '再點一次收起');
  });

  testWidgets('連結含登入資料的書仍看得到推薦與理由，點擊不會開錯站', (tester) async {
    const value = 'login-value-123';
    final privacy = AiFindPrivacy({value});
    final pick = _book('島上的末班車')..bookUrl = 'https://a.test/book?t=$value';
    final passed = _book('窗邊的藍信封')..origin = 'https://b.test/?t=$value';
    final record = AiFindRecord(
      id: 'x',
      description: '推理故事',
      depth: 'normal',
      createdAt: 0,
      outcome: AiFindOutcome.found,
      picks: privacy.picks([
        (book: pick, reason: '解開全部線索'),
        (book: _book('晚風'), reason: '完整結局'),
      ]),
      passed: privacy.picks([(book: passed, reason: '還在連載')]),
    );
    expect(record.picksJson, isNot(contains(value)));
    expect(record.picks.map((p) => p.book.name), ['島上的末班車', '晚風']);
    expect(record.passed.single.book.name, '窗邊的藍信封');
    expect(pick.bookUrl, contains(value), reason: '不改到查詢中的書');
    final opened = <String>[];
    await show(
      tester,
      AiFindPage(
        prefs: await prefs(),
        record: AiFindRecord.fromJson(record.toJson()),
        bookPage: (book) {
          opened.add((book.book as SearchBook).name);
          return const Scaffold();
        },
      ),
    );
    expect(find.text('解開全部線索'), findsOneWidget);
    await tester.tap(find.text('島上的末班車'));
    await tester.pumpAndSettle();
    expect(find.text('這本書的連結已無法使用，請重新搜尋書名'), findsOneWidget);
    expect(opened, isEmpty);
    await tester.pump(AppNotice.duration);
    await tester.pumpAndSettle();
    await tester.tap(find.text('看過沒推薦'));
    await tester.pumpAndSettle();
    expect(find.text('還在連載'), findsOneWidget);
    await tester.tap(find.text('窗邊的藍信封'));
    await tester.pumpAndSettle();
    expect(opened, isEmpty);
    await tester.pump(AppNotice.duration);
    await tester.pumpAndSettle();
    await tester.tap(find.text('晚風'));
    await tester.pumpAndSettle();
    expect(opened, ['晚風']);
  });

  testWidgets('a recommended book opens its detail, back returns to the '
      'results, and the next one opens the same way', (tester) async {
    final opened = <String>[];
    await show(
      tester,
      AiFindPage(
        prefs: await prefs(),
        record: AiFindRecord(
          id: 'x',
          description: '我喜歡星海王',
          depth: 'normal',
          createdAt: 0,
          outcome: AiFindOutcome.found,
          picks: [
            (book: _book('星海王之剑豪之心'), reason: '穿越者的劍豪路'),
            (book: _book('星海王之大文豪'), reason: '穿越成報社老闆的兒子'),
          ],
        ),
        bookPage: (book) {
          final name = (book.book as SearchBook).name;
          opened.add(name);
          return Scaffold(body: Center(child: Text('詳情：$name')));
        },
      ),
    );

    await tester.tap(find.text('星海王之剑豪之心'));
    await tester.pumpAndSettle();
    expect(find.text('詳情：星海王之剑豪之心'), findsOneWidget);

    Navigator.of(tester.element(find.text('詳情：星海王之剑豪之心'))).pop();
    await tester.pumpAndSettle();
    expect(find.text('推薦 · 2'), findsOneWidget, reason: '回到結果頁');

    await tester.tap(find.text('星海王之大文豪'));
    await tester.pumpAndSettle();
    expect(find.text('詳情：星海王之大文豪'), findsOneWidget);
    expect(opened, ['星海王之剑豪之心', '星海王之大文豪']);
  });

  testWidgets('pause stops at the start of the last saved round: the page '
      'says so with continue and end, and continue picks up from there', (
    tester,
  ) async {
    final file = _MemoryFile();
    final work = BackgroundWork(platform: _Platform());
    final saved = <AiFindRecord>[];
    final resumedFrom = <int>[];
    var asked = 0;
    late AiFindRun run;
    await show(
      tester,
      AiFindPage(
        prefs: await prefs(),
        startRun:
            ({
              required description,
              required depth,
              required count,
              required avoid,
              required preference,
              required service,
              required scope,
            }) => run = AiFindRun(
              AiFindSession(
                description: description,
                depth: depth,
                library: _Library(),
                ask: (_, token) async => ++asked == 1
                    ? _call('search', {'keyword': '穿越'})
                    : _untilCancelled(token),
                log: logs.find(description),
              ),
              save: (record) async => saved.add(record),
              progress: file,
              work: work,
              reopen: (progress, log) async {
                final next = AiFindSession.restore(
                  progress,
                  library: (_) => _Library(),
                  ask: (_, _) async =>
                      _call('submit', {'books': [], 'summary': '沒找到想要的'}),
                  log: log,
                );
                resumedFrom.add(next.nextRound);
                return next;
              },
            ),
      ),
    );
    await tester.enterText(find.byType(TextField), '穿越');
    await tester.pumpAndSettle();
    await tester.tap(find.text('開始找書'));
    await settle(tester, () => asked >= 2);
    await tester.pump();
    expect(find.text('暫停'), findsOneWidget);
    expect(find.text('結束'), findsOneWidget);
    GroupedRow rowOf(String text) => tester.widget(
      find.ancestor(of: find.text(text), matching: find.byType(GroupedRow)),
    );
    final unchanged = {
      for (final text in ['穿越', 'AI 用量']) text: rowOf(text),
    };

    await tester.tap(find.text('暫停'));
    await settle(tester, () => run.isPaused);
    await tester.pump();
    unchanged.forEach(
      (text, row) => expect(rowOf(text), same(row), reason: '「$text」沒變，不重建'),
    );

    expect(work.isBusy, isFalse, reason: '暫停空出背景工作的位置、收掉通知');
    expect(find.text('已暫停'), findsOneWidget);
    expect(find.text('1 步'), findsOneWidget, reason: '做到一半的那一輪不留');
    expect(find.text('想下一步…'), findsNothing);
    expect(find.text('繼續'), findsOneWidget);
    expect(find.text('結束'), findsOneWidget);
    expect(saved, isEmpty, reason: '暫停不是結束');
    expect(file.text, isNotNull);

    await tester.tap(find.text('繼續'));
    await settle(tester, () => run.isFinished);
    await tester.pump();

    expect(resumedFrom, [2]);
    expect(find.text('沒找到想要的'), findsOneWidget);
    expect(find.text('完成'), findsOneWidget);
    expect(saved.single.rounds, 2);
    expect(saved.single.outcome, AiFindOutcome.found);
    expect(file.closed, isTrue, reason: '結束的不會再活回來');
    await logs.leave(tester);
  });

  test('暫停的存檔還在寫時按結束：照結束收尾，不會變回已暫停', () async {
    final file = _MemoryFile()..writing = Completer<void>();
    final saved = <AiFindRecord>[];
    var asked = 0;
    final run = AiFindRun(
      AiFindSession(
        description: '穿越',
        depth: AiFindDepth.quick,
        library: _Library(),
        ask: (_, token) async => ++asked == 1
            ? _call('search', {'keyword': '穿越'})
            : _untilCancelled(token),
        log: logs.find('穿越'),
      ),
      save: (record) async => saved.add(record),
      progress: file,
      work: BackgroundWork(platform: null),
    )..start();
    Future<void> until(bool Function() done) async {
      for (var i = 0; i < 400 && !done(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(done(), isTrue);
    }

    await until(() => asked == 2);
    run.pauseNow();
    await until(() => run.session.isPaused);
    await run.end();
    file.writing!.complete();
    await until(() => !run.isRunning);
    expect(run.isFinished, isTrue);
    expect(saved.single.outcome, AiFindOutcome.stopped);
    expect(file.closed, isTrue);
    run
      ..disposeWork()
      ..dispose();
  });

  group('a find left paused when the app was closed', () {
    Future<String> progressAfterOneRound() async {
      final saves = <String>[];
      final session = AiFindSession(
        description: '穿越',
        depth: AiFindDepth.quick,
        library: _Library(),
        ask: (messages, _) async => messages.any((m) => m.role == 'assistant')
            ? _call('submit', {'books': [], 'summary': ''})
            : _call('search', {'keyword': '穿越'}),
        log: logs.find('穿越'),
      )..onCheckpoint = ((progress) => saves.add(progress.text));
      await session.start();
      session.dispose();
      return saves.firstWhere(
        (text) => ((jsonDecode(text) as Map)['loop'] as Map)['round'] == 1,
      );
    }

    test('comes back paused; ending it saves it as an ended find and drops '
        'the save', () async {
      final file = _MemoryFile(await progressAfterOneRound());
      final saved = <AiFindRecord>[];
      await restorePausedAiFind(
        file: file,
        save: (record) async => saved.add(record),
        work: BackgroundWork(platform: null),
      );
      final run = aiFindRuns.current! as AiFindRun;
      expect(run.isPaused, isTrue);
      expect(run.isDone, isFalse, reason: '✦ 推回暫停的這一次');
      expect(run.session.rounds, hasLength(1));
      expect(run.session.nextRound, 2);
      expect(run.canResume, isTrue);

      await run.end();
      expect(run.isFinished, isTrue);
      expect(saved.single.outcome, AiFindOutcome.stopped);
      expect(saved.single.rounds, 1);
      expect(file.closed, isTrue);
      run
        ..attach('頁面')
        ..detach('頁面');
      await pumpEventQueue();
      expect(aiFindRuns.current, isNull);
    });

    test('a save from another version becomes an unfinished find', () async {
      final file = _MemoryFile(
        jsonEncode({
          'version': 0,
          'id': 'old',
          'description': '舊的',
          'depth': 'normal',
          'startedAt': 1,
        }),
      );
      final saved = <AiFindRecord>[];
      await restorePausedAiFind(
        file: file,
        save: (record) async => saved.add(record),
      );
      expect(aiFindRuns.current, isNull);
      expect(saved.single.outcome, AiFindOutcome.unfinished);
      expect(saved.single.description, '舊的');
      expect(file.closed, isTrue);
    });
  });

  // 測試預設字型的漢字剛好一個字寬；換上的測試字型沒收這些字，畫成半個字寬，
  // 就像介面字型選了窄的。字型載入後同一個檔案之後的測試都會用到，放在最後。
  for (final narrow in [false, true]) {
    testWidgets('理由整段中文時，淡入後看得到的書都已建好${narrow ? '（字窄）' : ''}', (tester) async {
      if (narrow) await loadMixedWidthFont();
      for (final length in [40, 110, 200]) {
        for (final interval in [33, 50, 120]) {
          await finishFind(
            tester,
            10,
            reason: (i) => _chineseReason(length + i % 4 * 7),
            height: 852,
          );
          final seen = <double>[];
          for (var i = 0; i < 40; i++) {
            await tester.pump(Duration(milliseconds: interval));
            seen.add(arrivedOpacity(tester) == 0 ? 0 : _blank(tester, 852));
          }
          expect(foundBooks.evaluate().length, 10);
          expect(
            seen,
            everyElement(0),
            reason: '$length 個字、每格隔 $interval 毫秒，看得到但沒內容的高度',
          );
          await tester.pumpAndSettle();
          await logs.leave(tester);
        }
      }
    });
  }

  for (final (name, reason) in [
    ('英文', _englishReason),
    ('表情符號', _emojiReason),
  ]) {
    testWidgets('理由整段$name時，淡入後看得到的書都已建好', (tester) async {
      await loadMixedWidthFont();
      for (final interval in [8, 16, 33, 50, 120]) {
        await finishFind(tester, 10, reason: (i) => reason(2 + i % 4 * 2));
        final seen = <double>[];
        for (var i = 0; i < 60; i++) {
          await tester.pump(Duration(milliseconds: interval));
          seen.add(arrivedOpacity(tester) == 0 ? 0 : _blank(tester, 900));
        }
        expect(foundBooks.evaluate().length, 10);
        expect(seen, everyElement(0), reason: '每格隔 $interval 毫秒，看得到但沒內容的高度');
        await tester.pumpAndSettle();
        await logs.leave(tester);
      }
    });
  }
}
