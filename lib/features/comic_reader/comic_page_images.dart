import 'dart:async';
import 'dart:collection';
import 'dart:ui' as ui;

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:night_reader/core/comic/comic_chapter_files.dart';
import 'package:night_reader/core/network/offline_failures.dart';
import 'package:night_reader/shared/widgets/reader_image_decoder.dart';
import 'package:pool/pool.dart';

import 'comic_page_source.dart';

typedef _DecodedPage = ({ui.Image image, double ratio});

/// 一張圖照某個寬度解碼的身分。
@immutable
class ComicImageKey {
  const ComicImageKey(this.chapterIndex, this.page, this.width);

  final int chapterIndex;
  final ComicPage page;

  /// 解碼寬度（實體像素）：比它寬的圖縮到這個寬，窄的照原尺寸。
  final int width;

  @override
  bool operator ==(Object other) =>
      other is ComicImageKey &&
      other.chapterIndex == chapterIndex &&
      other.page.name == page.name &&
      other.width == width;

  @override
  int get hashCode => Object.hash(chapterIndex, page.name, width);

  @override
  String toString() => 'ComicImageKey($chapterIndex, ${page.name}, $width)';
}

/// 條漫解碼好的圖：照文字閱讀器「畫面
/// 上下固定範圍先準備好、範圍外放掉」的做法（`AdmissionController` 的
/// 3000 點），由條漫告訴它範圍內有哪些圖（[demand]），它照順序讀圖、解碼、
/// 留著；離開範圍、也沒有人在畫的圖馬上放掉，記憶體的上限就是這個範圍。
///
/// 不用 Flutter 的圖片快取：它照最近用到的擠掉，不知道哪些圖離畫面近，
/// 範圍外的也不會主動放掉。
///
/// 圖由 [ComicPageView]（`comic_page_view.dart`）畫：已經解碼好的直接畫
/// （[image]），還沒的登記（[addListener]、[want]），好了或失敗時通知。
class ComicPageImages {
  ComicPageImages({
    required this.source,
    this.onSize,
    this.onSettled,
    this.offline,
    this.concurrency = 3,
  }) : assert(concurrency > 0);

  final ComicPageSource source;

  /// 一張圖解碼好時，回報它的比例（高 ÷ 寬）。
  final void Function(ComicImageKey key, double aspectRatio)? onSize;

  /// 一張圖讀完了（解碼好或載不到，[isSettled]），在 [onSize] 與這張的
  /// 通知之後呼叫。
  final ValueChanged<ComicImageKey>? onSettled;

  /// 同 `ComicStripModel.offline`；只記讀者看得到的失敗（[error]）。
  final OfflineFailures? offline;

  /// 同時讀圖、解碼幾張。畫面上的一般圖（[isVisible]）不受這個限制、馬上開始：
  /// 快速甩過之後，佔著位置的常是已經用不到的圖，眼前那張不排在它們後面。
  /// 畫面外已經建好、要畫的只排到最前面，照樣受限：甩動時一次建好一整個
  /// 螢幕，全部馬上開始會讓解碼擠在一起。
  final int concurrency;

  final Map<ComicImageKey, ui.Image> _ready = {};
  final Map<ComicImageKey, Object> _failed = {};

  /// 正在讀、解碼的，與取消那一次讀圖用的。
  final Map<ComicImageKey, CancelToken> _running = {};

  /// 大圖從讀取到釋放解碼器只做一張。清單沒記尺寸或記錯時也共用這個位置。
  late final _largeImages = Pool(1);

  /// 不在畫面上時載不到的：不記成失敗、也不再排進預載，免得一再打書源；
  /// 捲進畫面時（[demand]、[want]）再試一次。
  final Set<ComicImageKey> _speculativeFailed = {};

  /// 範圍內要準備的，照順序（看得到的、往下的、往上的）。
  Set<ComicImageKey> _window = const {};

  /// 範圍裡現在在畫面上的那幾張。
  Set<ComicImageKey> _visible = const {};
  final Queue<ComicImageKey> _queue = Queue();
  final Map<ComicImageKey, List<VoidCallback>> _listeners = {};
  bool _disposed = false;

  int _heldBytes = 0;
  int _peakBytes = 0;

  /// 留著的解碼圖佔幾個位元組（寬 × 高 × 4）。
  int get heldBytes => _heldBytes;

  /// [heldBytes] 到過的最高值。
  int get peakBytes => _peakBytes;

