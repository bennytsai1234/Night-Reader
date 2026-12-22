import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/app_update/update_preferences.dart';
import 'package:night_reader/core/app_update/app_update_service.dart';
import 'package:night_reader/features/about/release_notes_page.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _FakeService extends AppUpdateService {
  _FakeService(this.results)
    : super(dio: Dio(), currentVersionLoader: () async => '0.3.3');

  /// 每讀一頁依序取一個結果；[Exception] 代表這次讀取失敗，[Future] 等它完成。
  final List<Object> results;
  final includeBetaCalls = <bool>[];

  /// 每次讀的頁碼。
  final pages = <int>[];

  @override
  Future<ReleaseNotesBatch> fetchReleaseNotes({
    bool includeBeta = false,
    int page = 1,
  }) async {
    includeBetaCalls.add(includeBeta);
    pages.add(page);
    final result = results.removeAt(0);
    if (result is Exception) throw result;
    if (result is Future<ReleaseNotesBatch>) return result;
    return result as ReleaseNotesBatch;
  }
}

final _notes = [
  ReleaseNote(
    versionName: '0.3.4-beta.1',
    publishedAt: DateTime(2026, 10, 1),
    body: '- 閱讀時記住位置',
    isCurrent: false,
  ),
  const ReleaseNote(
    versionName: '0.3.3',
    publishedAt: null,
    body: '',
    isCurrent: true,
  ),
];

ReleaseNotesBatch _page(List<ReleaseNote> notes, {bool last = false}) =>
    ReleaseNotesBatch(notes: notes, isLastPage: last);

/// 版號 `0.2.[from]` 起往前 [count] 個正式版，每版附幾行說明（清單撐得過一個畫面）。
List<ReleaseNote> _versions(int from, int count) => [
  for (var i = from; i > from - count; i--)
    ReleaseNote(
      versionName: '0.2.$i',
      publishedAt: null,
      body: '- 第一條\n- 第二條\n- 第三條',
      isCurrent: false,
    ),
];

/// 底部那一列的小轉圈一直轉，`pumpAndSettle` 等不完：照系統「移除動畫」畫成
/// 靜止的圓形箭頭（[LoadingSpinner]）。
Widget _app(Widget home) => MaterialApp(
  builder: (context, child) => MediaQuery(
    data: MediaQuery.of(context).copyWith(disableAnimations: true),
    child: child!,
  ),
  home: home,
);

Future<void> _pumpPage(WidgetTester tester, AppUpdateService service) async {
  await tester.pumpWidget(
    _app(ReleaseNotesPage(service: service, preferences: UpdatePreferences())),
  );
  await tester.pumpAndSettle();
}

