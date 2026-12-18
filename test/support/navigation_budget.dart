// 換頁的每一幀成本（ADR 0018）：從點下去、換頁動畫、骨架、骨架換成內容，
// 到全部停下後再觀察 60 幀。`test/frame_budget/` 的換頁情境共用。

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/features/reader/screen/reader_page.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/navigation/app_transition_switch.dart';
import 'package:night_reader/shared/widgets/glass/floating_tab_bar.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_reveal.dart';

import 'animation_io_guard.dart';
import 'app_harness.dart';
import 'frame_budget.dart';

String selectedTab(WidgetTester tester) {
  final bar = tester.widget<FloatingTabBar>(find.byType(FloatingTabBar));
  return bar.items[bar.currentIndex].label;
}

/// 分頁列已選到目標，且原頁已退出。
bool tabSettled(WidgetTester tester, String target) =>
    selectedTab(tester) == target &&
    tester
            .widget<AppTransitionSwitch>(find.byType(AppTransitionSwitch))
            .outgoing ==
        null;

/// 畫面上（不含被蓋住的頁面與保留著的其他分頁）還有骨架。
bool skeletonShown() =>
    find.byType(SkeletonBox).evaluate().isNotEmpty ||
    find.byType(SkeletonShapes).evaluate().isNotEmpty;

/// 骨架與內容正在換場（[SkeletonRevealLayer] 的進度在走）。
bool skeletonRevealing() => find
    .byType(SkeletonRevealLayer)
    .evaluate()
    .any((e) => (e.widget as SkeletonRevealLayer).presence.isAnimating);

/// 閱讀器載入的紙：蓋著是「紙」，正在掀開是「掀紙」，沒有是 null。
String? veilPhase({bool distinguishSkeleton = false}) {
  final veil = visibleVeil();
  if (veil == null) return null;
  if (veil.isRevealing) return '掀紙';
  return distinguishSkeleton && veil.hasSkeleton ? '紙上骨架' : '紙';
}

/// 閱讀器進場播完、載入的紙掀開。
bool readerShown() =>
    pageSettled(find.byType(ReaderPage)) && visibleVeil() == null;

/// [page] 在畫面上、所在的頁面進場播完，上面也沒有頁面蓋著或正在移走。
///
/// 路由用 [pageRouteOf] 取得：`ModalRoute.of(元件)` 會讓 [page] 從此依賴
/// 路由狀態，之後每次有頁面推入或移走它都整頁重建。原本這樣寫，量過「返回
/// 書架」「返回我的」之後，下一趟推入的第 0 格就多出書架與「我的」的重建，
/// 那是量測本身造成的，App 裡不會發生。
bool pageSettled(Finder page) {
  final elements = page.evaluate();
  if (elements.isEmpty) return false;
  final route = pageRouteOf(elements.first);
  if (route == null) return true;
  return (route.animation?.isCompleted ?? true) &&
      (route.secondaryAnimation?.isDismissed ?? true) &&
      route.isCurrent;
}

/// 做 [action]（點一下、返回）後一幀一幀量，直到 [settled] 成立、畫面上的
/// 骨架都換成內容，再觀察 [tailFrames] 幀；印出摘要並傳回每一幀的成本。[settled] 的
/// 預設是 [page] 進場播完。[note] 換掉預設的「換頁」字樣（量的不是換頁時
/// 寫自己的階段）；[onFrame] 送手勢，[afterFrame] 在計時結束後取樣（見 [recordFrames]）。
/// 從 [action] 開始就在同步讀寫檔
/// 的 zone 裡（`animation_io_guard.dart`）：點下去才開始的載入建的檔案物件也抓得到。
Future<List<FrameCost>> measureNavigation(
  WidgetTester tester,
  String label, {
  required Future<void> Function() action,
  Finder? page,
  bool Function()? settled,
  String? Function()? note,
  Future<void> Function(int frame)? onFrame,
  Future<void> Function(int frame)? afterFrame,
  int tailFrames = 60,
}) {
  final done = settled ?? () => pageSettled(page!);
  // recordFrames 每格先記階段再判斷是否停止。連續停穩的計數也只能推進一次。
  late bool ready;
  late bool skeleton;
  return measureActivity(
    tester,
    label,
    action: action,
    onFrame: onFrame,
    afterFrame: afterFrame,
    tailFrames: tailFrames,
    until: () => ready && !skeleton,
    note: () {
      ready = done();
      skeleton = skeletonShown();
      final stage = [
        if (!ready) note?.call() ?? '換頁',
        if (skeleton) '骨架',
        if (skeletonRevealing()) '換場',
        ?veilPhase(),
      ].join('、');
      return stage.isEmpty ? null : stage;
    },
  );
}

