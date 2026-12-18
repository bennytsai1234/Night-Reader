import 'dart:math' as math;

import 'package:flutter/foundation.dart' show ChangeNotifier, Listenable;

import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';

final class DocumentOffsetHit {
  const DocumentOffsetHit({
    required this.key,
    required this.blockTop,
    required this.offsetInBlock,
  });

  final BlockKey key;
  final double blockTop;
  final double offsetInBlock;
}

final class ChapterOffsetRange {
  const ChapterOffsetRange({required this.top, required this.bottom})
    : assert(bottom >= top);

  final double top;
  final double bottom;
  double get extent => bottom - top;
}

/// 中心以上用負數，以下從零起算。兩端接上新章不改變既有位置。
final class DocumentWindow {
  DocumentWindow._(this._index, this._start, this._end)
    : _generation = _index.resetGeneration;

  final DocumentIndex _index;
  final int _generation;
  final int _start;
  final int _end;

  bool get isCurrent => _generation == _index.resetGeneration;
  bool get isNotEmpty => _start < _end;
  BlockKey get first => _key(_start);
  BlockKey get last => _key(_end - 1);

  BlockKey _key(int i) =>
      i < 0 ? _index._beforeCenter[-i - 1] : _index._centerAndAfter[i];

  bool contains(BlockKey key) =>
      isNotEmpty &&
      key >= first &&
      key <= last &&
      _index._metrics.containsKey(key);

  bool covers(DocumentWindow other) =>
      isCurrent && _start <= other._start && _end >= other._end;

  /// 只走訪與上一個範圍沒有重疊的兩端，兩範圍不相交時只讀自己的區塊。
  Iterable<BlockKey> outside(DocumentWindow? other) sync* {
    assert(isCurrent);
    assert(
      other == null || (other.isCurrent && identical(_index, other._index)),
    );
    var i = _start;
    if (other != null) {
      while (i < _end && i < other._start) {
        yield _key(i++);
      }
      if (i < other._end) i = other._end;
    }
    while (i < _end) {
      yield _key(i++);
    }
  }
}

/// 增量式雙 Fenwick 文檔索引。
///
/// 設了 [pixelRatio] 後，每個 block 在文件裡佔的高度（[extentOf]）補到整數
/// 個實體像素，量到的 [metricsFor] 不變。任兩個 block 的上緣因此差整數個
/// 實體像素：繪製只依捲動位置取整，不管文件從哪一段起算、捲到哪一章，
/// 同一行字都落在同一組像素格上。繪製、命中、選字與進度都從這裡讀位置。
///
/// I2 保證 admission 恆為「由 center 向兩側的連續邊緣」，因此 admit 是
/// 兩側 list/Fenwick 的 append——熱路徑上沒有排序、沒有全量重建。
/// 亂序 admit（理論上不發生）以 debug assert 攔截並 fallback 全量重建。
final class DocumentIndex {
  DocumentIndex({required this._centerKey});

  BlockKey _centerKey;
  double? _pixelRatio;
  final Map<BlockKey, BlockMetrics> _metrics = <BlockKey, BlockMetrics>{};
  final _DocumentRevision _revision = _DocumentRevision();
  int _resetGeneration = 0;

  /// 放行/重建的變更訊號。render 層（sliver）訂閱後以 markNeedsLayout
  /// 直驅重排——新放行 block 的可見化不需要 widget 層 setState 重建。
  Listenable get revision => _revision;

  /// 目前索引的單調 revision，供 Reader 的連續滾動診斷記錄「這一幀看
  /// 到的是哪一版座標」。render 層仍只訂閱 [revision]，不依賴這個數值。
  int get revisionNumber => _revision.value;

  /// 結構性 reset 的世代。delegate 用它辨識同一 index 實例內的 key 替換。
  int get resetGeneration => _resetGeneration;

  /// center 之上，index 0 = 最接近 center，索引向上（key 遞減）。
  final List<BlockKey> _beforeCenter = <BlockKey>[];

