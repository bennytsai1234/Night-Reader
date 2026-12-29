import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/comic/comic_chapter_files.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/storage/bounded_zip_archive.dart';
import 'package:night_reader/features/comic_reader/comic_page_images.dart';
import 'package:night_reader/features/comic_reader/comic_page_source.dart';

import '../../support/archive_fixtures.dart';
import '../../support/real_work.dart';
import 'comic_test_pages.dart';

/// 每張圖都要等測試放行（[release]）才回，記著要了哪幾張、照什麼順序。
class _GatedSource implements ComicPageSource {
  final List<String> requested = [];
  final List<String> refreshed = [];
  final List<String> cancelled = [];
  final Map<String, Completer<Uint8List>> _pending = {};
  final Set<String> failing = {};
  final Uint8List _png = stripedPng(20, 40, 0x336699, 0x112233);

  @override
  Future<List<ComicPage>> pagesOf(
    int chapterIndex, {
    CancelToken? cancelToken,
  }) async => const [];

  @override
  Future<Uint8List> bytesOf(
    int chapterIndex,
    ComicPage page, {
    bool refresh = false,
    CancelToken? cancelToken,
  }) {
    if (refresh) refreshed.add(page.name);
    requested.add(page.name);
    final completer = _pending[page.name] = Completer<Uint8List>();
    cancelToken?.whenCancel.then((error) {
      cancelled.add(page.name);
      // 取消後同一張可能又要了一次：只放掉這一次的。
      if (identical(_pending[page.name], completer)) _pending.remove(page.name);
      if (!completer.isCompleted) completer.completeError(error);
    }).ignore();
    return completer.future;
  }

  void release(String name, {Uint8List? image}) {
    final completer = _pending.remove(name)!;
    if (failing.contains(name)) {
      completer.completeError(StateError('抓不到 $name'));
    } else {
      completer.complete(image ?? _png);
    }
  }

  @override
  String? webUrlOf(int chapterIndex, ComicPage page) => null;
}

ComicImageKey _key(String name) =>
    ComicImageKey(0, ComicPage(name: name, width: 20, height: 40), 20);

ComicImageKey _large(String name) =>
    ComicImageKey(0, ComicPage(name: name, width: 6000, height: 4000), 6000);

/// 解碼在引擎的執行緒，要等真的時間。引擎照順序解，之後才送出的幾張都解好了，
/// 前面的也就好了，電腦忙的時候不會等不夠。
Future<void> _settle(WidgetTester tester) => tester.runAsync(() async {
  final png = stripedPng(20, 40, 0x336699, 0x112233);
  for (var i = 0; i < 3; i++) {
    (await decodeImageFromList(png)).dispose();
  }
  await Future<void>.delayed(const Duration(milliseconds: 10));
});