/// 在已經停好的頁面上做一件事（改排序、進入選取、打一個字、資料陸續到達）
/// 後一幀一幀量：[action] 開始後直到 [until] 成立（沒給就是馬上）再多
/// [tailFrames] 幀；印出摘要並傳回每一幀的成本。[action] 等短的 UI 操作做完；
/// 搜尋、批次作業以不等待的方式啟動，再由 [until] 等它結束，讓作業中的幀
/// 也量得到。點下去那一下記成第 -1 幀，同 [measureNavigation]。
Future<List<FrameCost>> measureActivity(
  WidgetTester tester,
  String label, {
  required FutureOr<void> Function() action,
  bool Function()? until,
  String? Function()? note,
  Future<void> Function(int frame)? onFrame,
  Future<void> Function(int frame)? afterFrame,
  int tailFrames = 60,
}) => SyncIoGuard.run((_) async {
  // 錄影時記下手指按在哪裡，頁面在那幾格畫圈（FRAME_RECORD）。
  watchTaps();
  final clock = Stopwatch()..start();
  await action();
  final tap = clock.elapsedMicroseconds;
  final costs = await recordFrames(
    tester,
    realAsync: true,
    until: until ?? () => true,
    note: note,
    tailFrames: tailFrames,
    onFrame: onFrame,
    afterFrame: afterFrame,
  );
  final all = [
    FrameCost(
      index: -1,
      beforeFrame: tap,
      frame: 0,
      afterFrame: 0,
      async: 0,
      top: const [],
      dirty: const {},
      rebuilt: 0,
      note: '點下去',
    ),
    ...costs,
  ];
  // ignore: avoid_print
  print(describeFrames(label, all));
  expect(until?.call() ?? true, isTrue, reason: '$label 沒有完成');
  return all;
});

/// 返回上一頁（等同按返回鍵）。
Future<void> goBack(WidgetTester tester) async {
  final navigator = tester.state<NavigatorState>(find.byType(Navigator).first);
  await navigator.maybePop();
}

/// 量完拆掉 App，讓它留下的計時器（下載排程、重試）跑完，測試才能正常結束。
Future<void> tearDownApp(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
  await settle(tester, const Duration(seconds: 5));
  await waitForDownloads(tester);
  await tester.pump(const Duration(minutes: 1));
}

/// 兩段量測之間讓畫面停下來。
Future<void> rest(WidgetTester tester) =>
    settle(tester, const Duration(milliseconds: 1500));

const kSiteOrigin = 'https://explore.test';
const kSiteName = '夜讀書庫';

/// 一個有發現、詳情、目錄與正文規則的書源，網頁由 [installFakeSite] 從記憶體
/// 回應。測試沒有書源 isolate，規則解析在主執行緒（App 裡在書源 isolate），
/// 網頁因此保持精簡，算進主執行緒的只有一點解析。
Future<void> seedSiteSource() => getIt<BookSourceDao>().upsertAll([
  BookSource.fromJson({
    'bookSourceUrl': kSiteOrigin,
    'bookSourceName': kSiteName,
    'searchUrl': '/search?q={{key}}',
    'exploreUrl': '最新::/new\n熱門::/hot\n完本::/end',
    'ruleExplore': _bookListRule,
    'ruleSearch': _bookListRule,
    'ruleBookInfo': {
      'name': 'tag.h1@text',
      'author': 'class.author@text',
      'intro': 'class.intro@text',
      'kind': 'class.kind@text',
      'lastChapter': 'class.toc@tag.a.-1@text',
    },
    'ruleToc': {
      'chapterList': 'class.toc@tag.a',
      'chapterName': 'text',
      'chapterUrl': 'href',
    },
    'ruleContent': {'content': 'id.content@html'},
  }),
]);