  /// center 與其下，index 0 = center，key 遞增。
  final List<BlockKey> _centerAndAfter = <BlockKey>[];
  final Map<BlockKey, int> _beforePositions = <BlockKey, int>{};
  final Map<BlockKey, int> _afterPositions = <BlockKey, int>{};
  final _FenwickTree _beforeTree = _FenwickTree();
  final _FenwickTree _afterTree = _FenwickTree();

  BlockKey get centerKey => _centerKey;

  /// 畫這份文件的螢幕像素倍率；沒設時高度照量到的值。換倍率時已放行的
  /// block 照新的像素格重算位置。
  double? get pixelRatio => _pixelRatio;
  set pixelRatio(double? value) {
    if (value == _pixelRatio) return;
    _pixelRatio = value;
    if (_metrics.isEmpty) return;
    _rebuildAll();
    _revision.bump();
  }

  // 量到的高度本來就是整數像素時，浮點誤差不多補一格。
  static const double _gridTolerance = 1 / 1024;

  double _extent(BlockMetrics metrics) {
    final ratio = _pixelRatio;
    if (ratio == null) return metrics.height;
    final physical = (metrics.height * ratio - _gridTolerance).ceilToDouble();
    return math.max(1.0, physical) / ratio;
  }

  int get admittedCount => _metrics.length;
  double get beforeExtent => _beforeTree.total;
  double get afterExtent => _afterTree.total;
  int get beforeCount => _beforeCenter.length;
  int get centerAndAfterCount => _centerAndAfter.length;

  /// 最上緣（最小）已放行 key；before 側為空時為 null。
  BlockKey? get backwardEdgeKey =>
      _beforeCenter.isEmpty ? null : _beforeCenter.last;

  /// 最下緣（最大）已放行 key；after 側為空時為 null。
  BlockKey? get forwardEdgeKey =>
      _centerAndAfter.isEmpty ? null : _centerAndAfter.last;

  /// 已放行 key 由上而下（遞增）——天然有序，零排序零複製。
  Iterable<BlockKey> get keys sync* {
    for (var i = _beforeCenter.length - 1; i >= 0; i -= 1) {
      yield _beforeCenter[i];
    }
    yield* _centerAndAfter;
  }

  void reset({required BlockKey centerKey}) {
    _centerKey = centerKey;
    _metrics.clear();
    _rebuildAll();
    _resetGeneration += 1;
    _revision.bump();
  }

  void admit(BlockKey key, BlockMetrics metrics) {
    final existing = _metrics[key];
    if (existing != null) {
      if (existing == metrics) return;
      // 已放行 block 的高度變更會移動既有座標（I3 禁止，理論上不發生）；
      // 保守走全量重建維持索引一致。
      _metrics[key] = metrics;
      _rebuildAll();
      _revision.bump();
      return;
    }
    _metrics[key] = metrics;
    if (key < _centerKey) {
      final inOrder = _beforeCenter.isEmpty || key < _beforeCenter.last;
      assert(inOrder, 'I2: backward admit $key is not at the contiguous edge.');
      if (!inOrder) {
        _rebuildAll();
        _revision.bump();
        return;
      }
      _beforePositions[key] = _beforeCenter.length;
      _beforeCenter.add(key);
      _beforeTree.append(_extent(metrics));
    } else {
      final inOrder = _centerAndAfter.isEmpty || key > _centerAndAfter.last;
      assert(inOrder, 'I2: forward admit $key is not at the contiguous edge.');
      if (!inOrder) {
        _rebuildAll();
        _revision.bump();
        return;
      }
      _afterPositions[key] = _centerAndAfter.length;
      _centerAndAfter.add(key);
      _afterTree.append(_extent(metrics));
    }
    _revision.bump();
  }

  void admitAll(Map<BlockKey, BlockMetrics> metrics) {
    _metrics.addAll(metrics);
    _rebuildAll();
    _revision.bump();
  }

