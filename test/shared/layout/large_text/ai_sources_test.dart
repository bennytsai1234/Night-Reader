import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_chat_client.dart';
import 'package:night_reader/core/ai_repair/ai_repair_backups.dart';
import 'package:night_reader/core/ai_repair/ai_repair_session.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/ai_repair/source_probe.dart';
import 'package:night_reader/core/ai_repair/source_repair_batch.dart';
import 'package:night_reader/core/background_work/background_work.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/source_check_isolate.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_create_source_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_repair_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_repair_settings_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/repair_runs.dart';
import 'package:night_reader/features/source_manager/ai_repair/source_repair_page.dart';

import '../../../support/fake_ai.dart';
import '../../../support/large_text.dart';

const _service = (
  baseUrl: 'https://api.ai.example/v1',
  apiKey: 'k',
  model: 'large-model-2026-preview',
  effort: '',
);

const _longName = '一個名字取得很長很長的範例小說書源（備用線路）';

final _source = BookSource(
  bookSourceUrl: 'https://long.example',
  bookSourceName: _longName,
  bookSourceGroup: '常用,完結小說精選',
  bookSourceComment: '搜尋要登入，登入後才看得到完整目錄。',
  searchUrl: '/search?q={{key}}',
  exploreUrl: '最新::/new',
  loginUrl: '@js: function login() {}',
  loginUi: '''[
    {name: "帳號", type: "text"},
    {name: "密碼", type: "password"},
    {name: "切換線路", type: "button", action: "line()"},
    {name: "取得驗證碼簡訊", type: "button", action: "sms()"},
  ]''',
  ruleSearch: SearchRule(bookList: 'class.result@tag.li', checkKeyWord: '夜雨'),
  ruleToc: TocRule(chapterList: 'class.toc@tag.a'),
  ruleContent: ContentRule(content: 'id.old@text'),
);

/// 交出第一次修改前後的 AI 修復；[replies] 用完就停在等 AI 回覆。
AiRepairSession _repairing(List<String> replies) => AiRepairSession(
  source: _source,
  service: _service,
  check: (source, _) async {
    final healthy = source.ruleContent?.content == 'class.txt@text';
    return SourceCheckIsolateResult(
      stage: healthy ? 'done' : 'content',
      message: healthy ? '校驗成功' : '正文為空：找不到規則指的那一段',
      isHealthy: healthy,
      updatedSourceJson: source.toJson(),
      logs: const [],
    );
  },
  probe: (_, _, {start}) async => const SourceProbeReport(
    logs: [(40, '︽正文頁解析完成 (內容長度: 3214)'), (1000, '︽解析完成')],
    contentUsable: true,
    requests: ['  ← https://site.example/c/1 200：…'],
  ),
  ask: (_, _) async => replies.isEmpty
      ? await Completer<AiReply>().future
      : fakeAiReply(replies.removeAt(0)),
  apply: (_, _) async {},
  secrets: (_) async => const {},
  backups: AiRepairBackups(),
);

const _submit =
    '{"action":"submit","patch":{"ruleContent":{"content":"class.txt@text"}},'
    '"note":"正文搬到 div.txt，舊的 id 已經不在了"}';
const _giveUp =
    '{"action":"give_up","why":"site_gone","reason":"網站關了，首頁只剩停業公告"}';

SourceRepairBatch _batch({required bool done}) {
  final outcomes = [null, ...RepairOutcome.values];
  final batch = SourceRepairBatch(
    sources: [
      for (var i = 0; i < outcomes.length; i++)
        BookSource(
          bookSourceUrl: 'https://s$i.example',
          bookSourceName: i.isEven ? _longName : '範例書源 $i',
        ),
    ],
    service: _service,
  );
  for (final (i, outcome) in outcomes.indexed) {
    batch.items[i]
      ..outcome = outcome ?? (done ? RepairOutcome.notFixed : null)
      ..detail = '正文為空：找不到規則指的那一段';
  }
  if (done) batch.stage = RepairStage.done;
  return batch;
}

OpenScreen _batchPage({required bool done}) => page(
  () => SourceRepairPage(
    run: BatchRepairRun(
      _batch(done: done),
      title: '修復異常書源',
      work: BackgroundWork(platform: null),
    ),
    autoStart: false,
  ),
);

void main() {
  setUpAll(loadLargeTextFonts);

  testWidgets('AI 服務、建立與修復書源在最大字級下看得完、按得到', (tester) async {
    OpenScreen service([List<String> then = const []]) => page(
      () => AiRepairSettingsPage(
        listModels: (_) async => ['large-model-2026-preview', 'small-model'],
        onCopyToAi: (_) {},
      ),
      then: then,
    );

    await checkLargeText(
      tester,
      seed: () => getIt<BookSourceDao>().upsertAll([_source]),
      prefs: {
        'ai_repair.preference': '少用程式，規則盡量精簡。' * 100,
        'ai_create.preference': '盡量使用手機版網頁。\n優先搜尋繁體字。',
        'ai_replace_rule.preference': '保留作者的話',
        AiRepairSettings.serviceKey:
            '{"baseUrl":"https://api.ai.example/v1","apiKey":"k",'
            '"model":"large-model-2026-preview"}',
      },
      {
        'ai_service': service(),
        'ai_service_preset': service(['常用服務']),
        'ai_service_model': service(['模型']),
        'ai_service_effort': service(['思考程度']),
        'ai_service_sent': service(['會送出什麼']),
        'ai_create': page(() => const AiCreateSourcePage()),
        'ai_repair_running': page(() => AiRepairPage(session: _repairing([]))),
        'ai_repair_fixed': page(
          () => AiRepairPage(session: _repairing([_submit])),
          then: ['經過'],
        ),
        'ai_repair_failed': page(
          () => AiRepairPage(session: _repairing([_giveUp])),
        ),
        'batch_running': _batchPage(done: false),
        'batch_done': _batchPage(done: true),
      },
    );
  });
}
