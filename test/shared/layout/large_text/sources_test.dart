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
import 'package:night_reader/features/source_login/source_login_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_create_source_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_repair_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/ai_repair_settings_page.dart';
import 'package:night_reader/features/source_manager/ai_repair/repair_runs.dart';
import 'package:night_reader/features/source_manager/ai_repair/source_repair_page.dart';
import 'package:night_reader/features/source_manager/source_debug_page.dart';
import 'package:night_reader/features/source_manager/source_editor_page.dart';
import 'package:night_reader/features/source_manager/source_manager_page.dart';
import 'package:night_reader/features/source_manager/widgets/import_preview_sheet.dart';
import 'package:night_reader/features/source_manager/widgets/source_manager_dialogs.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';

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

final _broken = BookSource(
  bookSourceUrl: 'https://broken.example',
  bookSourceName: '搜尋失效的書源',
  bookSourceGroup: '搜尋失效',
  bookSourceComment: '// Error: 搜尋頁回應 503，連續三次都沒有結果',
  searchUrl: '/search?q={{key}}',
);

final _comic = BookSource(
  bookSourceUrl: 'https://comic.example',
  bookSourceName: '範例漫畫站',
  bookSourceType: 2,
  enabled: false,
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

OpenScreen _manager([List<String> then = const []]) =>
    page(() => const SourceManagerPage(), then: then);

OpenScreen _held(List<String> then) => (tester) async {
  await _manager()(tester);
  await tapOn(tester, _longName, hold: true);
  for (final label in then) {
    await tapOn(tester, label);
  }
};

void main() {
  setUpAll(loadLargeTextFonts);

  testWidgets('書源的每一頁在最大字級下看得完、按得到', (tester) async {
    OpenScreen login([List<String> then = const []]) => (tester) async {
      await popup((context) => unawaited(openSourceLogin(context, _source)))(
        tester,
      );
      for (final label in then) {
        await tapOn(tester, label);
      }
    };
    OpenScreen editor([List<String> then = const []]) =>
        page(() => SourceEditorPage(source: _source), then: then);
    OpenScreen service([List<String> then = const []]) => page(
      () => AiRepairSettingsPage(
        listModels: (_) async => ['large-model-2026-preview', 'small-model'],
        onCopyToAi: () {},
      ),
      then: then,
    );

    await checkLargeText(
      tester,
      reopen: {'manager_source_menu'},
      seed: () => getIt<BookSourceDao>().upsertAll([_source, _broken, _comic]),
      prefs: {
        AiRepairSettings.serviceKey:
            '{"baseUrl":"https://api.ai.example/v1","apiKey":"k",'
            '"model":"large-model-2026-preview"}',
      },
      {
        'manager': _manager(),
        'manager_menu': _manager(['更多操作']),
        'manager_filter_menu': _manager(['更多操作', '分組與篩選']),
        'manager_sort_menu': _manager(['更多操作', '排序方式']),
        'manager_add_menu': _manager(['更多操作', '加入書源']),
        'manager_check_menu': _manager(['更多操作', '校驗與修復']),
        'manager_import_url': _manager(['更多操作', '加入書源', '網路匯入']),
        'manager_check_config': _manager(['更多操作', '校驗與修復', '校驗所有書源']),
        'manager_clear_marks': _manager(['更多操作', '校驗與修復', '清除校驗標記']),
        'manager_delete_tags': _manager(['更多操作', '按標籤刪除']),
        'manager_groups': _manager(['更多操作', '分組與篩選', '管理分組']),
        'manager_groups_new': _manager(['更多操作', '分組與篩選', '管理分組', '新增分組']),
        'manager_source_menu': _held([]),
        'manager_source_delete': _held(['刪除書源']),
        'manager_debug_input': _held(['除錯書源']),
        'manager_select': _held(['選取', '範例漫畫站']),
        'manager_select_enable': _held(['選取', '更多批次操作', '啟用與停用']),
        'manager_select_group': _held(['選取', '更多批次操作', '分組']),
        'manager_select_group_add': _held(['選取', '更多批次操作', '分組', '加入分組']),
        'manager_select_check': _held(['選取', '更多批次操作', '校驗與修復']),
        'editor': editor(),
        'editor_menu': editor(['更多']),
        'editor_search': editor(['搜尋']),
        'editor_explore': editor(['發現']),
        'editor_detail': editor(['詳情']),
        'editor_toc': editor(['目錄']),
        'editor_content': editor(['正文']),
        'editor_new': page(() => const SourceEditorPage()),
        'debug': page(() => SourceDebugPage(source: _source, debugKey: '夜雨聽書')),
        'login': login(),
        'login_header': login(['登入標頭']),
        'login_clear': login(['清除登入資料']),
        'import_preview': popup(
          (context) => showImportPreviewSheet(
            context,
            ImportPreviewResult(
              newSources: [_source, _comic],
              updatedSources: [_broken],
              olderSources: [_source],
              unchangedSources: [_broken],
            ),
          ),
        ),
        'import_nothing': popup(
          (context) => showImportPreviewSheet(
            context,
            ImportPreviewResult(
              newSources: [],
              updatedSources: [],
              unchangedSources: [_broken],
            ),
          ),
        ),
        'import_link': popup(
          (context) => showAppConfirm(
            context: context,
            title: '從這個網址匯入？',
            message:
                'https://share.example.com/a/very/long/path/to/sources.json\n'
                '下載後照內容匯入。',
            confirmLabel: '匯入',
          ),
        ),
        'debug_input': popup(
          (context) => SourceManagerDialogs.showDebugInput(context, _source),
        ),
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
