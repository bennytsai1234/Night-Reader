// 封面維持原圖比例縮小解碼，極長的圖不超過上限，解不開的畫預設封面。

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:file/file.dart' as pkgfile;
import 'package:file/local.dart';
import 'package:flutter/material.dart';
import 'package:flutter_cache_manager/flutter_cache_manager.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/book_detail/widgets/book_cover_ambience.dart';
import 'package:night_reader/shared/widgets/book/book_cover_widget.dart';
import 'package:night_reader/shared/widgets/book/cover_sized_image.dart';
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';
import 'package:night_reader/shared/widgets/skeleton/cover_reveal.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_reveal.dart';
import 'package:path_provider/path_provider.dart';

import '../../../features/comic_reader/comic_test_pages.dart';
import '../../../support/picture_bytes.dart';
import '../../../support/real_work.dart';

/// 測試的書封格子（像素）。
const _slot = (width: 200, height: 280);
const _budget = 4 * 200 * 280;

void main() {
  late Directory dir;
  setUp(() {
    BookCoverWidget.forgetFailedCovers();
    imageCache
      ..clear()
      ..clearLiveImages();
    dir = Directory.systemTemp.createTempSync('night_reader_cover_size_');
  });
  tearDown(() => dir.deleteSync(recursive: true));

  bool drawn() => find
      .byWidgetPredicate((widget) => widget is RawImage && widget.image != null)
      .evaluate()
      .isNotEmpty;

  Future<void> settle(WidgetTester tester, {bool Function()? shown}) =>
      settleImages(
        tester,
        frame: const Duration(milliseconds: 50),
        shown: shown,
      );

  Widget cover(String url) => Center(
    child: BookCoverWidget(
      bookName: '書',
      coverUrl: url,
      width: _slot.width.toDouble(),
      height: _slot.height.toDouble(),
    ),
  );

  Future<void> show(
    WidgetTester tester,
    Widget child, {
    bool Function()? shown,
  }) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(home: child));
    await settle(tester, shown: shown);
  }

  (int, int) decoded(WidgetTester tester) {
    final image = tester.widget<RawImage>(find.byType(RawImage)).image!;
    return (image.width, image.height);
  }

  String write(String name, Uint8List bytes) {
    final file = File('${dir.path}/$name')..writeAsBytesSync(bytes);
    return 'local://${file.path}';
  }

  /// 深色底中央一個圓的圖。
  Future<Uint8List> circlePng(int width, int height) {
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder)
      ..drawColor(const Color(0xFF102030), BlendMode.src)
      ..drawCircle(
        Offset(width / 2, height / 2),
        (width < height ? width : height) * 0.3,
        Paint()..color = const Color(0xFFFFFFFF),
      );
    return pictureBytes(recorder, width, height);
  }

  /// 畫面上中央那個圓的寬與高。
  Future<(int, int)> circleOnScreen(WidgetTester tester) async {
    final image = tester.widget<RawImage>(find.byType(RawImage)).image!;
    final slot = tester.getSize(find.byType(RawImage));
    final fitted = applyBoxFit(
      BoxFit.cover,
      Size(image.width.toDouble(), image.height.toDouble()),
      slot,
    );
    final data = await tester.runAsync(() => image.toByteData());
    bool white(int x, int y) => data!.getUint8((y * image.width + x) * 4) > 128;
    var across = 0, down = 0;
    for (var x = 0; x < image.width; x++) {
      if (white(x, image.height ~/ 2)) across++;
    }
    for (var y = 0; y < image.height; y++) {
      if (white(image.width ~/ 2, y)) down++;
    }
    return (
      (across * fitted.destination.width / fitted.source.width).round(),
      (down * fitted.destination.height / fitted.source.height).round(),
    );
  }

  for (final (width, height, size) in [
    (800, 800, (280, 280)),
    (1200, 675, (498, 280)),
    (600, 840, (200, 280)),
    (300, 420, (200, 280)),
  ]) {
    testWidgets('$width×$height 的封面維持比例，裁切不壓扁', (tester) async {
      final bytes = await tester.runAsync(() => circlePng(width, height));
      await show(tester, cover(write('a.png', bytes!)));
      expect(decoded(tester), size);
      final (across, down) = await circleOnScreen(tester);
      expect(across, closeTo(down, 3), reason: '圓還是圓的');
    });
  }

  testWidgets('比書封小的圖不放大', (tester) async {
    await show(
      tester,
      cover(write('a.png', stripedPng(60, 84, 0x112233, 0x445566))),
    );
    expect(decoded(tester), (60, 84));
  });

  for (final (width, height) in [(12000, 480), (360, 12000)]) {
    testWidgets('$width×$height 的封面解碼後不超過格子的四倍像素', (tester) async {
      final bytes = await tester.runAsync(() => solidPng(width, height));
      await show(tester, cover(write('a.png', bytes!)));
      final (w, h) = decoded(tester);
      expect(w * h, lessThanOrEqualTo(_budget));
      expect(w * h, greaterThan(_budget * 0.95), reason: '沒有縮得比需要的小');
      expect(w / h, closeTo(width / height, width / height * 0.02));
      expect(find.byType(DefaultBookCover), findsNothing);
    });
  }

  for (final (width, height, expected) in [
    (1, 12000, (1, 5760)),
    (12000, 1, (5760, 1)),
  ]) {
    testWidgets('$width×$height 的靜圖短邊補成一像素後仍守住格子上限', (tester) async {
      final url = write('thin.gif', tinyGif(width, height));
      await show(
        tester,
        Center(
          child: BookCoverWidget(
            bookName: '書',
            coverUrl: url,
            width: 32,
            height: 45,
          ),
        ),
      );
      expect(decoded(tester), expected);
    });
  }

  for (final ratio in [1.0, 3.0]) {
    testWidgets('倍率 $ratio 的小格子不展開 2048×2048 動圖，也不阻擋換場', (tester) async {
      tester.view.devicePixelRatio = ratio;
      addTearDown(tester.view.reset);
      final url = write('large.gif', tinyGif(2048, 2048, frames: 2));
      final reveal = CoverReveal(CoverWait.onDevice);
      await tester.pumpWidget(
        MaterialApp(
          home: CoverRevealScope(
            reveal: reveal,
            child: Center(
              child: BookCoverWidget(
                bookName: '書',
                coverUrl: url,
                width: 50,
                height: 70,
              ),
            ),
          ),
        ),
      );
      var ready = false;
      final settled = reveal.settle().then((_) => ready = true);
      await settle(tester);
      expect(ready, isTrue);
      await settled;
      expect(find.byType(DefaultBookCover), findsOneWidget);
      expect(find.byType(RawImage), findsNothing);
    });
  }

  testWidgets('小格子擋下的動圖換到剛好放得下的格子照樣顯示', (tester) async {
    final url = write('fit.gif', tinyGif(300, 420, frames: 2));
    final results = <String>[];
    final tooLarge = <String>[];
    Widget slot(double side) => Center(
      child: BookCoverWidget(
        bookName: '書',
        coverUrl: url,
        onShown: (cover) => results.add(cover.url),
        onFailed: (_) => results.add('失敗'),
        onTooLarge: (cover) => tooLarge.add(cover.url),
        width: side,
        height: side * 1.4,
      ),
    );
    await show(tester, slot(50));
    expect(find.byType(DefaultBookCover), findsOneWidget);
    expect(results, isEmpty, reason: '格子太小不能算這個來源成功或失敗');
    expect(tooLarge, [url]);
    await show(tester, slot(150), shown: drawn);
    expect(results, [url]);
    expect(decoded(tester), (300, 420));
    expect(find.byType(DefaultBookCover), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('記憶體與網路封面同樣維持比例、同樣有上限', (tester) async {
    final (square, wide) = (await tester.runAsync(
      () async => (await solidPng(800, 800), await solidPng(12000, 480)),
    ))!;
    const memory = 'memory://cover', network = 'https://covers.example/a.png';
    final previous = CachedNetworkImageProvider.defaultCacheManager;
    CachedNetworkImageProvider.defaultCacheManager = _FileCache(
      write('wide.png', wide).replaceFirst('local://', ''),
    );
    addTearDown(
      () => CachedNetworkImageProvider.defaultCacheManager = previous,
    );
    await tester.runAsync(() async {
      final support = await getApplicationSupportDirectory();
      final folder = Directory('${support.path}/resource_cache')
        ..createSync(recursive: true);
      File('${folder.path}/${base64Url.encode(utf8.encode(memory))}.bin')
          .writeAsBytesSync(square);
    });
    await show(tester, cover(memory), shown: drawn);
    expect(decoded(tester), (280, 280));
    await show(tester, cover(network));
    final (w, h) = decoded(tester);
    expect(w * h, inInclusiveRange(_budget * 0.95, _budget));
  });

  testWidgets('只知道一邊、兩邊都不知道時也有上限', (tester) async {
    final bytes = await tester.runAsync(() => solidPng(360, 12000));
    final tall = MemoryImage(bytes!);
    await show(tester, Image(image: CoverSizedImage.slot(tall, width: 200)));
    final (w, h) = decoded(tester);
    expect(w * h, inInclusiveRange(4 * 200 * 200 * 0.95, 4 * 200 * 200));
    for (final provider in [
      CoverSizedImage.slot(tall),
      // 不設像素上限的（封面氛圍圖），長邊仍有上限。
      CoverSizedImage(tall, width: 320),
    ]) {
      await show(tester, Image(image: provider));
      expect(decoded(tester), (245, 8192));
    }
  });

  for (final (name, bytes) in [
    ('原圖 4000 萬像素的', tinyGif(8000, 5000)),
    ('大張的多格動圖', tinyGif(4096, 2304, frames: 2)),
    ('壞掉的', Uint8List.fromList(utf8.encode('不是圖片'))),
  ]) {
    testWidgets('$name封面改畫預設封面，換場不再等它', (tester) async {
      final url = write('a.gif', bytes);
      Widget page({required bool loading}) => MaterialApp(
        home: Scaffold(
          body: SkeletonSwitcher(
            loading: loading,
            waitForCovers: CoverWait.onDevice,
            skeleton: const SkeletonBox(width: 40, height: 40),
            builder: (_) => cover(url),
          ),
        ),
      );
      await tester.pumpWidget(page(loading: true));
      await tester.pumpWidget(page(loading: false));
      double revealed() => tester
          .widget<SkeletonRevealLayer>(find.byKey(const ValueKey('content')))
          .presence
          .value;
      for (var i = 0; i < 200 && revealed() < 1; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 5)),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(revealed(), 1);
      expect(find.byType(DefaultBookCover), findsOneWidget);
      expect(find.byType(RawImage), findsNothing);
    });
  }

  testWidgets('小張的動圖封面照樣顯示', (tester) async {
    await show(
      tester,
      cover(write('a.gif', tinyGif(300, 420, frames: 2))),
      shown: drawn,
    );
    expect(find.byType(DefaultBookCover), findsNothing);
    expect(tester.widget<RawImage>(find.byType(RawImage)).image, isNotNull);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('封面氛圍照寬縮小，太大的原圖改用預設封面', (tester) async {
    Widget ambience(String url) => SizedBox(
      width: 300,
      height: 300,
      child: BookCoverAmbience(coverUrl: url, bookName: '書'),
    );
    final tall = await tester.runAsync(() => solidPng(360, 12000));
    await show(tester, ambience(write('a.png', tall!)));
    expect(decoded(tester), (64, 2133));
    await show(tester, ambience(write('b.gif', tinyGif(8000, 5000))));
    expect(find.byType(DefaultBookCover), findsOneWidget);
  });
}

/// 什麼網址都給 [path] 這個檔的磁碟快取。
class _FileCache implements BaseCacheManager {
  _FileCache(this.path);

  final String path;

  FileInfo _info(String key) => FileInfo(
    const LocalFileSystem().file(path),
    FileSource.Cache,
    DateTime(2100),
    key,
  );

  @override
  Future<FileInfo?> getFileFromCache(
    String key, {
    bool ignoreMemCache = false,
  }) async => _info(key);

  @override
  Future<pkgfile.File> getSingleFile(
    String url, {
    String? key,
    Map<String, String>? headers,
  }) async => _info(url).file;

  @override
  Stream<FileResponse> getFileStream(
    String url, {
    String? key,
    Map<String, String>? headers,
    bool withProgress = false,
  }) => Stream.value(_info(url));

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