  /// 章節 evicted／invalidated 後移除該章目前已放行的 key/height（如有）。
  /// `maxBlockChars` 由效能校準即時推導，同一章重新載入時 segmentation
  /// 可能改變；殘留的舊 BlockKey→height 若不清掉，新 segmentation 缺席的
  /// 高 blockIndex 永遠不會被重新 admit／覆寫，會一直錯誤貢獻文檔幾何。
  /// 回傳是否真的移除了任何 key，供呼叫端決定要不要強制 sliver 重建
  /// （index→key 映射位移，需要比單純幾何替換更重的
  /// [resetGeneration] 訊號）。
  bool invalidateChapter(int chapterIndex) {
    final staleKeys = _metrics.keys
        .where((key) => key.chapterIndex == chapterIndex)
        .toList(growable: false);
    if (staleKeys.isEmpty) return false;
    for (final key in staleKeys) {
      _metrics.remove(key);
    }
    _rebuildAll();
    _resetGeneration += 1;
    _revision.bump();
    return true;
  }

  BlockMetrics? metricsFor(BlockKey key) => _metrics[key];

  /// 已放行 block 在文件裡佔的高度（[topOf] 到 [bottomOf]）；沒放行時 null。
  double? extentOf(BlockKey key) {
    final metrics = _metrics[key];
    return metrics == null ? null : _extent(metrics);
  }

  BlockKey? keyForSliverIndex({
    required bool beforeCenter,
    required int index,
  }) {
    final list = beforeCenter ? _beforeCenter : _centerAndAfter;
    if (index < 0 || index >= list.length) return null;
    return list[index];
  }

  // ---- sliver 幾何查詢（供 RenderBlockSliver 覆寫框架線性掃描） ----
  //
  // 框架 RenderSliverFixedExtentBoxAdaptor 在 itemExtentBuilder 模式下的
  // offset↔index 換算是從 0 線性累加（O(n)/O(n×v) 每幀）；以下三個查詢
  // 以 Fenwick 前綴和提供逐點等價的 O(log n) 版本。座標皆為該側 sliver
  // 自身的 layout offset（index 0 起、無縫隙），與框架語意一致。

  /// 該側全部已放行 block 的總 extent（= computeMaxScrollOffset）。
  double sliverScrollExtent({required bool beforeCenter}) {
    return beforeCenter ? _beforeTree.total : _afterTree.total;
  }

  /// 第 [index] 個子項的 layout offset（= 前 index 個 extent 之和）。
  /// index 超出已放行數量時回傳總 extent（框架在 run-out 時同樣落在尾端）。
  double sliverLayoutOffset({required bool beforeCenter, required int index}) {
    final tree = beforeCenter ? _beforeTree : _afterTree;
    if (index <= 0) return 0.0;
    return tree.prefixSum(index - 1);
  }

  /// scrollOffset 落點的子項 index。逐點對齊框架
  /// `_getChildIndexForScrollOffset`：offset 0 → 0；恰在邊界屬前一子項；
  /// 超過總 extent → 最後一個 index；空側且 offset>0 → -1。
  int sliverIndexForScrollOffset({
    required bool beforeCenter,
    required double scrollOffset,
  }) {
    if (scrollOffset <= 0.0) return 0;
    final tree = beforeCenter ? _beforeTree : _afterTree;
    if (tree.length == 0) return -1;
    if (scrollOffset >= tree.total) return tree.length - 1;
    return tree.firstPrefixGreaterOrEqual(scrollOffset) ?? tree.length - 1;
  }

  double? topOf(BlockKey key) {
    if (!_metrics.containsKey(key)) return null;
    if (key < _centerKey) {
      final index = _beforePositions[key];
      if (index == null) return null;
      return -_beforeTree.prefixSum(index);
    }
    final index = _afterPositions[key];
    if (index == null) return null;
    return index == 0 ? 0.0 : _afterTree.prefixSum(index - 1);
  }

  double? bottomOf(BlockKey key) {
    final top = topOf(key);
    final extent = extentOf(key);
    if (top == null || extent == null) return null;
    return top + extent;
  }