  /// 解碼好的 [key]，給呼叫端自己的一份（用完 `dispose`）；還沒好是 null。
  ui.Image? image(ComicImageKey key) => _ready[key]?.clone();

  /// [key] 載不到的原因；沒有失敗是 null。
  Object? error(ComicImageKey key) => _failed[key];

  /// [key] 讀完了：解碼好、載不到，或在畫面外預載時載不到（捲到時再試）。
  bool isSettled(ComicImageKey key) =>
      _ready.containsKey(key) ||
      _failed.containsKey(key) ||
      _speculativeFailed.contains(key);

  void addListener(ComicImageKey key, VoidCallback listener) =>
      (_listeners[key] ??= []).add(listener);

  void removeListener(ComicImageKey key, VoidCallback listener) {
    final listeners = _listeners[key];
    if (listeners == null) return;
    listeners.remove(listener);
    if (listeners.isEmpty) {
      _listeners.remove(key);
      _releaseIfUnneeded(key);
    }
  }

  /// 有人要畫 [key]：還沒開始的排到最前面，在畫面上的馬上開始（見
  /// [concurrency]）。預載時載不到的，在畫面上才再試一次；畫面外建好的
  /// 元件不提早用掉這一次。
  void want(ComicImageKey key) {
    if (_disposed || _ready.containsKey(key) || _failed.containsKey(key)) {
      return;
    }
    if (_speculativeFailed.contains(key)) {
      if (!_visible.contains(key)) return;
      _speculativeFailed.remove(key);
    }
    if (_running.containsKey(key)) return;
    _queue.remove(key);
    _queue.addFirst(key);
    _pump();
  }

  /// 載不到的 [key] 再試一次（「重試」、登入回來）。
  void retry(ComicImageKey key) {
    if (_failed.remove(key) != null) _refresh.add(key);
    want(key);
  }

  /// 按了「重試」、下一次讀圖要重新抓的那幾張（[ComicPageSource.bytesOf]
  /// 的 `refresh`）。
  final Set<ComicImageKey> _refresh = {};

  /// [key] 現在在畫面上（最近一次 [demand] 的前 visibleCount 張）。在畫面
  /// 外解碼好的圖不淡入：沒有人看到它的骨架。
  bool isVisible(ComicImageKey key) => _visible.contains(key);

  /// 範圍內要準備的圖換成 [ordered]（照先後，前 [visibleCount] 張在畫面
  /// 上）：範圍外、沒有人在畫的放掉，還沒開始的照新的順序排。預載時載不到
  /// 的，捲進畫面那一次再試；一直在畫面上的不再自己試，免得每幀打書源。
  ///
  /// 畫面上還有圖沒讀到（跳章時連清單都還沒到）時，已經用不到的那幾張不再
  /// 等網站回完：同一個書源常限制多久才能抓一次，不知道大小的圖又一次只抓
  /// 一張，不取消的話眼前那張要排在它們後面。
  void demand(List<ComicImageKey> ordered, {int visibleCount = 0}) {
    if (_disposed) return;
    final window = ordered.toSet();
    _window = window;
    final visible = ordered.take(visibleCount).toSet();
    for (final key in visible) {
      if (!_visible.contains(key)) _speculativeFailed.remove(key);
    }
    _visible = visible;
    _ready.keys
        .where((key) => !window.contains(key))
        .toList()
        .forEach(_releaseIfUnneeded);
    if (visible.isEmpty || visible.any((key) => !isSettled(key))) {
      for (final MapEntry(:key, value: token) in _running.entries) {
        if (!_needed(key)) token.cancel();
      }
    }
    _queue.clear();
    for (final key in ordered) {
      if (_ready.containsKey(key) ||
          _failed.containsKey(key) ||
          _running.containsKey(key) ||
          _speculativeFailed.contains(key)) {
        continue;
      }
      _queue.add(key);
    }
    _pump();
  }

  static bool _large(ComicImageKey key) =>
      ComicPage.largeRead(key.page.readBytes) ||
      ReaderImageDecoder.largeForComic(key.page.width, key.page.height);

  void _pump() {
    if (_disposed || _queue.isEmpty) return;
    var largeBusy = _running.keys.any(_large);
    bool canStart(ComicImageKey key) => !largeBusy || !_large(key);
    void start(ComicImageKey key) {
      if (_large(key)) largeBusy = true;
      final token = _running[key] = CancelToken();
      unawaited(_load(key, token));
    }

    // 畫面上的圖優先，可以超過預載張數，但大圖仍一次一張。
    for (final key in _visible) {
      if (canStart(key) && _queue.remove(key)) start(key);
    }
    // 待讀的大圖留在原佇列，不佔一般圖的位置。移出範圍時由 demand 移掉。
    while (_running.length < concurrency && _queue.isNotEmpty) {
      final next = _queue.where(canStart).firstOrNull;
      if (next == null) return;
      _queue.remove(next);
      start(next);
    }
  }