void main() {
  testWidgets('初次讀線上漫畫只知道網址，取圖前就排隊，已知的小圖仍可先讀', (tester) async {
    final source = _GatedSource();
    final images = ComicPageImages(source: source);
    addTearDown(images.dispose);
    final unknown = [
      for (final url in ['a', 'b', 'c', 'd'])
        ComicImageKey(0, ComicPage(name: url), 1080),
    ];
    final small = _key('small');
    images.demand([...unknown, small], visibleCount: 4);
    await tester.pump();
    expect(source.requested, unorderedEquals(['a', 'small']));

    // 等上一張取完、解碼才送出下一張。捲走的 b 不再抓。
    images.demand([...unknown.skip(2), small], visibleCount: 2);
    source.release('a');
    source.release('small');
    await tester.pump();
    expect(source.requested.last, 'c');
    expect(source.requested, hasLength(3));
    source.release('c');
    await waitForRealWork(
      tester,
      () => images.isSettled(unknown[2]) && source.requested.length == 4,
      limit: const Duration(seconds: 2),
    );
    expect(source.requested.last, 'd');
    source.release('d');
    await waitForRealWork(
      tester,
      () => images.isSettled(unknown.last) && images.isSettled(small),
      limit: const Duration(seconds: 2),
    );
    expect(images.heldBytes, 3 * 20 * 40 * 4);
  });

  testWidgets('捲到遠處時，捲走的那張不再等網站回完，眼前這張馬上抓', (tester) async {
    final source = _GatedSource();
    final settled = <ComicImageKey>[];
    final images = ComicPageImages(source: source, onSettled: settled.add);
    addTearDown(images.dispose);
    final urls = [
      for (final url in ['a', 'b', 'far'])
        ComicImageKey(0, ComicPage(name: url), 20),
    ];
    final [a, b, far] = urls;
    images.demand([a, b], visibleCount: 1);
    await tester.pump();
    expect(source.requested, ['a']);

    images.demand([far], visibleCount: 1);
    await tester.pump();
    expect(source.cancelled, ['a']);
    expect(source.requested, ['a', 'far']);
    // 取消不是載不到。
    expect(settled, isEmpty);

    // 還沒取消完就捲回來：照樣重新抓、不當成失敗。
    images.demand([a], visibleCount: 1);
    images.demand([far], visibleCount: 1);
    images.demand([a], visibleCount: 1);
    await tester.pump();
    expect(source.requested.last, 'a');
    source.release('a');
    await _settle(tester);
    expect(images.error(a), isNull);
    expect(images.isSettled(a), isTrue);
  });

  testWidgets('眼前的圖都好了，捲走的那張照樣讀完（下載接著用），關掉時才取消', (tester) async {
    final source = _GatedSource();
    final images = ComicPageImages(source: source);
    final ready = _key('ready');
    final slow = _key('slow');
    images.demand([ready, slow], visibleCount: 1);
    await tester.pump();
    source.release('ready');
    await _settle(tester);
    images.demand([ready], visibleCount: 1);
    await tester.pump();
    expect(source.cancelled, isEmpty);

    images.dispose();
    await tester.pump();
    expect(source.cancelled, ['slow']);
  });

  testWidgets('三張高解析度圖同時進場，上一張解碼完才開始讀下一張原檔', (tester) async {
    final source = _GatedSource();
    final images = ComicPageImages(source: source);
    addTearDown(images.dispose);
    final keys = [_large('a'), _large('b'), _large('c')];
    images.demand(keys, visibleCount: 2);
    await tester.pump();
    expect(source.requested, ['a']);

    // 只開放一張的資料。漫畫即使畫面夠寬，仍限制一次留下的像素。
    source.release('a', image: tinyGif(4096, 2304));
    await tester.pump();
    if (!images.isSettled(keys.first)) expect(source.requested, ['a']);
    await waitForRealWork(
      tester,
      () => images.isSettled(keys.first) && source.requested.length == 2,
      limit: const Duration(seconds: 3),
    );
    final image = images.image(keys.first)!;
    expect(image.width * image.height, lessThanOrEqualTo(8 * 1024 * 1024));
    expect(image.width / image.height, closeTo(16 / 9, 0.001));
    image.dispose();
    expect(source.requested, ['a', 'b']);
    source.failing.add('b');
    source.release('b');
    await tester.pump();
    expect(source.requested, ['a', 'b', 'c']);
    source.release('c');
    await waitForRealWork(
      tester,
      () => keys.every(images.isSettled),
      limit: const Duration(seconds: 2),
    );
    expect(keys.every(images.isSettled), isTrue);
    images.image(keys.last)!.dispose();
  });

  testWidgets('三張接近單圖上限的散圖，檔頭尺寸很小也不一起讀原檔', (tester) async {
    final dir = Directory.systemTemp.createTempSync('comic-read-size-');
    addTearDown(() => dir.deleteSync(recursive: true));
    final header = stripedPng(20, 40, 0, 1);
    // 只寫檔頭，延長檔案不填入資料；讀圖則在來源放行前就要排隊。
    for (final name in ['1.png', '2.png', '3.png']) {
      final file = File('${dir.path}/$name').openSync(mode: FileMode.write);
      try {
        file.writeFromSync(header);
        file.truncateSync(ArchiveLimits.comic.maxEntryBytes - 1);
      } finally {
        file.closeSync();
      }
    }
    final pages = ComicChapterFiles.listPagesSync(dir.path);
    expect(pages, hasLength(3));
    expect(
      pages.every((page) => page.width == 20 && page.height == 40),
      isTrue,
    );
    final source = _GatedSource();
    final images = ComicPageImages(source: source);
    images.demand([for (final page in pages) ComicImageKey(0, page, 20)]);
    await tester.pump();
    expect(source.requested, ['1.png']);
    images.dispose();
    source.release('1.png');
    await tester.pump();
    expect(source.requested, ['1.png']);
    expect(images.heldBytes, 0);
  });

  testWidgets('大圖排隊不佔小圖的位置，快速換頁後略過已移出範圍的大圖', (tester) async {
    final source = _GatedSource();
    final images = ComicPageImages(source: source);
    addTearDown(images.dispose);
    final large = [_large('a'), _large('b'), _large('c')];
    final small = [_key('x'), _key('y')];
    images.demand([...large, ...small], visibleCount: 1);
    await tester.pump();
    expect(source.requested, unorderedEquals(['a', 'x', 'y']));
    images.demand([large[1], large[2], ...small], visibleCount: 1);
    images.demand([large[2], ...small], visibleCount: 1);
    source.release('a');
    await tester.pump();
    expect(source.requested.last, 'c');
    expect(source.requested, isNot(contains('b')));
    for (final name in ['x', 'y', 'c']) {
      source.release(name);
    }
    await waitForRealWork(
      tester,
      () => [large[2], ...small].every(images.isSettled),
      limit: const Duration(seconds: 2),
    );
    expect(images.heldBytes, 3 * 20 * 40 * 4);
    expect(images.image(large.first), isNull);
  });

  testWidgets('大圖等待中，畫面外元件要求預載也不排到畫面上的圖之前', (tester) async {
    final source = _GatedSource();
    final images = ComicPageImages(source: source);
    addTearDown(images.dispose);
    final keys = [_large('a'), _large('b'), _large('c')];
    images.demand(keys, visibleCount: 2);
    await tester.pump();
    images.addListener(keys.last, () {});
    images.want(keys.last);
    source.failing.add('a');
    source.release('a');
    await tester.pump();
    expect(source.requested, ['a', 'b']);
    images.dispose();
    source.release('b');
    await tester.pump();
    expect(source.requested, ['a', 'b']);
  });

  testWidgets('CBZ 裡壓縮後很小的圖，也照解開後的大小安排讀取', (tester) async {
    final dir = Directory.systemTemp.createTempSync('comic-archive-size-');
    addTearDown(() => dir.deleteSync(recursive: true));
    const names = ['1.png', '2', '3'];
    final zip = Archive();
    for (final name in names) {
      final page = ArchiveFile.bytes(name, stripedPng(20, 40, 0, 1));
      // 無副檔名也要看檔頭，涵蓋壓縮和原樣存放的兩種圖。
      if (name == '3') page.compression = CompressionType.none;
      zip.add(page);
    }
    // 用目錄模擬三張大型圖，不真的解開幾百 MiB。加一段不壓縮的資料，
    // 讓整包符合既有的壓縮倍率上限。
    zip.add(
      ArchiveFile.bytes('extra.dat', Uint8List(4 * 1024 * 1024))
        ..compression = CompressionType.none,
    );
    var data = Uint8List.fromList(ZipEncoder().encode(zip));
    for (final name in names) {
      data = patchZipEntry(
        data,
        name,
        uncompressedSize: ArchiveLimits.comic.maxEntryBytes - 1,
      );
    }
    final cbz = File('${dir.path}/1.cbz')..writeAsBytesSync(data);
    final budget = ArchiveReadBudget(ArchiveLimits.comic);
    final pages = ComicChapterFiles.listPagesSync(cbz.path, budget: budget);
    expect(pages.map((page) => page.name), names);
    expect(
      pages.map((page) => (page.width, page.height)),
      everyElement((20, 40)),
    );
    expect(budget.bytes, 0, reason: '排隊前列出檔名和估計大小，不先把大圖解開來量');
    final source = _GatedSource();
    final images = ComicPageImages(source: source);
    addTearDown(images.dispose);
    images.demand([for (final page in pages) ComicImageKey(0, page, 20)]);
    await tester.pump();
    expect(source.requested, ['1.png']);
    images.demand(const []);
    source.release('1.png');
    await tester.pump();
    expect(source.requested, ['1.png']);
    expect(images.heldBytes, 0);
  });

  testWidgets('長條圖不論預載或已在畫面上都先縮小，回報原圖比例', (tester) async {
    const width = 17;
    const height = 32769;
    final source = FakeComicSource(
      width: width,
      height: height,
      pagesPerChapter: 2,
      knownSizes: false,
    );
    final keys = [
      for (final page in await source.pagesOf(0)) ComicImageKey(0, page, 1080),
    ];
    final ratios = <ComicImageKey, double>{};
    final images = ComicPageImages(
      source: source,
      onSize: (key, ratio) => ratios[key] = ratio,
    );
    addTearDown(images.dispose);
    images.demand(keys, visibleCount: 1);
    await waitForRealWork(
      tester,
      () => keys.every(images.isSettled),
      limit: const Duration(seconds: 2),
    );
    for (final key in keys) {
      final image = images.image(key)!;
      addTearDown(image.dispose);
      expect(image.height, lessThanOrEqualTo(8192));
      expect(image.width, inInclusiveRange(1, width));
      expect(ratios[key], height / width);
    }
    images.demand(const []);
    expect(images.heldBytes, 0);
  });

  testWidgets('圖檔的像素超過上限時不信清單裡的小尺寸，預載失敗到畫面上才提示，能重試', (tester) async {
    final source = _GatedSource();
    const key = ComicImageKey(
      0,
      ComicPage(name: 'large', width: 5, height: 7),
      1080,
    );
    final images = ComicPageImages(source: source);
    addTearDown(images.dispose);
    images.addListener(key, () {});
    Future<void> finish(Uint8List data) async {
      source.release('large', image: data);
      await waitForRealWork(
        tester,
        () => images.isSettled(key),
        limit: const Duration(seconds: 2),
      );
      expect(images.isSettled(key), isTrue);
    }

    images.demand([key]);
    await finish(tinyGif(6000, 6000));
    expect(images.error(key), isNull);
    expect(images.heldBytes, 0);
    images.demand([key], visibleCount: 1);
    await finish(tinyGif(6000, 6000));
    expect(images.error(key), isA<ResourceLimitException>());
    expect(images.heldBytes, 0);
    images.retry(key);
    await finish(stripedPng(20, 40, 0, 1));
    expect(images.error(key), isNull);
    expect(images.heldBytes, 20 * 40 * 4);
  });

  testWidgets('轉螢幕後只留新寬度的比例，關閉後晚到的圖不再通知', (tester) async {
    final source = _GatedSource();
    final sizes = <double>[];
    final settled = <ComicImageKey>[];
    final images = ComicPageImages(
      source: source,
      onSize: (_, ratio) => sizes.add(ratio),
      onSettled: settled.add,
    );
    final old = _key('old');
    final current = ComicImageKey(0, _key('current').page, 11);
    final lateKey = _key('late');
    images.demand([old], visibleCount: 1);
    images.demand([current, lateKey], visibleCount: 1);
    source.release('old');
    source.release('current');
    await waitForRealWork(
      tester,
      () => images.isSettled(current),
      limit: const Duration(seconds: 2),
    );
    expect(sizes, [2.0]);
    expect(images.heldBytes, 11 * 22 * 4);
    expect(images.image(old), isNull);
    final before = List.of(settled);
    images.dispose();
    source.release('late');
    await _settle(tester);
    expect(images.heldBytes, 0);
    expect(settled, before);
  });

  testWidgets('照範圍的順序讀，同時最多幾張；範圍外的放掉', (tester) async {
    final source = _GatedSource();
    final sizes = <ComicImageKey>[];
    final images = ComicPageImages(
      source: source,
      concurrency: 2,
      onSize: (key, _) => sizes.add(key),
    );
    images.demand([_key('a'), _key('b'), _key('c')]);
    expect(source.requested, ['a', 'b']);

    source.release('a');
    await _settle(tester);
    expect(source.requested, ['a', 'b', 'c']);
    final image = images.image(_key('a'));
    expect(image, isNotNull);
    image!.dispose();
    expect(sizes, [_key('a')]);
    expect(images.heldBytes, 20 * 40 * 4);

    // 範圍移走：a 放掉；還在讀的 b 讀完也不留。
    images.demand([_key('c')]);
    expect(images.image(_key('a')), isNull);
    expect(images.heldBytes, 0);
    source.release('b');
    source.release('c');
    await _settle(tester);
    expect(images.image(_key('b')), isNull);
    images.image(_key('c'))!.dispose();
    expect(images.peakBytes, 20 * 40 * 4);
    images.dispose();
  });

  testWidgets('畫面上的不等位置、馬上開始；畫面外要畫的排最前面；在畫的離開範圍也留著', (tester) async {
    final source = _GatedSource();
    final images = ComicPageImages(source: source, concurrency: 3);
    var notified = 0;
    void listener() => notified += 1;
    void other() {}
    images.demand([_key('a'), _key('b'), _key('c'), _key('d'), _key('e')]);
    expect(source.requested, ['a', 'b', 'c']);
    // 畫面外已經建好、要畫的 d：排最前面，但三個位置都佔著，先等。
    images.addListener(_key('d'), other);
    images.want(_key('d'));
    expect(source.requested, ['a', 'b', 'c']);
    // 捲到 e、e 在畫面上：不排在 d 後面，馬上開始。
    images.addListener(_key('e'), listener);
    images.demand([
      _key('e'),
      _key('a'),
      _key('b'),
      _key('c'),
      _key('d'),
    ], visibleCount: 1);
    images.want(_key('e'));
    expect(source.requested, ['a', 'b', 'c', 'e']);
    source.release('e');
    await _settle(tester);
    expect(notified, 1);
    for (final name in ['a', 'b', 'c']) {
      source.release(name);
    }
    await _settle(tester);
    expect(source.requested, ['a', 'b', 'c', 'e', 'd']);
    source.release('d');
    await _settle(tester);
    for (final name in ['a', 'b', 'c', 'd']) {
      images.image(_key(name))!.dispose();
    }
    // 範圍移走：沒有人在畫的放掉，在畫的留著，畫完才放。
    images.demand(const []);
    expect(images.image(_key('a')), isNull);
    final image = images.image(_key('e'));
    expect(image, isNotNull);
    image!.dispose();
    images.removeListener(_key('e'), listener);
    images.removeListener(_key('d'), other);
    expect(images.image(_key('e')), isNull);
    expect(images.image(_key('d')), isNull);
    images.dispose();
  });

  testWidgets('畫面外載不到的不記成失敗、不再預載；捲進畫面時再試一次', (tester) async {
    final source = _GatedSource()..failing.add('a');
    final images = ComicPageImages(source: source);
    var notified = 0;
    void listener() => notified += 1;
    images.demand([_key('a')]);
    // 畫面外已經建好、在畫的元件：失敗也不提早顯示。
    images.addListener(_key('a'), listener);
    images.want(_key('a'));
    source.release('a');
    await _settle(tester);
    expect(images.error(_key('a')), isNull);
    images.demand([_key('a')]);
    images.want(_key('a'));
    expect(source.requested, ['a']);

    // 捲進畫面：再試一次，這次失敗就記著，給「重試」。
    images.demand([_key('a')], visibleCount: 1);
    expect(source.requested, ['a', 'a']);
    source.release('a');
    await _settle(tester);
    expect(images.error(_key('a')), isA<StateError>());
    expect(notified, 2);
    // 一直在畫面上：不再自己試。
    images.demand([_key('a')], visibleCount: 1);
    images.want(_key('a'));
    expect(source.requested, ['a', 'a']);

    source.failing.clear();
    images.retry(_key('a'));
    expect(source.requested, ['a', 'a', 'a']);
    expect(source.refreshed, ['a'], reason: '按了「重試」的那一次重新抓');
    source.release('a');
    await _settle(tester);
    expect(images.error(_key('a')), isNull);
    images.image(_key('a'))!.dispose();
    images.removeListener(_key('a'), listener);
    images.dispose();
  });

  testWidgets('在畫面上、還沒有元件在畫時載不到：元件建好時再試一次', (tester) async {
    final source = _GatedSource()..failing.add('a');
    final images = ComicPageImages(source: source);
    images.demand([_key('a')], visibleCount: 1);
    source.release('a');
    await _settle(tester);
    // 沒有元件回報失敗高度，不記成失敗。
    expect(images.error(_key('a')), isNull);
    images.demand([_key('a')], visibleCount: 1);
    expect(source.requested, ['a']);

    void listener() {}
    images.addListener(_key('a'), listener);
    images.want(_key('a'));
    expect(source.requested, ['a', 'a']);
    source.release('a');
    await _settle(tester);
    expect(images.error(_key('a')), isA<StateError>());
    images.removeListener(_key('a'), listener);
    images.dispose();
  });
}
