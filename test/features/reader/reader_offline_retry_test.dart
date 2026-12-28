// 手機沒有網路時開書：說明原因，連上後替讀者重試正在看的這一章一次。
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/chapter_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/features/reader/screen/offline_retry.dart';
import 'package:night_reader/features/reader/screen/reader_page.dart';
import 'package:night_reader/features/reader/text_view/overlay/reader_unavailable_message.dart';

import '../../support/reader_ready.dart' show visibleReaderBlocks;
import '../../support/app_harness.dart';
import '../../support/device_network.dart';
import '../../support/navigation_budget.dart';

const _generic = '閱讀內容暫時無法顯示，請稍後再試';

void main() {
  late FakeWebsite site;
  late FakeDeviceNetwork phone;

  Future<void> openBook(
    WidgetTester tester, {
    bool? online = false,
    bool reachable = false,
    bool withContent = false,
    bool withToc = true,
  }) async {
    setUpPhone(tester);
    phone = FakeDeviceNetwork(online: online);
    site = FakeWebsite(
      html: '<div id="content"><p>${chapterText(2)}</p></div>',
      reachable: reachable,
    );
    await tester.runAsync(() async {
      // 書架下載在離線時也會等連線，和閱讀器共用同一個系統通知。
      // 暫停背景下載才能單獨驗證閱讀器離開時已取消登記。
      await setUpApp(prefs: {PreferKey.downloadsPausedAll: true});
      await seedLibrary(withContent: withContent);
      if (!withToc) {
        final books = await getIt<BookDao>().getInBookshelf();
        for (final book in books) {
          await getIt<ChapterDao>().deleteByBook(book.bookUrl);
        }
      }
      await getIt<BookSourceDao>().upsert(
        BookSource.fromJson({
          'bookSourceUrl': kOrigin,
          'bookSourceName': '範例書閣',
          'ruleContent': {'content': 'id.content@html'},
        }),
      );
      await site.install();
    });
    await pumpApp(tester);
    await rest(tester);
    await tester.tap(find.text('夜雨聽書').first);
    await rest(tester);
    await waitForText(tester);
    await rest(tester);
  }

  testWidgets('沒有網路時打開：說手機沒有網路，連上後自己接回來', (tester) async {
    await openBook(tester);
    expect(find.text(offlineTitle), findsOneWidget);
    expect(find.text(offlineHint), findsOneWidget);
    for (final label in ['重試', '換源', '單章借源']) {
      expect(find.text(label), findsOneWidget);
    }

    site.reachable = true;
    await phone.change(true);
    await rest(tester);
    await waitForText(tester);
    await rest(tester);
    expect(find.byType(ReaderUnavailableMessage), findsNothing);
    expect(visibleReaderBlocks(), isNotEmpty);
    await tearDownApp(tester);
  });

  testWidgets('連上後仍打不開：照一般失敗，網路再斷再連也不重試；自己按重試才重新算', (tester) async {
    await openBook(tester);
    await phone.change(true);
    await rest(tester);
    await rest(tester);
    expect(find.text(_generic), findsOneWidget);
    expect(find.text(offlineTitle), findsNothing);
    final requests = site.requests;
    await phone.change(false);
    await rest(tester);
    await phone.change(true);
    await rest(tester);
    await rest(tester);
    expect(site.requests, requests);

    await phone.change(false);
    await tester.tap(find.text('重試'));
    await rest(tester);
    await rest(tester);
    expect(find.text(offlineTitle), findsOneWidget);
    await tearDownApp(tester);
  });

  testWidgets('有網路但網站壞掉、或查不到網路狀態：照舊，不自動重試', (tester) async {
    await openBook(tester, online: null);
    expect(find.text(_generic), findsOneWidget);
    await phone.change(true);
    await tester.tap(find.text('重試'));
    await rest(tester);
    await rest(tester);
    expect(find.text(_generic), findsOneWidget);
    final requests = site.requests;
    await rest(tester);
    await rest(tester);
    expect(site.requests, requests);
    await tearDownApp(tester);
  });

  testWidgets('書源接住連線失敗、只回空的目錄：一樣說沒有網路', (tester) async {
    await openBook(tester, reachable: true, withToc: false);
    expect(find.text(offlineTitle), findsOneWidget);
    await tearDownApp(tester);
  });

  testWidgets('連上時已經離開閱讀器：不重試', (tester) async {
    await openBook(tester);
    expect(phone.calls, ['watch']);
    await tester.tap(find.byTooltip('返回').hitTestable());
    await rest(tester);
    expect(find.byType(ReaderPage), findsNothing);
    expect(phone.calls, ['watch', 'unwatch'], reason: '離開後不再聽網路');
    final requests = site.requests;
    await phone.change(true);
    await rest(tester);
    await rest(tester);
    expect(site.requests, requests);
    expect(phone.calls, ['watch', 'unwatch'], reason: '連上後也不重新登記');
    await tearDownApp(tester);
  });

  testWidgets('已下載的章節沒有網路照樣讀', (tester) async {
    await openBook(tester, withContent: true);
    expect(find.byType(ReaderUnavailableMessage), findsNothing);
    expect(visibleReaderBlocks(), isNotEmpty);
    await tearDownApp(tester);
  });
}
