import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:dio/dio.dart';
import 'package:file/file.dart' as pkgfile;
import 'package:file/local.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:get_it/get_it.dart';
import 'package:night_reader/core/database/dao/book_source_dao.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/network_service.dart';
import 'package:night_reader/core/storage/source_cover_loader.dart';
import 'package:night_reader/shared/widgets/book/book_cover_widget.dart';
import 'package:night_reader/shared/widgets/skeleton/cover_reveal.dart';
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_reveal.dart';

import '../../../features/comic_reader/comic_test_pages.dart';
import '../../../support/device_network.dart';
import '../../../support/real_work.dart';
import '../../../test_helper.dart';

/// 1×1 的 PNG。
final _png = Uint8List.fromList([
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, //
  0x49, 0x48, 0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, //
  0x08, 0x02, 0x00, 0x00, 0x00, 0x90, 0x77, 0x53, 0xDE, 0x00, 0x00, 0x00, //
  0x0C, 0x49, 0x44, 0x41, 0x54, 0x08, 0xD7, 0x63, 0xF8, 0xCF, 0xC0, 0x00, //
  0x00, 0x03, 0x01, 0x01, 0x00, 0x18, 0xDD, 0x8D, 0xB0, 0x00, 0x00, 0x00, //
  0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82, //
]);

