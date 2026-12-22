import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/features/source_login/source_browser_page.dart';
import 'package:night_reader/features/source_login/source_login_page.dart';
import 'package:night_reader/features/source_manager/source_debug_page.dart';
import 'package:night_reader/features/source_manager/source_editor_page.dart';
import 'package:night_reader/features/search/search_page.dart';
import 'package:night_reader/features/source_manager/source_manager_page.dart';
import 'package:night_reader/features/source_manager/source_manager_provider.dart';
import 'package:night_reader/features/source_manager/widgets/import_preview_sheet.dart';
import 'package:night_reader/features/source_manager/widgets/source_group_dialogs.dart';
import 'package:night_reader/features/source_manager/widgets/source_manager_dialogs.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import '../../../support/fake_webview.dart';
import '../../../support/large_text.dart';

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
    {name: "用手機號碼登入另一個帳號", type: "button", action: "phone()"},
    {name: "登出", type: "button", action: "out()"},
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
    WebViewPlatform.instance = FakeWebViewPlatform();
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
        'manager_group_menu': _manager(['更多操作', '分組與篩選', '管理分組', '完結小說精選']),
        'manager_group_members': popup(
          (context) => showSourceGroupMemberPicker(
            context,
            actionLabel: '加入',
            group: '完結小說精選',
            sources: [_source, _broken, _comic],
            selectedUrls: {_source.bookSourceUrl},
          ),
        ),
        'manager_no_match': (tester) async {
          await _manager()(tester);
          await tester.enterText(find.byType(TextField).last, '沒有這個書源');
          await settleScreen(tester);
        },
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
        'editor_type': editor(['書源類型']),
        'editor_helper': editor(['搜尋', '開啟搜尋網址小幫手']),
        'editor_new': page(() => const SourceEditorPage()),
        'debug': page(() => SourceDebugPage(source: _source, debugKey: '夜雨聽書')),
        'login': login(),
        'login_browser': page(
          () => const SourceBrowserPage(
            sourceUrl: 'https://long.example',
            url: 'https://long.example/login',
            title: '登入 · $_longName',
          ),
        ),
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
        // 會清掉書源，放最後。
        'manager_empty': (tester) async {
          await reopenAppAfter(tester, () async {
            final dao = getIt<BookSourceDao>();
            for (final source in await dao.getAll()) {
              await dao.deleteByUrl(source.bookSourceUrl);
            }
          });
          await _manager()(tester);
        },
        'manager_groups_empty': _manager(['更多操作', '分組與篩選', '管理分組']),
        'search_no_source': page(() => const SearchPage()),
        // 上次校驗的結果會留在書源管理，也放最後。
        'manager_check_log': popup((context) {
          final provider = SourceManagerProvider(entrance: Future.value());
          addTearDown(provider.dispose);
          provider.checkService.showStoppedReport([
            for (final source in [_source, _broken])
              SourceCheckEntry(
                sourceUrl: source.bookSourceUrl,
                sourceName: source.bookSourceName,
                stage: '搜尋',
                message: '搜尋頁回應 503，連續三次都沒有結果',
                health: _broken.runtimeHealth,
              ),
          ], 1280);
          SourceManagerDialogs.showCheckLog(context, provider);
        }),
      },
    );
  });
}