/// 一直往下捲到底。
Future<void> _scrollToEnd(WidgetTester tester) async {
  await tester.drag(find.byType(Scrollable).first, const Offset(0, -20000));
  await tester.pumpAndSettle();
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues(<String, Object>{}));

  testWidgets('lists each version with its notes and marks the current one', (
    tester,
  ) async {
    await _pumpPage(tester, _FakeService([_page(_notes, last: true)]));

    expect(find.text('v0.3.4-beta.1'), findsOneWidget);
    expect(find.text('2026-10-01'), findsOneWidget);
    expect(find.text('• 閱讀時記住位置'), findsOneWidget);
    expect(find.text('v0.3.3（目前版本）'), findsOneWidget);
    expect(find.text('這個版本沒有附更新說明。'), findsOneWidget);
    expect(find.text('正在載入更早的版本'), findsNothing, reason: '讀完了就不留那一行');
  });

  testWidgets('follows the beta channel setting', (tester) async {
    SharedPreferences.setMockInitialValues({'update.beta_channel': true});
    final service = _FakeService([_page(_notes, last: true)]);

    await _pumpPage(tester, service);

    expect(service.includeBetaCalls, [true]);
  });

  testWidgets('a failed load can be retried', (tester) async {
    await _pumpPage(
      tester,
      _FakeService([Exception('offline'), _page(_notes, last: true)]),
    );

    expect(find.text('更新紀錄載入失敗'), findsOneWidget);
    await tester.tap(find.text('重試'));
    await tester.pumpAndSettle();

    expect(find.text('v0.3.3（目前版本）'), findsOneWidget);
  });

  testWidgets('loading shows the list skeleton, not a spinner', (tester) async {
    final pending = Completer<ReleaseNotesBatch>();
    await tester.pumpWidget(
      MaterialApp(
        home: ReleaseNotesPage(
          service: _FakeService([pending.future]),
          preferences: UpdatePreferences(),
        ),
      ),
    );
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(GroupedListView), findsOneWidget);
    expect(find.bySemanticsLabel('正在載入更新紀錄'), findsOneWidget);

    pending.complete(_page(_notes, last: true));
    await tester.pumpAndSettle();
    expect(find.text('v0.3.3（目前版本）'), findsOneWidget);
  });

  testWidgets('a retry keeps the error view and says it is loading', (
    tester,
  ) async {
    final pending = Completer<ReleaseNotesBatch>();
    await _pumpPage(
      tester,
      _FakeService([Exception('offline'), pending.future]),
    );

    await tester.tap(find.text('重試'));
    await tester.pump();
    expect(find.text('更新紀錄載入失敗'), findsOneWidget);
    expect(find.text('重新載入中…'), findsOneWidget);
    expect(find.text('重試'), findsNothing);

    pending.complete(_page(_notes, last: true));
    await tester.pumpAndSettle();
    expect(find.text('v0.3.3（目前版本）'), findsOneWidget);
  });

  testWidgets('an empty list says so', (tester) async {
    await _pumpPage(tester, _FakeService([_page(const [], last: true)]));

    expect(find.text('目前沒有更新紀錄'), findsOneWidget);
  });

  group('older versions', () {
    testWidgets('stable only: opens with one request, and a scroll to the end '
        'reads pages until a batch is full', (tester) async {
      final service = _FakeService([
        _page(_versions(99, 9)),
        _page(_versions(90, 3)),
        _page(_versions(87, 4)),
        _page(_versions(83, 5)),
        _page(_versions(78, 9), last: true),
      ]);
      await _pumpPage(tester, service);

      // 一打開只讀第一頁，讀到就放上，不等湊滿。
      expect(service.pages, [1]);
      expect(find.text('v0.2.99'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(service.pages, [1], reason: '沒捲就不再讀');

      // 一頁裡正式版太少：捲到底那一批湊滿十版才放上。
      await _scrollToEnd(tester);
      expect(service.pages, [1, 2, 3, 4]);
      await _scrollToEnd(tester);
      expect(service.pages, [1, 2, 3, 4, 5]);
      await _scrollToEnd(tester);
      expect(find.text('v0.2.70'), findsOneWidget);
    });

    testWidgets('with betas a full first page opens with one request', (
      tester,
    ) async {
      SharedPreferences.setMockInitialValues({'update.beta_channel': true});
      final service = _FakeService([
        _page(_versions(99, 30)),
        _page(_versions(69, 30)),
      ]);
      await _pumpPage(tester, service);

      expect(service.pages, [1]);
      await _scrollToEnd(tester);
      expect(service.pages, [1, 2]);
      expect(service.includeBetaCalls, [true, true]);
    });

    testWidgets('stops after the last page', (tester) async {
      final service = _FakeService([
        _page(_versions(99, 12)),
        _page(_versions(87, 12), last: true),
      ]);
      await _pumpPage(tester, service);

      await _scrollToEnd(tester);
      expect(service.pages, [1, 2]);
      await _scrollToEnd(tester);
      expect(find.text('v0.2.76'), findsOneWidget);
      expect(find.text('正在載入更早的版本'), findsNothing);
      await _scrollToEnd(tester);
      expect(service.pages, [1, 2], reason: '讀完了不再請求');
    });

    testWidgets(
      'a failure stays until tapped, then picks up where it stopped',
      (tester) async {
        final service = _FakeService([
          _page(_versions(99, 12)),
          Exception('offline'),
          _page(_versions(87, 12), last: true),
        ]);
        await _pumpPage(tester, service);

        await _scrollToEnd(tester);
        await _scrollToEnd(tester);
        expect(find.text('載入失敗，點一下重試'), findsOneWidget);
        expect(find.text('v0.2.88'), findsOneWidget, reason: '讀到的版本留著');

        // 捲開再捲回底部都不自己重試。
        await tester.drag(find.byType(Scrollable).first, const Offset(0, 2000));
        await tester.pumpAndSettle();
        await _scrollToEnd(tester);
        expect(service.pages, [1, 2]);

        await tester.tap(find.text('載入失敗，點一下重試'));
        await tester.pumpAndSettle();
        expect(service.pages, [1, 2, 2], reason: '從失敗的那一頁接著讀');
        await _scrollToEnd(tester);
        expect(find.text('v0.2.76'), findsOneWidget);
        expect(find.text('載入失敗，點一下重試'), findsNothing);
      },
    );

    testWidgets('a failure while filling a batch keeps what was read', (
      tester,
    ) async {
      final service = _FakeService([
        _page(_versions(99, 12)),
        _page(_versions(87, 3)),
        Exception('offline'),
        _page(_versions(84, 12), last: true),
      ]);
      await _pumpPage(tester, service);

      // 第二頁的三版照樣放上，底部是失敗那一列。
      await _scrollToEnd(tester);
      expect(service.pages, [1, 2, 3]);
      await _scrollToEnd(tester);
      expect(find.text('v0.2.85'), findsOneWidget);
      expect(find.text('載入失敗，點一下重試'), findsOneWidget);
      await _scrollToEnd(tester);
      expect(service.pages, [1, 2, 3], reason: '失敗後捲動不自己重試');

      await tester.tap(find.text('載入失敗，點一下重試'));
      await tester.pumpAndSettle();
      expect(service.pages, [1, 2, 3, 3], reason: '從失敗的那一頁接著讀');
      await _scrollToEnd(tester);
      expect(find.text('v0.2.73'), findsOneWidget);
    });

    testWidgets('a version repeated on the next page is listed once', (
      tester,
    ) async {
      // 畫面夠高、整份清單都排得出來，才數得到每一版。
      tester.view.physicalSize = const Size(393, 6000) * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      // 兩頁之間發布了新版：下一頁的第一筆是上一頁的最後一筆。
      final service = _FakeService([
        _page(_versions(99, 12)),
        _page(_versions(88, 12), last: true),
      ]);
      await _pumpPage(tester, service);

      expect(service.pages, [1, 2]);
      expect(find.text('v0.2.88'), findsOneWidget);
      expect(find.textContaining('v0.2.'), findsNWidgets(23));
    });

    testWidgets('keeps reading while the list is too short to scroll', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(393, 852) * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final service = _FakeService([
        _page(_versions(99, 2)),
        _page(_versions(97, 6)),
        _page(_versions(91, 6)),
        _page(_versions(85, 6), last: true),
      ]);
      await _pumpPage(tester, service);

      // 只看正式版時第一頁只有兩版，放不滿畫面、捲不動：不等捲動就接著讀，
      // 湊滿一批、捲得動了就停。
      expect(service.pages, [1, 2, 3]);
      expect(find.text('v0.2.99'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(service.pages, [1, 2, 3]);
    });

    testWidgets('a pushed page reads older versions the same way', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(393, 852) * 3;
      tester.view.devicePixelRatio = 3;
      addTearDown(tester.view.reset);
      final service = _FakeService([
        _page(_versions(99, 12)),
        _page(_versions(87, 12), last: true),
      ]);
      // 不關動畫：換頁動畫要真的播，清單才走進場骨架那條路。
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: Center(
                child: TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute<void>(
                      builder: (_) => ReleaseNotesPage(
                        service: service,
                        preferences: UpdatePreferences(),
                      ),
                    ),
                  ),
                  child: const Text('開啟'),
                ),
              ),
            ),
          ),
        ),
      );
      // 底部的小轉圈一直轉，pumpAndSettle 等不完：一幀一幀推三秒（進場一段接
      // 一段、各等一幀，步子太大走不完）。
      Future<void> settle() async {
        for (var i = 0; i < 180; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
      }

      Future<void> scrollToEnd() async {
        await tester.drag(
          find.byType(Scrollable).last,
          const Offset(0, -20000),
        );
        await settle();
      }

      await tester.tap(find.text('開啟'));
      await settle();
      expect(find.text('v0.2.99'), findsOneWidget);
      expect(service.pages, [1]);

      await scrollToEnd();
      await scrollToEnd();
      expect(service.pages, [1, 2]);
      expect(find.text('v0.2.76'), findsOneWidget);
    });

    testWidgets('leaving the page stops reading further pages', (tester) async {
      final pending = Completer<ReleaseNotesBatch>();
      final service = _FakeService([pending.future, _page(_versions(97, 12))]);
      await tester.pumpWidget(
        MaterialApp(
          home: ReleaseNotesPage(
            service: service,
            preferences: UpdatePreferences(),
          ),
        ),
      );
      await tester.pump();
      await tester.pumpWidget(const MaterialApp(home: SizedBox()));

      pending.complete(_page(_versions(99, 2)));
      await tester.pumpAndSettle();
      expect(service.pages, [1]);
    });
  });
}