  DocumentOffsetHit? hitTest(double offset) {
    final key = blockAtOffset(offset);
    if (key == null) return null;
    final top = topOf(key)!;
    return DocumentOffsetHit(
      key: key,
      blockTop: top,
      offsetInBlock: offset - top,
    );
  }

  BlockKey? blockAtOffset(double offset) {
    if (offset >= 0) {
      if (_centerAndAfter.isEmpty) return null;
      final index = _afterTree.firstPrefixGreaterThan(offset);
      if (index == null || index >= _centerAndAfter.length) return null;
      return _centerAndAfter[index];
    }
    if (_beforeCenter.isEmpty) return null;
    final distance = -offset;
    final index = _beforeTree.firstPrefixGreaterOrEqual(distance);
    if (index == null || index >= _beforeCenter.length) return null;
    return _beforeCenter[index];
  }

  /// [top, bottom) 只定位兩端。上界正好在分界時，略過在上界結束的區塊。
  DocumentWindow window(double top, double bottom) {
    if (bottom <= top) return DocumentWindow._(this, 0, 0);
    int startOf(_FenwickTree tree, double distance) =>
        tree.firstPrefixGreaterThan(distance) ?? tree.length;
    int endOf(_FenwickTree tree, double distance) {
      final i = tree.firstPrefixGreaterOrEqual(distance);
      // 逐塊累加的總高和分段加總會有浮點誤差，末端可能剛好落在樹外。
      return i == null || i >= tree.length ? tree.length : i + 1;
    }

    return DocumentWindow._(
      this,
      top < 0 ? -endOf(_beforeTree, -top) : startOf(_afterTree, top),
      bottom <= 0 ? -startOf(_beforeTree, -bottom) : endOf(_afterTree, bottom),
    );
  }

  List<BlockKey> keysInRange(double top, double bottom) =>
      window(top, bottom).outside(null).toList(growable: false);

  double chapterExtent(int chapterIndex) {
    return chapterRange(chapterIndex)?.extent ?? 0.0;
  }

  /// 章節在文檔座標的範圍。同章 key 在兩側各自連續，二分定位 O(log n)。
  ChapterOffsetRange? chapterRange(int chapterIndex) {
    double? top;
    double? bottom;
    // after 側（遞增）：章首 = lowerBound(chapter, 0)。
    final afterFirst = _lowerBound(
      _centerAndAfter,
      BlockKey(chapterIndex: chapterIndex, blockIndex: 0),
      ascending: true,
    );
    if (afterFirst < _centerAndAfter.length &&
        _centerAndAfter[afterFirst].chapterIndex == chapterIndex) {
      final afterEnd = _lowerBound(
        _centerAndAfter,
        BlockKey(chapterIndex: chapterIndex + 1, blockIndex: 0),
        ascending: true,
      );
      top = topOf(_centerAndAfter[afterFirst]);
      bottom = bottomOf(_centerAndAfter[afterEnd - 1]);
    }
    // before 側（遞減）：同章 key 仍連續。
    final beforeFirst = _lowerBound(
      _beforeCenter,
      BlockKey(chapterIndex: chapterIndex + 1, blockIndex: 0),
      ascending: false,
    );
    if (beforeFirst < _beforeCenter.length &&
        _beforeCenter[beforeFirst].chapterIndex == chapterIndex) {
      final beforeEnd = _lowerBound(
        _beforeCenter,
        BlockKey(chapterIndex: chapterIndex, blockIndex: 0),
        ascending: false,
      );
      // before 側 index 越大越靠上——beforeEnd-1 是章內最上緣。
      final chapterTop = topOf(_beforeCenter[beforeEnd - 1]);
      final chapterBottom = bottomOf(_beforeCenter[beforeFirst]);
      if (chapterTop != null && (top == null || chapterTop < top)) {
        top = chapterTop;
      }
      if (chapterBottom != null && (bottom == null || chapterBottom > bottom)) {
        bottom = chapterBottom;
      }
    }
    if (top == null || bottom == null) return null;
    return ChapterOffsetRange(top: top, bottom: bottom);
  }