  bool _needed(ComicImageKey key) =>
      _window.contains(key) || _listeners.containsKey(key);

  Future<void> _load(ComicImageKey key, CancelToken token) async {
    _DecodedPage? decoded;
    Object? failure;
    try {
      decoded = await _decode(key, token);
    } catch (error) {
      // 取消的不是載不到：又捲回來時照樣重新排入。
      if (!token.isCancelled) failure = error;
    }
    _running.remove(key);
    if (_disposed || !_needed(key)) {
      decoded?.image.dispose();
      _pump();
      return;
    }
    if (decoded != null) {
      final image = decoded.image;
      offline?.cleared(key);
      _ready[key] = image;
      _heldBytes += _bytesOf(image);
      if (_heldBytes > _peakBytes) _peakBytes = _heldBytes;
      onSize?.call(key, decoded.ratio);
    } else if (failure == null) {
      // 等圖時移出範圍，取消或略過解碼。這時已經又捲回來，就重新排入。
      want(key);
      _pump();
      return;
    } else if (_visible.contains(key) && _listeners.containsKey(key)) {
      // 在畫面上、有人在畫：讀者看得到，記成失敗，給「重試」。
      _failed[key] = failure;
      offline?.failed(key, network: isNetworkFailure(failure));
    } else {
      // 畫面外（含已經建好元件、還沒捲到的）：當作預載失敗，捲到時再試。
      _speculativeFailed.add(key);
    }
    _notify(key);
    onSettled?.call(key);
    _pump();
  }

  Future<_DecodedPage?> _decode(ComicImageKey key, CancelToken token) async {
    PoolResource? slot;
    try {
      if (_large(key)) {
        slot = await _largeImages.request();
        if (_disposed || !_needed(key)) return null;
      }
      final bytes = await source.bytesOf(
        key.chapterIndex,
        key.page,
        refresh: _refresh.remove(key),
        cancelToken: token,
      );
      if (_disposed || !_needed(key)) return null;
      // 書源未提供尺寸、清單記錯或圖換過：再看實際檔頭，先排隊才複製
      // 原檔給引擎。檔頭量不到的格式也一次只交一張。
      if (slot == null) {
        final size = ComicChapterFiles.imageHeaderSize(bytes);
        if (ComicPage.largeRead(bytes.length) ||
            size == null ||
            ReaderImageDecoder.largeForComic(size.width, size.height)) {
          slot = await _largeImages.request();
          if (_disposed || !_needed(key)) return null;
        }
      }
      final decoder = await ReaderImageDecoder.open(
        await ui.ImmutableBuffer.fromUint8List(bytes),
        comicWidth: key.width,
      );
      try {
        if (slot == null && decoder.large) slot = await _largeImages.request();
        if (_disposed || !_needed(key)) return null;
        // 只取第一格：漫畫的 GIF 幾乎都是靜態圖。
        final frame = await decoder.codec.getNextFrame();
        return (image: frame.image, ratio: decoder.aspectRatio);
      } finally {
        decoder.codec.dispose();
      }
    } finally {
      slot?.release();
    }
  }

  void _releaseIfUnneeded(ComicImageKey key) {
    if (_needed(key)) return;
    final image = _ready.remove(key);
    if (image == null) return;
    _heldBytes -= _bytesOf(image);
    // 已經畫在畫面上的不受影響：[ComicPageView] 自己留著一份。
    image.dispose();
  }

  static int _bytesOf(ui.Image image) => image.width * image.height * 4;

  void _notify(ComicImageKey key) {
    final listeners = _listeners[key];
    if (listeners == null) return;
    for (final listener in List.of(listeners)) {
      listener();
    }
  }

  /// 關掉：解碼好的放掉，還在向書源抓的也取消，不佔著同一個書源接下來
  /// 要抓的名額。
  void dispose() {
    _disposed = true;
    for (final token in _running.values) {
      token.cancel();
    }
    for (final image in _ready.values) {
      image.dispose();
    }
    _ready.clear();
    _queue.clear();
    _listeners.clear();
    _heldBytes = 0;
  }
}
