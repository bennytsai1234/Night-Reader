import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/database/dao/search_book_dao.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source/book_source_service.dart';
import 'package:night_reader/features/book_detail/change_cover_provider.dart';
import 'package:night_reader/features/book_detail/change_cover_sheet.dart';
import 'package:night_reader/features/book_detail/source/book_detail_change_source_provider.dart';
import 'package:night_reader/features/book_detail/widgets/change_source_sheet.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/theme/custom_app_theme.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/chinese_dictionary.dart';
import '../../support/opener.dart';

/// 換源與換封面：滑入播完才讀書源、開始搜尋（ADR 0018），書源再多也只排
/// 輪得到的那幾個。
class _Sources extends Fake implements BookSourceDao {
  _Sources([this.count = 0]);

  final int count;

  /// 完整的書源讀了幾次；分組只看不含規則的那幾欄。
  int reads = 0;
  int partReads = 0;

  @override
  Future<List<BookSource>> getEnabledPart() async {
    partReads++;
    return _all;
  }

  @override
  Future<List<BookSource>> readEnabled({
    required bool Function(BookSource source) wanted,
    bool Function()? stopped,
  }) async {
    reads++;
    return _all.where(wanted).toList();
  }

  List<BookSource> get _all => [
    for (var i = 0; i < count; i++)
      BookSource(
        bookSourceUrl: 'https://s$i.example',
        bookSourceName: 's$i',
        bookSourceGroup: '分組',
        searchUrl: '/search?q={{key}}',
        ruleSearch: SearchRule(coverUrl: 'img@src'),
      ),
  ];
}

class _SearchCache extends Fake implements SearchBookDao {
  int reads = 0;

  @override
  Future<List<SearchBook>> getByNames(Iterable<String> names) async {
    reads++;
    return const [];
  }

  @override
  Future<List<SearchBook>> getEnabledWithCoverByNames(
    Iterable<String> names,
  ) async {
    reads++;
    return const [];
  }
}

class _Shelf extends Fake implements BookDao {
  @override
  Future<List<({String bookUrl, String name, String origin})>>
  getBookshelfKeys() async => const [];
}

/// 每個書源都不回應。
class _SilentSites extends Fake implements BookSourceService {
  int asked = 0;

  @override
  Future<List<SearchBook>> searchBooks(
    BookSource source,
    String key, {
    int page = 1,
    bool Function(String name, String author)? filter,
    bool Function(int size)? shouldBreak,
    CancelToken? cancelToken,
  }) {
    asked++;
    return Completer<List<SearchBook>>().future;
  }
}

void main() {
  final book = Book(
    bookUrl: 'https://old.example/book',
    origin: 'https://old.example',
    name: '甲書',
    author: '乙作者',
  );

  late _Sources sources;
  late _SearchCache cache;

  void register(_Sources dao) => GetIt.instance
    ..registerSingleton<BookSourceDao>(sources = dao)
    ..registerSingleton<SearchBookDao>(cache = _SearchCache())
    ..registerSingleton<BookDao>(_Shelf());

  setUpAll(loadChineseDictionary);
  setUp(() => SharedPreferences.setMockInitialValues({}));
  tearDown(() => GetIt.instance.reset());

  final sheets = <String, void Function(BuildContext context)>{
    '換源': (context) => unawaited(
      ChangeSourceSheet.showForSwitch(
        context: context,
        book: book,
        switchTo: (_, _) => throw UnimplementedError(),
      ),
    ),
    '換封面': (context) => unawaited(
      AppBottomSheet.showCustom<void>(
        context: context,
        isScrollControlled: true,
        builder: (_) => const ChangeCoverSheet(bookName: '甲書', author: '乙作者'),
      ),
    ),
  };

  for (final MapEntry(key: name, value: show) in sheets.entries) {
    Future<void> openHalfway(WidgetTester tester) async {
      register(_Sources());
      await pumpOpener(
        tester,
        show,
        theme: buildAppTheme(AppStyle.paper, Brightness.light),
      );
      await tester.tap(find.text('open'));
      await tester.pump();
      for (var i = 0; i < 6; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(tester.hasRunningAnimations, isTrue);
      expect(
        sources.reads + sources.partReads + cache.reads,
        0,
        reason: '還在滑入',
      );
    }

    testWidgets('$name：滑入播完才讀書源，只讀一次', (tester) async {
      await openHalfway(tester);
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
      expect(cache.reads, greaterThan(0));
      expect(sources.reads, 1);
    });

    testWidgets('$name：滑入途中關掉就不讀', (tester) async {
      await openHalfway(tester);
      tester.state<NavigatorState>(find.byType(Navigator)).pop();
      await tester.pumpAndSettle();
      expect(sources.reads + sources.partReads + cache.reads, 0);
      expect(tester.takeException(), isNull);
    });
  }

  /// 開始搜尋、第一批書源都送出為止，總共登記了幾件之後要接著做的事。
  Future<int> callbacksToStart(
    int count,
    void Function(_SilentSites sites) start,
  ) async {
    register(_Sources(count));
    final sites = _SilentSites();
    var registered = 0;
    runZoned(
      () => start(sites),
      zoneSpecification: ZoneSpecification(
        registerCallback: <R>(self, parent, zone, f) {
          registered++;
          return parent.registerCallback(zone, f);
        },
        registerUnaryCallback: <R, T>(self, parent, zone, f) {
          registered++;
          return parent.registerUnaryCallback(zone, f);
        },
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(sites.asked, greaterThan(0));
    await GetIt.instance.reset();
    return registered;
  }

  final searches = <String, void Function(_SilentSites sites)>{
    '換源': (sites) {
      final provider = BookDetailChangeSourceProvider(book, service: sites);
      addTearDown(provider.dispose);
    },
    '換封面': (sites) {
      final provider = ChangeCoverProvider(service: sites);
      addTearDown(provider.dispose);
      unawaited(provider.init('甲書', '乙作者'));
    },
  };

  for (final MapEntry(key: name, value: start) in searches.entries) {
    test('$name：書源再多，開始搜尋時也只排輪得到的那幾個', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      // 第一次還要讀設定，不算。
      await callbacksToStart(40, start);
      final few = await callbacksToStart(40, start);
      expect(await callbacksToStart(400, start), few);
    });
  }
}