const _bookListRule = {
  'bookList': 'class.item',
  'name': 'class.name@text',
  'author': 'class.author@text',
  'bookUrl': 'class.name@href',
  'intro': 'class.intro@text',
  'kind': 'class.kind@text',
  'lastChapter': 'class.last@text',
};

/// 書源與 App 自己的網路回應都從記憶體給，晚 [latency]（假時間，跟著 pump 前進）才到，像真的
/// 網路一樣讓畫面先跑一段。
/// 在 `tester.runAsync` 裡呼叫。
Future<void> installFakeSite({
  Duration latency = const Duration(milliseconds: 300),
}) async {
  await NetworkService().init(ephemeral: true);
  NetworkService().dio
    ..interceptors.clear()
    ..httpClientAdapter = _FakeSite(latency);
  // 查版本、更新紀錄走 App 自己的連線（ADR 0063），也從這裡給。
  NetworkService().appDio.httpClientAdapter = _FakeSite(latency);
}

class _FakeSite implements HttpClientAdapter {
  _FakeSite(this.latency);

  final Duration latency;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    await Future<void>.delayed(latency);
    final uri = options.uri;
    // 「更新紀錄」一次讀 100 筆、不帶 page；檢查更新一頁頁讀（帶 page），照舊
    // 找不到，開 App 後的自動檢查不會跳出更新視窗。
    if (uri.host == 'api.github.com' &&
        uri.path.endsWith('/releases') &&
        !uri.queryParameters.containsKey('page')) {
      return ResponseBody.fromBytes(
        utf8.encode(jsonEncode(_releases)),
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json; charset=utf-8'],
        },
      );
    }
    final body = uri.host == 'explore.test' ? _page(uri.path) : null;
    return ResponseBody.fromBytes(
      utf8.encode(body ?? ''),
      body == null ? 404 : 200,
      headers: {
        Headers.contentTypeHeader: ['text/html; charset=utf-8'],
      },
    );
  }

  /// 「更新紀錄」的幾個正式版，說明照 `CHANGELOG.md` 的寫法：一兩句介紹加條列。
  static final _releases = [
    for (final (index, version) in ['0.3.5', '0.3.4', '0.3.3'].indexed)
      {
        'tag_name': 'v$version',
        'draft': false,
        'prerelease': false,
        'published_at': DateTime.utc(
          2026,
          10,
          20 - index * 7,
        ).toIso8601String(),
        'body': [
          '閱讀器與書架的幾項改進。',
          '',
          for (final paragraph in kParagraphs.skip(index).take(3 - index))
            '- ${paragraph.substring(0, math.min(paragraph.length, 40))}',
        ].join('\n'),
      },
  ];

  String? _page(String path) {
    final book = RegExp(r'^/book/(\d+)/?$').firstMatch(path);
    if (book != null) return _bookPage(int.parse(book.group(1)!));
    if (RegExp(r'^/book/\d+/c\d+\.html$').hasMatch(path)) {
      return '<div id="content">${[for (final p in kParagraphs) '<p>$p</p>'].join()}</div>';
    }
    if (path.startsWith('/new') ||
        path.startsWith('/hot') ||
        path.startsWith('/end') ||
        path.startsWith('/search')) {
      return _listPage();
    }
    return null;
  }

  /// 一頁 30 本，網路小說站分類頁常見的量。
  String _listPage() => [
    for (var i = 0; i < 30; i++)
      '<div class="item"><a class="name" href="/book/$i/">${_title(i)}</a>'
          '<span class="author">作者$i</span>'
          '<span class="kind">仙俠,連載</span>'
          '<span class="last">第${300 + i}章 終章</span>'
          '<p class="intro">${kParagraphs[i % kParagraphs.length]}</p></div>',
  ].join();

  /// 詳情與目錄在同一頁，目錄 800 章。
  String _bookPage(int index) =>
      '<h1>${_title(index)}</h1><span class="author">作者$index</span>'
      '<span class="kind">仙俠,連載</span>'
      '<p class="intro">${kParagraphs.take(3).join()}</p>'
      '<div class="toc">${[for (var c = 0; c < 800; c++) '<a href="/book/$index/c$c.html">第${c + 1}章 書頁之間（$c）</a>'].join()}</div>';

  String _title(int i) => '夜讀第$i卷';

  @override
  void close({bool force = false}) {}
}