void main() {
  late Directory dir;
  late String coverUrl;
  late String otherUrl;

  setUp(() async {
    BookCoverWidget.forgetFailedCovers();
    // 網路封面讀的是磁碟快取；測試不讀真的網路，換成兩個測試各自決定的假
    // 快取（「等一頁封面」那組在群組的 setUp 再換成自己的）。
    CachedNetworkImageProvider.defaultCacheManager = _UnavailableCache();
    imageCache
      ..clear()
      ..clearLiveImages();
    dir = Directory.systemTemp.createTempSync('night_reader_cover_');
    final file = File('${dir.path}/cover.png')..writeAsBytesSync(_png);
    coverUrl = Uri.file(file.path).toString();
    final other = File('${dir.path}/other.png')..writeAsBytesSync(_png);
    otherUrl = Uri.file(other.path).toString();
  });

  tearDown(() => dir.deleteSync(recursive: true));

  Widget cover(String? url, {String? origin}) => MaterialApp(
    home: Center(
      child: BookCoverWidget(bookName: '書', coverUrl: url, origin: origin),
    ),
  );

  /// 讓檔案讀取與解碼在真實事件迴圈上跑完，再畫出來。
  Future<void> settleIo(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await waitForRealWork(
        tester,
        noPendingImages,
        limit: const Duration(milliseconds: 20),
      );
      await tester.pump();
    }
  }

  /// 離某個元件最近的 [FadeTransition] 此刻的透明度。
  double opacityAbove(WidgetTester tester, Finder finder) => tester
      .widget<FadeTransition>(
        find.ancestor(of: finder, matching: find.byType(FadeTransition)).first,
      )
      .opacity
      .value;

  /// 換封面時每張封面是一層（以那張圖為 key），這一層此刻的透明度。
  double layerOpacity(WidgetTester tester, Finder finder) {
    final layer = find
        .ancestor(
          of: finder,
          matching: find.byWidgetPredicate(
            (w) =>
                w is KeyedSubtree && w.key is ValueKey<(String, CoverPicture)>,
          ),
        )
        .first;
    return tester
        .widget<FadeTransition>(
          find
              .descendant(of: layer, matching: find.byType(FadeTransition))
              .first,
        )
        .opacity
        .value;
  }

  /// 某個來源那一層的封面圖。
  Finder imageOf(String url) => find.descendant(
    of: find.byWidgetPredicate(
      (w) =>
          w is KeyedSubtree &&
          w.key == ValueKey(('cover', coverPictureOf(url, null))),
    ),
    matching: find.byType(RawImage),
  );

  testWidgets('a cover that fails to load fades the default cover in', (
    tester,
  ) async {
    await tester.pumpWidget(
      cover(Uri.file('${dir.path}/missing.png').toString()),
    );
    expect(find.byType(DefaultBookCover), findsNothing);
    await settleIo(tester);

    expect(find.byType(DefaultBookCover), findsOneWidget);
    expect(opacityAbove(tester, find.byType(DefaultBookCover)), lessThan(1));
    await tester.pump(AppMotion.fade ~/ 2);
    expect(
      opacityAbove(tester, find.byType(DefaultBookCover)),
      inExclusiveRange(0, 1),
    );
    await tester.pumpAndSettle();
    expect(opacityAbove(tester, find.byType(DefaultBookCover)), 1);
  });

  testWidgets('the same cover url from another source is tried again', (
    tester,
  ) async {
    const url = 'https://covers.example/a.jpg';
    await tester.pumpWidget(cover(url, origin: 'https://a.example'));
    await settleIo(tester);
    await tester.pumpAndSettle();
    expect(find.byType(DefaultBookCover), findsOneWidget);

    // 換一個書源、同一個封面網址：A 的失敗不能讓 B 直接畫預設封面，要重新試
    // （兩個書源都不在測試的資料庫裡，都會失敗）。
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(cover(url, origin: 'https://b.example'));
    expect(find.byType(Image), findsOneWidget);
    expect(find.byType(DefaultBookCover), findsNothing);

    await settleIo(tester);
    await tester.pumpAndSettle();
    expect(find.byType(DefaultBookCover), findsOneWidget);
  });

  test('預設圖和直接讀取的封面不隨書源改變', () {
    for (final url in [null, ' ', 'memory://a', 'local:///a', 'file:///a']) {
      expect(
        coverPictureOf(url, 'https://a.example'),
        coverPictureOf(url, null),
      );
    }
    expect(coverPictureOf('https://covers.example/a.jpg', '').origin, isNull);
  });

  for (final (kind, url) in [
    ('一般網址', 'https://covers.example/a.jpg'),
    ('整段程式', "@js:'https://covers.example/a.jpg'"),
    ('運算式', "{{'https://covers.example/a.jpg'}}"),
  ]) {
    testWidgets('同一個封面（$kind）換了書源，舊的那張留到新的解碼好才淡換', (tester) async {
      const from = 'https://a.example', to = 'https://b.example';
      GetIt.instance.registerSingleton<BookSourceDao>(
        _FakeSourceDao([
          for (final origin in [from, to])
            BookSource(
              bookSourceUrl: origin,
              bookSourceName: '書源',
              header: '{"Referer":"$origin/"}',
            ),
        ]),
      );
      addTearDown(() => GetIt.instance.unregister<BookSourceDao>());
      SourceCoverLoader.clearSourcesForTest();
      addTearDown(SourceCoverLoader.clearSourcesForTest);
      final cache = _DiskCache();
      CachedNetworkImageProvider.defaultCacheManager = cache;
      for (final (origin, width) in [(from, 30), (to, 20)]) {
        final file = File('${dir.path}/$width.png')
          ..writeAsBytesSync(stripedPng(width, 70, 0x112233, 0x445566));
        cache.onDevice[SourceCoverLoader.sourceKey(origin, url)] = file.path;
      }
      List<int?> widths() => [
        for (final image in tester.widgetList<RawImage>(find.byType(RawImage)))
          image.image?.width,
      ];

      await tester.pumpWidget(cover(url, origin: from));
      await settleIo(tester);
      await tester.pumpAndSettle();
      expect(widths(), [30]);

      await tester.pumpWidget(cover(url, origin: to));
      expect(widths(), [30, null], reason: '新的還沒解碼，舊的照畫');
      await settleIo(tester);
      await tester.pumpAndSettle();
      expect(widths(), [20]);
    });
  }

  testWidgets('switching to the default cover crossfades', (tester) async {
    await tester.pumpWidget(cover(coverUrl));
    await settleIo(tester);
    await tester.pumpAndSettle();
    expect(find.byType(RawImage), findsOneWidget);
    expect(find.byType(DefaultBookCover), findsNothing);

    await tester.pumpWidget(cover(null));
    await tester.pump(AppMotion.fade ~/ 2);
    // 舊封面還在底下，預設封面淡入到一半。
    expect(find.byType(RawImage), findsOneWidget);
    expect(
      layerOpacity(tester, find.byType(DefaultBookCover)),
      inExclusiveRange(0, 1),
    );

    await tester.pumpAndSettle();
    expect(find.byType(RawImage), findsNothing);
    expect(layerOpacity(tester, find.byType(DefaultBookCover)), 1);
  });

  testWidgets('the old cover stays until the new one is decoded', (
    tester,
  ) async {
    await tester.pumpWidget(cover(null));
    await tester.pumpWidget(cover(coverUrl));
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
    // 新圖還沒讀好：舊封面照常畫著，新的那層全透明。
    expect(find.byType(DefaultBookCover), findsOneWidget);
    expect(layerOpacity(tester, find.byType(DefaultBookCover)), 1);
    expect(layerOpacity(tester, find.byType(RawImage)), 0);

    await settleIo(tester);
    await tester.pump(const Duration(milliseconds: 60));
    expect(find.byType(DefaultBookCover), findsOneWidget);
    expect(layerOpacity(tester, find.byType(RawImage)), inExclusiveRange(0, 1));

    await tester.pumpAndSettle();
    expect(find.byType(DefaultBookCover), findsNothing);
    expect(layerOpacity(tester, find.byType(RawImage)), 1);
  });

  testWidgets('a rebuild while the fallback fades in keeps fading', (
    tester,
  ) async {
    final missing = Uri.file('${dir.path}/missing.png').toString();
    await tester.pumpWidget(cover(missing));
    await settleIo(tester);
    await tester.pump(AppMotion.fade ~/ 4);
    final before = opacityAbove(tester, find.byType(DefaultBookCover));
    expect(before, inExclusiveRange(0, 1));

    // 父層因為別的原因重建（搜尋結果陸續進來）：淡入接著播，不會一下到位。
    await tester.pumpWidget(cover(missing));
    expect(opacityAbove(tester, find.byType(DefaultBookCover)), before);
    await tester.pump(AppMotion.fade ~/ 4);
    expect(
      opacityAbove(tester, find.byType(DefaultBookCover)),
      inExclusiveRange(before, 1),
    );
    await tester.pumpAndSettle();
    expect(opacityAbove(tester, find.byType(DefaultBookCover)), 1);
  });

  testWidgets('a known failed cover shows the default cover right away', (
    tester,
  ) async {
    final missing = Uri.file('${dir.path}/missing.png').toString();
    await tester.pumpWidget(cover(missing));
    await settleIo(tester);
    await tester.pumpAndSettle();

    // 換一個新的封面元件（例如清單重新建立）：記得載不到，不再重抓、不再淡。
    await tester.pumpWidget(const SizedBox());
    await tester.pumpWidget(cover(missing));
    expect(find.byType(DefaultBookCover), findsOneWidget);
    expect(opacityAbove(tester, find.byType(DefaultBookCover)), 1);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('switching back before the new cover decodes keeps the old one', (
    tester,
  ) async {
    await tester.pumpWidget(cover(null));
    await tester.pumpWidget(cover(coverUrl));
    await tester.pump(const Duration(milliseconds: 100));
    expect(layerOpacity(tester, find.byType(DefaultBookCover)), 1);

    // 新圖還沒解碼就切回來：畫面上本來就是預設封面，照常畫著、不重新淡入。
    await tester.pumpWidget(cover(null));
    expect(layerOpacity(tester, find.byType(DefaultBookCover)), 1);
    expect(find.byType(Image), findsNothing);
    await tester.pump(const Duration(milliseconds: 60));
    expect(layerOpacity(tester, find.byType(DefaultBookCover)), 1);
    expect(tester.hasRunningAnimations, isFalse);
  });

  testWidgets('switching back mid-crossfade fades the new cover back out', (
    tester,
  ) async {
    await tester.pumpWidget(cover(null));
    await tester.pumpWidget(cover(coverUrl));
    await settleIo(tester);
    await tester.pump(AppMotion.fade ~/ 2);
    final half = layerOpacity(tester, imageOf(coverUrl));
    expect(half, inExclusiveRange(0, 1));

    await tester.pumpWidget(cover(null));
    // 從畫面上的樣子接著換：預設封面一直在底下，新圖從一半淡回去。
    expect(layerOpacity(tester, find.byType(DefaultBookCover)), 1);
    expect(layerOpacity(tester, imageOf(coverUrl)), half);
    await tester.pump(AppMotion.fade ~/ 2);
    expect(layerOpacity(tester, imageOf(coverUrl)), inExclusiveRange(0, half));

    await tester.pumpAndSettle();
    expect(find.byType(RawImage), findsNothing);
    expect(layerOpacity(tester, find.byType(DefaultBookCover)), 1);
  });

  testWidgets('a third cover mid-crossfade continues from what is drawn', (
    tester,
  ) async {
    await tester.pumpWidget(cover(null));
    await tester.pumpWidget(cover(coverUrl));
    await settleIo(tester);
    await tester.pump(AppMotion.fade ~/ 2);
    final half = layerOpacity(tester, imageOf(coverUrl));
    expect(half, inExclusiveRange(0, 1));

    // 換到第三張：底下的預設封面與淡到一半的那張都照畫，新的解碼好才淡入。
    await tester.pumpWidget(cover(otherUrl));
    expect(layerOpacity(tester, find.byType(DefaultBookCover)), 1);
    expect(layerOpacity(tester, imageOf(coverUrl)), half);
    await tester.pump(const Duration(milliseconds: 100));
    expect(layerOpacity(tester, find.byType(DefaultBookCover)), 1);
    expect(layerOpacity(tester, imageOf(coverUrl)), half);

    await settleIo(tester);
    await tester.pump(AppMotion.fade ~/ 2);
    expect(layerOpacity(tester, imageOf(coverUrl)), half);
    expect(layerOpacity(tester, imageOf(otherUrl)), inExclusiveRange(0, 1));

    await tester.pumpAndSettle();
    expect(find.byType(DefaultBookCover), findsNothing);
    expect(imageOf(coverUrl), findsNothing);
    expect(layerOpacity(tester, imageOf(otherUrl)), 1);
  });

  group('waiting for a page of covers', () {
    // 網路封面讀的是 CachedNetworkImageProvider 的磁碟快取；換成假的，測試
    // 決定哪些網址算已經在手機裡、什麼時候讀到（這個檔案裡其他測試不讀網路
    // 封面，不必換回去）。
    late _DiskCache cache;
    setUp(
      () =>
          CachedNetworkImageProvider.defaultCacheManager = cache = _DiskCache(),
    );

    Widget page({
      required bool loading,
      CoverWait wait = CoverWait.onDevice,
      List<String>? urls,
      String? origin,
    }) => MaterialApp(
      home: Scaffold(
        body: SkeletonSwitcher(
          loading: loading,
          waitForCovers: wait,
          skeleton: const SkeletonBox(width: 40, height: 40),
          builder: (_) => Row(
            children: [
              for (final url in urls ?? [coverUrl, otherUrl])
                BookCoverWidget(bookName: '書', coverUrl: url, origin: origin),
            ],
          ),
        ),
      ),
    );

    const network = 'https://covers.example/a.jpg';

    double revealed(WidgetTester tester) => tester
        .widget<SkeletonRevealLayer>(find.byKey(const ValueKey('content')))
        .presence
        .value;

    /// 讓檔案真的讀完、解碼好，直到開始換場。
    Future<void> untilRevealing(WidgetTester tester) async {
      for (var i = 0; i < 200 && revealed(tester) == 0; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(revealed(tester), greaterThan(0));
    }

    bool allDrawn() => find
        .byType(RawImage)
        .evaluate()
        .every((element) => (element.widget as RawImage).image != null);

    testWidgets('covers already on the phone hold the reveal however slowly '
        'they decode, then appear with the page instead of fading in later', (
      tester,
    ) async {
      await tester.pumpWidget(page(loading: true));
      await tester.pumpWidget(page(loading: false));
      // 檔案還沒讀到（不讓出真實時間）：等多久都不換場，原本 300ms 就換了。
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(revealed(tester), 0, reason: '封面還畫不出來，骨架照常呼吸');
      expect(find.byType(SkeletonBox), findsOneWidget);

      // 讀到、解碼好：換場開始時兩張封面都已經畫得出來，之後不再各自淡入。
      await untilRevealing(tester);
      expect(find.byType(RawImage), findsNWidgets(2));
      expect(allDrawn(), isTrue, reason: '換場開始時封面都到位');
      for (var i = 0; i < 50; i++) {
        await tester.pump(const Duration(milliseconds: 16));
        for (final fade in tester.renderObjectList<RenderAnimatedOpacity>(
          find.descendant(
            of: find.byType(BookCoverWidget),
            matching: find.byType(AnimatedOpacity),
          ),
        )) {
          expect(fade.opacity.value, 1, reason: '封面跟著整頁出現，不另外淡入');
        }
      }
      expect(find.byType(SkeletonBox), findsNothing);
    });

    testWidgets('a network cover already in the disk cache holds the reveal '
        'until it is drawn', (tester) async {
      cache.onDevice[network] = Uri.parse(coverUrl).toFilePath();
      await tester.pumpWidget(page(loading: true, urls: [network]));
      await tester.pumpWidget(page(loading: false, urls: [network]));
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(revealed(tester), 0, reason: '手機裡有的封面讀得再慢都等');

      cache.release(network);
      await untilRevealing(tester);
      expect(allDrawn(), isTrue, reason: '換場開始時封面已經到位');
    });

    testWidgets('a source cover already in the disk cache for its source '
        'holds the reveal until it is drawn', (tester) async {
      const origin = 'https://source.example';
      GetIt.instance.registerSingleton<BookSourceDao>(
        _FakeSourceDao([
          BookSource(
            bookSourceUrl: origin,
            bookSourceName: '書源',
            header: '{"Referer":"$origin/"}',
          ),
        ]),
      );
      addTearDown(() => GetIt.instance.unregister<BookSourceDao>());
      cache.onDevice[SourceCoverLoader.sourceKey(origin, network)] = Uri.parse(
        coverUrl,
      ).toFilePath();

      await tester.pumpWidget(
        page(loading: true, urls: [network], origin: origin),
      );
      await tester.pumpWidget(
        page(loading: false, urls: [network], origin: origin),
      );
      for (var i = 0; i < 60; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(revealed(tester), 0, reason: '照書源抓的封面在快取裡也等');

      await untilRevealing(tester);
      expect(allDrawn(), isTrue, reason: '換場開始時封面已經到位');
    });

    for (final (label, needsHeader, cachedForSource, expired, wait) in [
      ('已不需要標頭，只有舊的書源專用檔', false, true, false, false),
      ('改成需要標頭，只有舊的一般檔', true, false, false, false),
      ('不需要標頭且已有一般檔', false, false, false, true),
      ('不需要標頭但一般檔已過期', false, false, true, false),
    ]) {
      testWidgets('$label，換場只等這次會用到的檔案', (tester) async {
        const origin = 'https://source.example';
        SourceCoverLoader.clearSourcesForTest();
        addTearDown(SourceCoverLoader.clearSourcesForTest);
        setupTestDI();
        GetIt.instance.registerSingleton<BookSourceDao>(
          _FakeSourceDao([
            BookSource(
              bookSourceUrl: origin,
              bookSourceName: '書源',
              header: needsHeader ? '{"Referer":"$origin/"}' : null,
            ),
          ]),
        );
        addTearDown(() => GetIt.instance.reset());
        final site = _HeldSite();
        await tester.runAsync(() => NetworkService().init(ephemeral: true));
        final client = NetworkService().dio;
        final previous = client.httpClientAdapter;
        client.httpClientAdapter = site;
        addTearDown(() => client.httpClientAdapter = previous);

        final sourceKey = SourceCoverLoader.sourceKey(origin, network);
        final file = Uri.parse(coverUrl).toFilePath();
        cache.expired = expired;
        cache.onDevice[cachedForSource ? sourceKey : network] = file;
        await tester.pumpWidget(
          page(loading: true, urls: [network], origin: origin),
        );
        await tester.pumpWidget(
          page(loading: false, urls: [network], origin: origin),
        );
        for (var i = 0; i < 120; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
        final during = revealed(tester);
        expect(site.requested, needsHeader);
        expect(cache.general, needsHeader ? isEmpty : [network]);
        if (needsHeader) {
          site.release.complete();
          // 換場已完成，測試仍須推進重試的計時，等到確實改畫預設圖。
          for (var i = 0; i < 6 && !noPendingImages(); i++) {
            await tester.pump(const Duration(seconds: 2));
          }
        } else {
          cache.onDevice[network] = file;
          cache.release(network);
        }
        await settleIo(tester);
        await tester.pumpAndSettle();
        expect(revealed(tester), 1);
        expect(during, wait ? 0 : 1);
        expect(
          cache.checked,
          isNot(contains(needsHeader ? network : sourceKey)),
        );
        expect(
          find.byType(needsHeader ? DefaultBookCover : RawImage),
          findsOneWidget,
        );
      });
    }

    testWidgets('a network cover that is not on the phone does not hold the '
        'shelf', (tester) async {
      // 要上網抓：一直抓不到也不等。
      await tester.pumpWidget(page(loading: true, urls: [network]));
      await tester.pumpWidget(page(loading: false, urls: [network]));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(revealed(tester), greaterThan(0), reason: '要上網抓的封面不等');
    });

    testWidgets('other pages still wait briefly for any cover, network '
        'included, and let it fade in later', (tester) async {
      await tester.pumpWidget(
        page(loading: true, wait: CoverWait.brief, urls: [network]),
      );
      await tester.pumpWidget(
        page(loading: false, wait: CoverWait.brief, urls: [network]),
      );
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(revealed(tester), 0, reason: '最多等 0.3 秒，網路封面也等');
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(revealed(tester), greaterThan(0), reason: '0.3 秒到了就換場');
    });
  });
}

/// 什麼都沒有的磁碟快取：一般圖片一律當成不在手機裡、也抓不到（測試不連
/// 網路）。
class _UnavailableCache implements BaseCacheManager {
  @override
  Future<pkgfile.File> getSingleFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) async => throw const SocketException('沒有快取');

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 資料庫裡的書源：只認 [sources] 的網址。
class _FakeSourceDao extends Fake implements BookSourceDao {
  _FakeSourceDao(this.sources);

  final List<BookSource> sources;

  @override
  Future<BookSource?> getByUrl(String url) async =>
      sources.where((source) => source.bookSourceUrl == url).firstOrNull;
}

/// 網路封面的磁碟快取：[onDevice] 裡的網址算已經存在手機裡；讀取（不論
/// 從快取或網路）要等測試 [release] 才完成，不放行就一直讀不到。
class _DiskCache implements BaseCacheManager {
  /// 網址 → 快取檔案的路徑。
  final Map<String, String> onDevice = {};
  final Map<String, Completer<String>> _reads = {};
  bool expired = false;
  final checked = <String>[];
  final general = <String>[];

  @override
  Future<pkgfile.File> getSingleFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) async {
    general.add(key ?? url);
    final path = await (_reads[key ?? url] ??= Completer<String>()).future;
    return const LocalFileSystem().file(path);
  }

  void release(String url) =>
      (_reads[url] ??= Completer<String>()).complete(onDevice[url]);

  FileInfo _info(String path, String url) => FileInfo(
    const LocalFileSystem().file(path),
    FileSource.Cache,
    DateTime(expired ? 2000 : 2100),
    url,
  );

  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) async {
    checked.add(key);
    final path = onDevice[key];
    return path == null ? null : _info(path, key);
  }

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) async* {
    final path = await (_reads[url] ??= Completer<String>()).future;
    yield _info(path, url);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// 需要書源標頭的圖片暫時抓不到，放行後回報連線失敗。
class _HeldSite extends FakeWebsite {
  _HeldSite() : super(reachable: false);

  final release = Completer<void>();
  bool requested = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requested = true;
    await release.future;
    return super.fetch(options, requestStream, cancelFuture);
  }
}