  /// ascending：回傳第一個 >= target 的索引；
  /// descending（before 側）：list 遞減，回傳第一個 < target 的索引。
  int _lowerBound(
    List<BlockKey> list,
    BlockKey target, {
    required bool ascending,
  }) {
    var low = 0;
    var high = list.length;
    while (low < high) {
      final mid = (low + high) >> 1;
      final goRight = ascending ? list[mid] < target : list[mid] >= target;
      if (goRight) {
        low = mid + 1;
      } else {
        high = mid;
      }
    }
    return low;
  }

  void _rebuildAll() {
    final before = <BlockKey>[];
    final after = <BlockKey>[];
    for (final key in _metrics.keys) {
      if (key < _centerKey) {
        before.add(key);
      } else {
        after.add(key);
      }
    }
    before.sort((a, b) => b.compareTo(a));
    after.sort();
    _beforeCenter
      ..clear()
      ..addAll(before);
    _centerAndAfter
      ..clear()
      ..addAll(after);
    _beforePositions.clear();
    for (var i = 0; i < before.length; i += 1) {
      _beforePositions[before[i]] = i;
    }
    _afterPositions.clear();
    for (var i = 0; i < after.length; i += 1) {
      _afterPositions[after[i]] = i;
    }
    _beforeTree.rebuild(
      before.map((key) => _extent(_metrics[key]!)).toList(growable: false),
    );
    _afterTree.rebuild(
      after.map((key) => _extent(_metrics[key]!)).toList(growable: false),
    );
  }
}

/// 對外只暴露 [Listenable]，bump 收在 [DocumentIndex] 內部。
final class _DocumentRevision extends ChangeNotifier {
  int _value = 0;

  int get value => _value;

  void bump() {
    _value += 1;
    notifyListeners();
  }
}

/// 可增量 append 的 Fenwick tree：append 攤銷 O(log n)（容量翻倍時全量重建）。
final class _FenwickTree {
  final List<double> _values = <double>[];
  List<double> _tree = <double>[0.0];
  double _total = 0.0;

  int get length => _values.length;
  double get total => _total;

  void append(double value) {
    _values.add(value);
    _total += value;
    if (_values.length + 1 > _tree.length) {
      _regrow();
    } else {
      _add(_values.length - 1, value);
    }
  }

  void rebuild(List<double> values) {
    _values
      ..clear()
      ..addAll(values);
    _total = 0.0;
    for (final value in values) {
      _total += value;
    }
    _regrow();
  }

  void _regrow() {
    var capacity = 8;
    while (capacity < _values.length + 1) {
      capacity <<= 1;
    }
    _tree = List<double>.filled(capacity, 0.0);
    for (var i = 0; i < _values.length; i += 1) {
      _add(i, _values[i]);
    }
  }

  double prefixSum(int index) {
    if (index < 0) return 0.0;
    var safeIndex = index >= length ? length : index + 1;
    var sum = 0.0;
    while (safeIndex > 0) {
      sum += _tree[safeIndex];
      safeIndex -= safeIndex & -safeIndex;
    }
    return sum;
  }

  int? firstPrefixGreaterThan(double target) {
    if (target < 0 || length == 0 || target >= total) return null;
    return _lowerBound(target, strict: true);
  }

  int? firstPrefixGreaterOrEqual(double target) {
    if (target <= 0 || length == 0 || target > total) return null;
    return _lowerBound(target, strict: false);
  }

  void _add(int index, double value) {
    var i = index + 1;
    while (i < _tree.length) {
      _tree[i] += value;
      i += i & -i;
    }
  }

  int _lowerBound(double target, {required bool strict}) {
    var index = 0;
    var bitMask = 1;
    while (bitMask < length) {
      bitMask <<= 1;
    }
    var sum = 0.0;
    while (bitMask != 0) {
      final next = index + bitMask;
      if (next <= length) {
        final nextSum = sum + _tree[next];
        final keepGoing = strict ? nextSum <= target : nextSum < target;
        if (keepGoing) {
          index = next;
          sum = nextSum;
        }
      }
      bitMask >>= 1;
    }
    return index;
  }
}
