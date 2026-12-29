import 'dart:async';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/core/comic/comic_chapter_files.dart';
import 'package:night_reader/features/comic_reader/comic_page_source.dart';
import 'package:night_reader/features/comic_reader/comic_page_view.dart';

/// 畫面建好的每一張圖都讀完了（解碼好或載不到）。圖被擋著時不成立，等的人照
/// 自己的上限走。
bool comicImagesSettled() => find
    .byType(ComicPageView, skipOffstage: false)
    .evaluate()
    .map((element) => element.widget as ComicPageView)
    .every((view) => view.images.isSettled(view.imageKey));

/// 一張 [width]×[height] 的 PNG：上下兩半兩種顏色，看得出圖的上下緣。
Uint8List stripedPng(int width, int height, int top, int bottom) {
  final raw = BytesBuilder();
  for (var y = 0; y < height; y++) {
    raw.addByte(0); // 每列的過濾方式：無。
    final color = y < height / 2 ? top : bottom;
    for (var x = 0; x < width; x++) {
      raw
        ..addByte((color >> 16) & 0xFF)
        ..addByte((color >> 8) & 0xFF)
        ..addByte(color & 0xFF);
    }
  }
  final out = BytesBuilder()
    ..add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  void chunk(String type, List<int> data) {
    final length = ByteData(4)..setUint32(0, data.length);
    out.add(length.buffer.asUint8List());
    final body = [...type.codeUnits, ...data];
    out.add(body);
    final crc = ByteData(4)..setUint32(0, getCrc32(body));
    out.add(crc.buffer.asUint8List());
  }

  final header = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8) // 每個顏色 8 位元
    ..setUint8(9, 2); // RGB
  chunk('IHDR', header.buffer.asUint8List());
  chunk('IDAT', const ZLibEncoder().encodeBytes(raw.takeBytes()));
  chunk('IEND', const []);
  return out.takeBytes();
}

/// 每格只畫一個點的 GIF。把畫布設得很大，圖檔本身仍不到 100 位元組。
Uint8List tinyGif(int width, int height, {int frames = 1}) {
  final size = ByteData(4)
    ..setUint16(0, width, Endian.little)
    ..setUint16(2, height, Endian.little);
  return Uint8List.fromList([
    ...'GIF89a'.codeUnits,
    ...size.buffer.asUint8List(),
    0x80, 0, 0, 0, 0, 0, 255, 255, 255, // 黑白色盤。
    for (var i = 0; i < frames; i++) ...[
      0x21, 0xf9, 4, 0, 10, 0, 0, 0, // 一格 100 毫秒。
      0x2c, 0, 0, 0, 0, 1, 0, 1, 0, 0, // 左上角 1×1。
      2, 2, 0x44, 1, 0,
    ],
    0x3b,
  ]);
}

const _palette = [0xC0392B, 0x2980B9, 0x27AE60, 0x8E44AD, 0xD35400, 0x16A085];

/// 假的漫畫來源：每話 [pagesPerChapter] 張，記著寬高（或不記，模擬還沒下載
/// 的章節）；可以讓某一話或某一張失敗、延後回應。
class FakeComicSource implements ComicPageSource {
  FakeComicSource({
    this.pagesPerChapter = 4,
    this.width = 60,
    this.height = 90,
    this.knownSizes = true,
    this.pageLatency = Duration.zero,
  });

  final int pagesPerChapter;
  final int width;
  final int height;
  final bool knownSizes;

  /// 每張圖晚多久才回（假時間，跟著 pump 前進），模擬讀檔或抓圖的時間。
  final Duration pageLatency;

  /// 這幾話抓目錄時失敗。
  final Set<int> failingChapters = {};

  /// 這幾張（話, 張）讀圖時失敗。
  final Set<(int, int)> failingPages = {};

  /// 每一話的圖要等外面放行才回（測試載入中）。
  final Map<int, Completer<void>> chapterGates = {};

  /// 每一張圖（話, 張）要等外面放行才回（測試圖晚到）。
  final Map<(int, int), Completer<void>> pageGates = {};

  final List<int> requestedChapters = [];

  /// 抓到一半被取消的那幾話，照話的順序。
  List<int> get cancelledChapters => [
    for (final MapEntry(key: chapter, value: token) in _listTokens.entries)
      if (token.isCancelled) chapter,
  ]..sort();
  final Map<int, CancelToken> _listTokens = {};
  final Map<int, Uint8List> _images = {};

  @override
  Future<List<ComicPage>> pagesOf(
    int chapterIndex, {
    CancelToken? cancelToken,
  }) async {
    requestedChapters.add(chapterIndex);
    if (cancelToken != null) _listTokens[chapterIndex] = cancelToken;
    await chapterGates[chapterIndex]?.future;
    if (failingChapters.contains(chapterIndex)) {
      throw StateError('第 $chapterIndex 話抓不到');
    }
    return [
      for (var i = 0; i < pagesPerChapter; i++)
        ComicPage(
          name: '$chapterIndex-$i.png',
          width: knownSizes ? width : null,
          height: knownSizes ? height : null,
        ),
    ];
  }

  @override
  Future<Uint8List> bytesOf(
    int chapterIndex,
    ComicPage page, {
    bool refresh = false,
    CancelToken? cancelToken,
  }) async {
    final index = int.parse(page.name.split('-').last.split('.').first);
    await pageGates[(chapterIndex, index)]?.future;
    if (pageLatency > Duration.zero) await Future<void>.delayed(pageLatency);
    if (failingPages.contains((chapterIndex, index))) {
      throw StateError('圖抓不到');
    }
    final top = _palette[(chapterIndex + index) % _palette.length];
    // 每種顏色只產生一次：量幀預算時不把測試自己做圖的時間算進主執行緒。
    return _images.putIfAbsent(
      top,
      () => stripedPng(width, height, top, top ~/ 2 & 0x7F7F7F),
    );
  }

  @override
  String? webUrlOf(int chapterIndex, ComicPage page) =>
      'https://example.com/$chapterIndex/${page.name}';
}
