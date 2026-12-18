import 'dart:async';

import 'package:flutter/foundation.dart';

import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/measure/document_index.dart';

final class AdmissionController extends ChangeNotifier {
  AdmissionController({
    required this.documentIndex,
    this.guaranteedWindow = 3000,
    this.backwardGuaranteedWindow = 3000,
  });

  final DocumentIndex documentIndex;

  /// 視窗下緣之後／上緣之前預先排版的距離。開書與跳章時若只剩視窗外的
  /// 章節還在取得，當頁先顯示，正文到達後再補足領先量。
  ///
  /// LayoutPump 在拖動與慣性捲動期間仍持續取得每幀時間片補足領先量，
  /// 領先量只需吸收短暫的速度尖峰，不必預先囤積大量正文；前後對稱即可，
  /// 同時縮短開書與跳章前的等待。
  final double guaranteedWindow;
  final double backwardGuaranteedWindow;
  StreamSubscription<BlockReady>? _subscription;
  final Map<BlockKey, BlockMetrics> _pending = <BlockKey, BlockMetrics>{};
  final Map<int, int> _chapterBlockCounts = <int, int>{};
  LayoutEpoch _epoch = LayoutEpoch.initial;
  int _chapterCount = 0;
  bool _notifyScheduled = false;
  bool _disposed = false;

  bool get atForwardBookBoundary {
    final chapter = _chapterCount - 1;
    final count = _chapterBlockCounts[chapter];
    if (chapter < 0 || count == null || count <= 0) return false;
    return documentIndex.metricsFor(
          BlockKey(chapterIndex: chapter, blockIndex: count - 1),
        ) !=
        null;
  }

  bool get atBackwardBookBoundary {
    if (_chapterCount <= 0) return true;
    return documentIndex.metricsFor(
          const BlockKey(chapterIndex: 0, blockIndex: 0),
        ) !=
        null;
  }

  void reset({required LayoutEpoch epoch, required int chapterCount}) {
    _epoch = epoch;
    _chapterCount = chapterCount;
    _pending.clear();
    _chapterBlockCounts.clear();
  }

  void registerChapter(ChapterBlocks blocks) {
    _chapterBlockCounts[blocks.chapterIndex] = blocks.finalBlockCount!;
    _flushPending();
  }

  /// Revoke a chapter's shape only for semantic invalidation or explicit
  /// document replacement. Raw cache eviction does not revoke active geometry.
  void invalidateChapter(int chapterIndex) {
    _chapterBlockCounts.remove(chapterIndex);
    _pending.removeWhere((key, _) => key.chapterIndex == chapterIndex);
  }

  void attach(Stream<BlockReady> completed) {
    _subscription?.cancel();
    _subscription = completed.listen(offer);
  }

  void offer(BlockReady ready) {
    if (ready.epoch != _epoch) return;
    final existing = documentIndex.metricsFor(ready.key);
    if (existing != null) {
      // Paragraph 可能因 LRU、換色或重建而再次量測。若幾何真的改變，不能
      // 只替換 Paragraph 卻保留舊 extent，否則下一個 block 仍會從舊座標
      // 開始而造成重疊／裁字。DocumentIndex 會重建 Fenwick 座標並通知
      // sliver relayout；相同 metrics 則零成本返回。
      if (existing != ready.metrics) {
        documentIndex.admit(ready.key, ready.metrics);
        _scheduleNotify();
      }
      return;
    }
    _pending[ready.key] = ready.metrics;
    _flushPending();
  }

  void _flushPending() {
    if (_pending.isEmpty) return;
    var changed = false;
    while (true) {
      var admittedThisRound = false;
      final center = documentIndex.centerKey;
      if (documentIndex.metricsFor(center) == null) {
        admittedThisRound = _admitIfReady(center);
      } else {
        final forward = nextForwardKey;
        if (forward != null) {
          admittedThisRound = _admitIfReady(forward) || admittedThisRound;
        }
        final backward = nextBackwardKey;
        if (backward != null) {
          admittedThisRound = _admitIfReady(backward) || admittedThisRound;
        }
      }
      if (!admittedThisRound) break;
      changed = true;
    }
    if (changed) _scheduleNotify();
  }

  void _scheduleNotify() {
    if (_notifyScheduled || _disposed) return;
    _notifyScheduled = true;
    scheduleMicrotask(() {
      _notifyScheduled = false;
      if (!_disposed) notifyListeners();
    });
  }

  bool _admitIfReady(BlockKey key) {
    final metrics = _pending[key];
    if (metrics == null) return false;
    Map<BlockKey, double>? previousTops;
    assert(() {
      previousTops = <BlockKey, double>{
        for (final existingKey in documentIndex.keys)
          existingKey: documentIndex.topOf(existingKey)!,
      };
      return true;
    }());
    _pending.remove(key);
    documentIndex.admit(key, metrics);
    assert(() {
      final tops = previousTops;
      if (tops == null) return true;
      for (final entry in tops.entries) {
        final currentTop = documentIndex.topOf(entry.key);
        if (currentTop == null || (currentTop - entry.value).abs() > 0.000001) {
          return false;
        }
      }
      return true;
    }(), 'I3: admitting an exact edge block moved existing coordinates.');
    return true;
  }

  /// 往後只接緊鄰的下一塊。整章排完才知道總數，在那之前不能
  /// 跳到下一章，也不能把剛交出的最後一塊當成書尾。
  BlockKey? get nextForwardKey {
    final edge = documentIndex.forwardEdgeKey ?? documentIndex.centerKey;
    final count = _chapterBlockCounts[edge.chapterIndex];
    if (count == null || edge.blockIndex + 1 < count) {
      return BlockKey(
        chapterIndex: edge.chapterIndex,
        blockIndex: edge.blockIndex + 1,
      );
    }
    final nextChapter = edge.chapterIndex + 1;
    if (nextChapter >= _chapterCount) return null;
    return BlockKey(chapterIndex: nextChapter, blockIndex: 0);
  }

  /// 兩側的預排距離不隨速度增加。回捲時若下一次位移會讓章界進入
  /// 預排範圍，先接一塊真正的章尾。只看視窗第一章，不能一路接過短章。
  bool needsBackward(DocumentWindow window, double top, double step) {
    if (atBackwardBookBoundary) return false;
    final gap = top + documentIndex.beforeExtent;
    if (gap < 0) return true;
    if (step >= 0 || gap > -step || !window.isNotEmpty) return false;
    final edge = documentIndex.backwardEdgeKey ?? documentIndex.centerKey;
    return edge.blockIndex == 0 &&
        edge.chapterIndex == window.first.chapterIndex;
  }

  /// 還不知道總塊數時就能先排這一章的換行，不能先猜末段的編號。
  int get previousChapter =>
      (documentIndex.backwardEdgeKey ?? documentIndex.centerKey).chapterIndex -
      1;

  /// 反向跨章需要前一章真正的最後一塊。
  BlockKey? get nextBackwardKey {
    final edge = documentIndex.backwardEdgeKey ?? documentIndex.centerKey;
    if (edge.blockIndex > 0) {
      return BlockKey(
        chapterIndex: edge.chapterIndex,
        blockIndex: edge.blockIndex - 1,
      );
    }
    final previous = previousChapter;
    final count = _chapterBlockCounts[previous];
    if (previous < 0 || count == null || count <= 0) return null;
    return BlockKey(chapterIndex: previous, blockIndex: count - 1);
  }

  @override
  void dispose() {
    _disposed = true;
    _subscription?.cancel();
    super.dispose();
  }
}
