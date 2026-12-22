import 'dart:async';
import 'dart:io' as io;
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, visibleForTesting;
import 'package:flutter/widgets.dart';

import 'package:night_reader/features/reader/chapter/reader_chapter_repository.dart';
import 'package:night_reader/features/reader/layout/reader_layout_spec.dart';

import '../core/chapter_layout_plan.dart';
import '../core/text_view_types.dart';
import '../geometry/text_geometry.dart';
import '../illustration/illustration_images.dart';
import '../measure/document_index.dart';
import '../measure/measurement_store.dart';
import '../paragraph/paragraph_cache.dart';
import '../pump/budget_governor.dart';
import '../pump/layout_pump.dart';
import '../text/chapter_text_window.dart';
import '../view/admission_controller.dart';
import 'layout_disk_cache.dart';
import '../text/text_preprocessor.dart';

/// [LayoutPipeline.waitForProgress] 等到的結果。
enum MaterializationWait {
  /// 有新的正文排好或取得了，再檢查一次。
  progressed,

  /// 剩下的工作只有取不到的相鄰章節，再等也不會有進展。
  frontierUnavailable,

  /// 呼叫端的操作已經作廢。
  cancelled,
}

/// 一個排版世代的排版管線：取得章節正文、切成 block 並排出換行計畫，
/// 視窗需要的 block 交給 [LayoutPump] 量測、畫成段落，量好的交給
/// admission 依序放進文件索引。
///
/// 一份只對應一個排版世代：字級、樣式或內容換代時丟掉整份換新的。
/// Runtime 發布新世代後（[isCurrentGeneration] 變成 false），這一份只留著
/// 畫紙下的舊正文，等紙蓋滿才丟（ADR 0018）：樣式停在這一代最後的值，
/// 不再開始排新的章節，進行中的章節作廢，不拿這一代的換行計畫配新一代的
/// 正文。[dispose] 後進行中的工作都作廢，結果不會再寫進共用的量測、文件
/// 索引與 admission。換行計畫與段落尺寸會讀寫 [diskCache]，丟掉時把這個
/// 世代量到的尺寸存回去。
final class LayoutPipeline {
  /// 測試用：這個程式累計的 [reconcile] 與 [_requestChapter] 次數。跳章失敗
  /// 後如果對同一個視窗反覆請求，這兩個數會和 block 數一起乘開。
  @visibleForTesting
  static int debugReconcileCallCount = 0;

  @visibleForTesting
  static int debugRequestChapterCallCount = 0;

  LayoutPipeline({
    required this._epoch,
    required ReaderLayoutSpec Function() layoutSpec,
    required this._publishedEpoch,
    required this._measurementStore,
    required this._documentIndex,
    required this._admission,
    required BudgetGovernor governor,
    required this._chapters,
    required this._preprocessor,
    required this._diskCache,
    required int paragraphCacheCapacity,
    required this._chapterCount,
    required this._textColor,
    required this._onProgress,
  }) : _readLayoutSpec = layoutSpec,
       _generationSpec = layoutSpec() {
    _namespace = MeasurementNamespace(
      epoch: _epoch,
      fingerprint: _fingerprintFor(_generationSpec),
    );
    _paragraphCache = ParagraphCache(capacity: paragraphCacheCapacity);
    _pump = LayoutPump(
      paragraphCache: _paragraphCache,
      measurementStore: _measurementStore,
      namespace: _namespace,
      governor: governor,
    );
    _geometry = TextGeometry(
      paragraphCache: _paragraphCache,
      epoch: _epoch,
      documentIndex: _documentIndex,
      blocksOf: blocksOf,
      layoutSpec: () => this.layoutSpec,
    );
    _admission.reset(epoch: _epoch, chapterCount: _chapterCount());
    _admission.attach(_pump.completed);
    _pumpEventsSub = _pump.completed.listen((_) {
      // Admission has consumed this result before demand is advanced. Newly
      // measured frontier blocks can therefore supply the same native frame.
      _onProgress();
    });
  }

  final LayoutEpoch _epoch;
  final ReaderLayoutSpec Function() _readLayoutSpec;

  /// Runtime 目前發布的世代。
  final LayoutEpoch Function() _publishedEpoch;
  ReaderLayoutSpec _generationSpec;
  final MeasurementStore _measurementStore;
  final DocumentIndex _documentIndex;
  final AdmissionController _admission;
  final ChapterTextWindow _chapters;
  final TextPreprocessor _preprocessor;
  final LayoutDiskCache? _diskCache;
  final int Function() _chapterCount;
  final Color Function() _textColor;

  /// 有 block 量好、或有章節排好時呼叫，讓呼叫端重新對齊視窗需求。
  final VoidCallback _onProgress;
  late final MeasurementNamespace _namespace;
  late final ParagraphCache _paragraphCache;
  late final LayoutPump _pump;
  late final TextGeometry _geometry;
  late final StreamSubscription<BlockReady> _pumpEventsSub;
  final Map<int, ChapterLayout> _layoutPlans = {};
  final Map<int, ChapterBlocks> _blocks = {};
  final Map<int, _ChapterMaterialization> _blocksInFlight = {};
  final Map<BlockKey, ParagraphLease> _viewportLeases = {};
  DocumentWindow? _window;
  Color? _windowColor;
  // 已在視窗內且排好的單塊只由持有者保管。尚未排好、跨邊界共用的段落
  // 和視窗外的定位點才需要在下次交付時重訪。
  Set<BlockKey> _revisit = {};

  /// 還在解碼的插圖：解好、交給排版之後才拿掉（[waitForProgress] 要等它）。
  final Map<BlockKey, Future<void>> _illustrationsInFlight = {};
  final IllustrationImages _illustrationImages = IllustrationImages.instance;
  final Set<({int chapter, String layoutIdentity})> _warmedChapters = {};
  bool _disposed = false;

  LayoutEpoch get epoch => _epoch;

  /// Runtime 還在這一代：沒有發布新的排版或內容世代，這一份也還沒丟。
  bool get isCurrentGeneration => !_disposed && _publishedEpoch() == _epoch;

  /// 這一代的排版樣式。同一代裡 Runtime 仍可能換掉不影響換行的部分（例如
  /// 內距），所以還在這一代時讀 Runtime 的；換代之後停在這一代最後的值，
  /// 和紙下舊正文的換行計畫、段落與幾何是同一份。
  ReaderLayoutSpec get layoutSpec {
    if (isCurrentGeneration) _generationSpec = _readLayoutSpec();
    return _generationSpec;
  }

  MeasurementNamespace get namespace => _namespace;
  ParagraphCache get paragraphCache => _paragraphCache;
  TextGeometry get geometry => _geometry;

  /// 畫面可以讀已定案的章首，定位的字排好了也用它（[ensureChapterAt]）。
  /// 反向跨章和寫快取仍等完整的換行計畫。
  ChapterBlocks? blocksOf(int chapter) =>
      _blocks[chapter] ?? _blocksInFlight[chapter]?.prefix;

  /// 取得 [chapter] 並排出換行計畫。同一章同時只排一次，後到的請求共用
  /// 結果並可提高優先順序。取不到正文時丟出
  /// [ReaderContentUnavailableException]；世代作廢（Runtime 換代或這一份
  /// 丟了）時回傳 null：取正文的途中 Runtime 可能因為正文換了而換代，拿到
  /// 的已經是新一代的正文。
  Future<ChapterBlocks?> ensureChapter(
    int chapter, {
    LayoutTaskPriority priority = LayoutTaskPriority.prefetch,
  }) {
    final cached = _blocks[chapter];
    if (cached != null) return Future.value(cached);
    if (!isCurrentGeneration) return Future.value(null);

    final pending = _blocksInFlight[chapter];
    if (pending != null) {
      pending.promote(priority);
      _pump.promoteChapterVisualLines(chapter, pending.priority);
      return pending.future;
    }

    final repository = _chapters;
    final preprocessor = _preprocessor;
    final materialization = _ChapterMaterialization(priority);
    bool current() =>
        isCurrentGeneration &&
        identical(_blocksInFlight[chapter], materialization);
    late final Future<ChapterBlocks?> task;
    task = () async {
      final text = await repository.load(chapter);
      if (!current()) return null;
      final plan = _layoutPlans[chapter];
      if (plan is ChapterLayoutPlan) {
        final restored = plan.materialize(text);
        _blocks[chapter] = restored;
        _admission.registerChapter(restored);
        return restored;
      }
      final spec = layoutSpec;
      final fingerprint = _fingerprintFor(spec);
      final stored = plan == null
          ? await _diskCache?.readPlan(text, fingerprint)
          : null;
      if (!current()) return null;
      if (stored != null) {
        _layoutPlans[chapter] = ChapterLayoutPlan(stored);
        _blocks[chapter] = stored;
        _admission.registerChapter(stored);
        unawaited(_warmDiskMetricsForChapter(stored));
        return stored;
      }
      final maxBlockChars = plan is ChapterLayoutStart
          ? plan.maxBlockChars
          : _pump.planningBlockChars;
      final rough = await preprocessor.process(
        text,
        maxBlockChars: maxBlockChars,
      );
      if (!current()) return null;
      final blocks = await _pump.planChapterVisualLines(
        rough,
        maxBlockChars: maxBlockChars,
        bodyStyle: BlockTextStyle.fromLayoutStyle(spec.style),
        titleStyle: BlockTextStyle.fromLayoutStyle(spec.style, isTitle: true),
        contentWidth: spec.textLayoutFrame.width,
        cellWidth: spec.cellWidth,
        textIndent: spec.style.textIndent.clamp(0, 8).toInt(),
        priority: materialization.priority,
        onProgress: (prefix) {
          if (!current()) return;
          final count = prefix.drawableBlockCount;
          if (count <= 0) return;
          _layoutPlans[chapter] ??= ChapterLayoutStart(maxBlockChars);
          materialization.publish(prefix);
          // 只在視窗正等這一塊時通知，章尾排版不反覆掃過已可見的範圍。
          if (_viewportLeases.containsKey(prefix.blocks[count - 1].key)) {
            _onProgress();
          }
        },
      );
      if (blocks == null || !current()) return null;
      _layoutPlans[chapter] = ChapterLayoutPlan(blocks);
      _blocks[chapter] = blocks;
      _admission.registerChapter(blocks);
      // Disk reads may improve later reuse; neither first paint nor command
      // completion waits for this optional cache.
      unawaited(_warmDiskMetricsForChapter(blocks));
      unawaited(_diskCache?.writePlan(blocks, fingerprint));
      return blocks;
    }();
    materialization.attach(task);
    _blocksInFlight[chapter] = materialization;
    void cleanUp() {
      if (identical(_blocksInFlight[chapter], materialization)) {
        _blocksInFlight.remove(chapter);
      }
    }

    // Cleanup observes completion only. It never changes the original task's
    // success/error semantics seen by the operation or prefetch owner.
    unawaited(task.then<void>((_) => cleanUp(), onError: (_, _) => cleanUp()));
    return task;
  }

  /// 定位到 [chapter] 的 [charOffset] 用：那個字所在的一塊可以畫了就先
  /// 交出，不等章尾排完換行；停在章尾時等整章。先交出的和整章排完的是
  /// 同一份，之後只會往後接。其他同 [ensureChapter]。
  Future<ChapterBlocks?> ensureChapterAt(int chapter, int charOffset) async {
    final whole = ensureChapter(chapter, priority: LayoutTaskPriority.anchor);
    final pending = _blocksInFlight[chapter];
    if (pending == null) return whole;
    final blocks = await Future.any([pending.reach(charOffset), whole]);
    if (blocks == null || !isCurrentGeneration) return null;
    if (blocks.finalBlockCount == null) {
      _relaxChapter(chapter, pending);
      // 章末那一塊要整章排完才能畫，排完時再對齊一次視窗。
      unawaited(
        whole.then<void>((done) {
          if (done != null && !_disposed) _onProgress();
        }, onError: (_, _) {}),
      );
    }
    return blocks;
  }

  /// 目前要的內容都有了：這一章剩下的換行排到其他需求後面。
  void _relaxChapter(int chapter, _ChapterMaterialization pending) {
    pending.priority = LayoutTaskPriority.prefetch;
    _pump.relaxChapterVisualLines(chapter);
  }

  /// 以 [chapter] 為中心、前後各留 [ChapterTextWindow.windowRadius]
  /// 章的需求範圍。
  void demandAround(int chapter) {
    _setDemandRange(
      math.max(0, chapter - _chapters.windowRadius),
      math.min(_chapterCount() - 1, chapter + _chapters.windowRadius),
    );
  }

  /// 依目前看到的正文範圍與最近一次位移（均為邏輯像素）調整
  /// 要留在記憶體的章節，並請求這個範圍內還沒排好的 block。
  void reconcile({
    required double offset,
    required double viewportHeight,
    required int windowCenter,
    double scrollStep = 0,
  }) {
    debugReconcileCallCount++;
    final top = offset - _admission.backwardGuaranteedWindow;
    final bottom = offset + viewportHeight + _admission.guaranteedWindow;
    final keys = _documentIndex.window(top, bottom);
    final needBackward = _admission.needsBackward(keys, top, scrollStep);
    _pump.scrollDemand = scrollStep == 0
        ? null
        : _scrollDemand(offset, offset + viewportHeight, scrollStep);
    var first = math.max(0, windowCenter - _chapters.windowRadius);
    var last = math.min(
      _chapterCount() - 1,
      windowCenter + _chapters.windowRadius,
    );
    if (keys.isNotEmpty) {
      first = math.min(first, keys.first.chapterIndex);
      last = math.max(last, keys.last.chapterIndex);
    }
    // Keep an in-progress frontier load until it supplies this demand. The
    // outermost chapter may not yet have any admitted geometry.
    if (_documentIndex.afterExtent < bottom &&
        !_admission.atForwardBookBoundary) {
      last = math.max(
        last,
        math.min(
          _chapterCount() - 1,
          (_documentIndex.forwardEdgeKey?.chapterIndex ?? windowCenter) + 1,
        ),
      );
    }
    if (needBackward) {
      first = math.min(first, math.max(0, _admission.previousChapter));
    }
    _setDemandRange(first, last);
    _requestWindow(keys, bottom, needBackward: needBackward);
  }

  ScrollDemand _scrollDemand(double first, double last, double step) {
    final forward = step > 0;
    final edge = _documentIndex.forwardEdgeKey ?? _documentIndex.centerKey;
    // 往前可逐塊交付章首；回捲則在本章還沒捲完時，先拿上章完整的
    // 換行計畫。先前章節若還在排，直接沿用同一次工作。
    final chapter = forward
        ? edge.chapterIndex + (_blocks.containsKey(edge.chapterIndex) ? 1 : 0)
        : _admission.previousChapter;
    return ScrollDemand(
      visible: _documentIndex.window(first, last),
      step: step,
      remaining: forward
          ? _documentIndex.afterExtent - last
          : _documentIndex.beforeExtent + first,
      lead: forward
          ? _admission.guaranteedWindow
          : _admission.backwardGuaranteedWindow,
      prepareChapter: chapter,
    );
  }

  /// 請求 [top, bottom] 內與緊接在已放行邊緣之外的 block；[anchorKey]
  /// 最優先。視窗外的 block 不再保留段落。
  void requestWindow(double top, double bottom, {BlockKey? anchorKey}) {
    _pump.scrollDemand = null;
    final window = _documentIndex.window(top, bottom);
    _requestWindow(
      window,
      bottom,
      needBackward: _admission.needsBackward(window, top, 0),
      anchorKey: anchorKey,
    );
  }

  void _requestWindow(
    DocumentWindow window,
    double bottom, {
    required bool needBackward,
    BlockKey? anchorKey,
  }) {
    final color = _textColor();
    final previous = _window;
    final stable = previous != null && previous.isCurrent;
    final shared = stable && color == _windowColor ? previous : null;
    final needForward =
        _documentIndex.afterExtent < bottom &&
        !_admission.atForwardBookBoundary;
    if (shared != null &&
        shared.covers(window) &&
        window.covers(shared) &&
        _revisit.isEmpty &&
        anchorKey == null &&
        !needForward &&
        !needBackward) {
      return;
    }
    final revisit = <BlockKey>{};
    final groups = <BlockKey>{};
    // 一個視窗裡同一個章節有很多 block：沒有 block 的章節只請求一次，
    // 不照 block 數各請求一次。否則每個請求完成都再 reconcile，次數會相
    // 乘（跳章失敗、舊章的文字已被放掉時最明顯）。
    final requestedChapters = <int, LayoutTaskPriority>{};
    void requestChapter(int chapter, LayoutTaskPriority priority) {
      final previous = requestedChapters[chapter];
      if (previous != null && previous.index <= priority.index) return;
      requestedChapters[chapter] = priority;
      _requestChapter(chapter, priority: priority);
    }

    void retain(BlockKey key) {
      if (!window.contains(key)) revisit.add(key);
      _viewportLeases.putIfAbsent(
        key,
        () => _paragraphCache.retain(
          key,
          _epoch,
          onChanged: () => _revisit.add(key),
        ),
      );
    }

    void request(BlockKey key, {bool anchor = false}) {
      final blocks = blocksOf(key.chapterIndex);
      if (blocks == null || key.blockIndex >= blocks.drawableBlockCount) {
        retain(key);
        revisit.add(key);
        requestChapter(
          key.chapterIndex,
          anchor ? LayoutTaskPriority.anchor : LayoutTaskPriority.visible,
        );
        return;
      }
      final group = blocks.groupContaining(key);
      if (group.isEmpty || !groups.add(group.first.key)) return;
      for (final block in group) {
        retain(block.key);
        if (group.length > 1) revisit.add(block.key);
      }
      final ready = group.every(
        (block) =>
            _measurementStore.get(_namespace, block.key) != null &&
            _viewportLeases[block.key]!.entry?.bakedColor == color,
      );
      if (!ready) {
        revisit.add(key);
        _submitGroupTask(blocks, group, anchor: anchor);
      } else {
        for (final block in group) {
          if (_documentIndex.metricsFor(block.key) == null) {
            _admission.offer(
              BlockReady(
                key: block.key,
                epoch: _epoch,
                metrics: _measurementStore.get(_namespace, block.key)!,
              ),
            );
          }
        }
      }
    }

    if (anchorKey != null) request(anchorKey, anchor: true);
    for (final key in window.outside(shared)) {
      if (key != anchorKey) request(key);
    }
    if (shared != null) {
      for (final key in _revisit) {
        if (key != anchorKey && shared.contains(key) && window.contains(key)) {
          request(key);
        }
      }
    }
    if (_documentIndex.metricsFor(_documentIndex.centerKey) != null) {
      if (needForward && _documentIndex.afterExtent < bottom) {
        final key = _admission.nextForwardKey;
        if (key != null) request(key);
      }
      if (needBackward) {
        final key = _admission.nextBackwardKey;
        if (key != null) {
          request(key);
        } else {
          requestChapter(
            _admission.previousChapter,
            LayoutTaskPriority.visible,
          );
        }
      }
    }
    // 前一輪缺、這一輪已經夠用的章節讓出優先，剩下的時間先給還缺的那章。
    for (final MapEntry(key: chapter, value: pending)
        in _blocksInFlight.entries) {
      if (pending.priority == LayoutTaskPriority.visible &&
          !requestedChapters.containsKey(chapter)) {
        _relaxChapter(chapter, pending);
      }
    }
    // 先取得新段落再放掉離開的。失效後舊索引不能再拿來查位置。
    void releaseOutside(BlockKey key) {
      if (!window.contains(key) && !revisit.contains(key)) {
        _viewportLeases.remove(key)?.release();
      }
    }

    if (stable) {
      previous.outside(window).forEach(releaseOutside);
      _revisit.forEach(releaseOutside);
    } else if (previous != null) {
      _viewportLeases.keys.toList(growable: false).forEach(releaseOutside);
    }
    if (_revisit.isNotEmpty) {
      _pump.retainViewportLayouts(_viewportLeases.containsKey);
    }
    _revisit = revisit;
    _window = window;
    _windowColor = color;
  }

  /// [top, bottom] 是否已經全部放進文件索引、段落也都畫好；超出書首或
  /// 書尾的部分不用等。
  bool windowReady(double top, double bottom) {
    if (_documentIndex.admittedCount == 0) return false;
    if (-_documentIndex.beforeExtent > top + 0.001 &&
        !_admission.atBackwardBookBoundary) {
      return false;
    }
    if (_documentIndex.afterExtent < bottom - 0.001 &&
        !_admission.atForwardBookBoundary) {
      return false;
    }
    final requested = _documentIndex.window(top, bottom);
    final held = _window;
    if (held != null && held.covers(requested)) {
      return _revisit.every(
        (key) =>
            !requested.contains(key) || _viewportLeases[key]?.entry != null,
      );
    }
    return requested
        .outside(null)
        .every((key) => _paragraphCache.contains(key, _epoch));
  }

  /// 本機可以排的內容已排完，剩下的範圍要等相鄰章節。
  bool get waitingOnlyForChapter =>
      _pump.queueDepth == 0 &&
      _illustrationsInFlight.isEmpty &&
      _blocksInFlight.isNotEmpty;

  /// 還有排版工作就等一幀，否則等任一章可以開始顯示。完全
  /// 沒有工作在跑時代表呼叫端的等待永遠不會結束，直接丟出錯誤。這一份
  /// 不再是 Runtime 這一代（[isCurrentGeneration]）時和呼叫端作廢一樣，
  /// 回傳 [MaterializationWait.cancelled]：它不會再排新的章節。
  Future<MaterializationWait> waitForProgress(
    bool Function() isCallerCurrent,
  ) async {
    bool isCurrent() => isCurrentGeneration && isCallerCurrent();
    if (!isCurrent()) return MaterializationWait.cancelled;
    if (_pump.queueDepth > 0) {
      await _nextFrame();
      return isCurrent()
          ? MaterializationWait.progressed
          : MaterializationWait.cancelled;
    }
    // 只剩插圖在解碼時等它解好、交給排版。
    if (_illustrationsInFlight.isNotEmpty) {
      await Future.any(_illustrationsInFlight.values);
      return isCurrent()
          ? MaterializationWait.progressed
          : MaterializationWait.cancelled;
    }

    final pending = <int, Future<({int chapter, bool unavailable})>>{
      for (final entry in _blocksInFlight.entries)
        entry.key: _observeSpeculativeMaterialization(
          entry.key,
          entry.value.nextProgress,
        ),
    };
    if (pending.isEmpty) {
      throw StateError(
        'Text view restore stalled with no layout work or chapter acquisition in flight.',
      );
    }

    while (pending.isNotEmpty) {
      final outcome = await Future.any(pending.values);
      unawaited(pending.remove(outcome.chapter));
      if (!isCurrent()) return MaterializationWait.cancelled;
      if (!outcome.unavailable) return MaterializationWait.progressed;
    }
    return MaterializationWait.frontierUnavailable;
  }

  /// 把 [blocks] 裡 [start, end) 涵蓋的段落排好並保留，直到呼叫端釋放
  /// 回傳的 lease。
  Future<List<ParagraphLease>> retainRange(
    ChapterBlocks blocks,
    int start,
    int end,
    bool Function() isCurrent,
  ) async {
    final range = ChapterTextRange(math.max(0, start), math.max(0, end));
    final targets = blocks.blocks
        .where(
          (block) =>
              block.charRange.intersects(range) ||
              (range.isEmpty && block.charRange.containsOffset(range.start)),
        )
        .toList(growable: false);
    // This command owns these drawables until its geometry query and native
    // movement finish. Viewport prefetch may independently release its leases.
    final leases = <ParagraphLease>[];
    final groups = <BlockKey>{};
    try {
      for (final block in targets) {
        leases.add(_paragraphCache.retain(block.key, _epoch));
        if (!_paragraphCache.containsFresh(block.key, _epoch, _textColor())) {
          final group = blocks.groupContaining(block.key);
          if (groups.add(group.first.key)) {
            _submitGroupTask(blocks, group, anchor: true);
          }
        }
      }
      while (isCurrent() &&
          !targets.every(
            (block) =>
                _paragraphCache.containsFresh(block.key, _epoch, _textColor()),
          )) {
        final wait = await waitForProgress(isCurrent);
        switch (wait) {
          case MaterializationWait.progressed:
            continue;
          case MaterializationWait.cancelled:
            break;
          case MaterializationWait.frontierUnavailable:
            throw StateError(
              'Text view target range is not materialized and only unavailable '
              'speculative frontier work remains.',
            );
        }
      }
      return leases;
    } catch (_) {
      for (final lease in leases) {
        lease.release();
      }
      rethrow;
    }
  }

  /// 已排好的正文在章節邊緣結束、而相鄰章節取不到時，那一章與取不到的
  /// 原因；不在邊緣或那一章沒有失敗時回傳 null。
  ({int chapter, ReaderContentUnavailableException failure})?
  unavailableFrontier({required bool forward}) {
    // 中心 block 之前還沒放行任何 block 時，最上緣就是中心 block 本身。
    final center = _documentIndex.centerKey;
    final edge = forward
        ? _documentIndex.forwardEdgeKey
        : _documentIndex.backwardEdgeKey ??
              (_documentIndex.metricsFor(center) == null ? null : center);
    if (edge == null) return null;
    // 章尾要整章排完才知道是哪一塊，章首不用。
    final blocks = forward
        ? _blocks[edge.chapterIndex]
        : blocksOf(edge.chapterIndex);
    if (blocks == null || blocks.blocks.isEmpty) return null;
    final atChapterEdge = forward
        ? edge == blocks.blocks.last.key
        : edge.blockIndex == 0;
    if (!atChapterEdge) return null;
    final chapter = edge.chapterIndex + (forward ? 1 : -1);
    if (chapter < 0 || chapter >= _chapterCount()) return null;
    final failure = _chapters.failureOf(chapter);
    if (failure == null) return null;
    return (chapter: chapter, failure: failure);
  }

  /// 這一側已經排好的正文不會再變多：書頭或書尾已經排進來，或排好的正文
  /// 停在章節邊緣、相鄰那一章取不到（重試前都不會再接上）。捲動在這一側
  /// 停得住的範圍從此固定。
  bool edgeFinal({required bool forward}) => forward
      ? _admission.atForwardBookBoundary ||
            unavailableFrontier(forward: true) != null
      : _admission.atBackwardBookBoundary ||
            unavailableFrontier(forward: false) != null;

  /// 忘掉 [chapter] 上次取不到的紀錄，馬上再取一次。
  void retryChapter(int chapter) {
    _chapters.forgetFailure(chapter);
    // 還在進行中的那次取得讀的是記下來的失敗，一定會失敗；不要讓重試併進去。
    _blocksInFlight.remove(chapter);
    _requestChapter(chapter, priority: LayoutTaskPriority.visible);
  }

  /// 文件索引改以 [centerKey] 為中心重新開始放行；不在記憶體範圍內的
  /// 章節連換行計畫一起放掉。
  void resetDocument(BlockKey centerKey) {
    _releaseViewportLeases();
    _documentIndex.reset(centerKey: centerKey);
    _admission.reset(epoch: _epoch, chapterCount: _chapterCount());
    // Only a document reset relinquishes the old world. Raw-cache eviction
    // never removes coordinates underneath a mounted viewport.
    for (final oldChapter in _layoutPlans.keys.toList(growable: false)) {
      if (!_chapters.isResident(oldChapter)) _releaseChapter(oldChapter);
    }
    for (final shape in _blocks.values) {
      _admission.registerChapter(shape);
    }
  }

  /// 處理章節正文的載入、釋放與失效；回傳畫面是否要重建。
  bool handleChapterEvent(ChapterEvent event) {
    if (_disposed) return false;
    switch (event.kind) {
      case ChapterEventKind.loaded:
        if (_chapters.isResident(event.chapterId)) {
          _requestChapter(event.chapterId);
        }
        return false;
      case ChapterEventKind.evicted:
        // The active document keeps only text-free boundaries and metrics.
        // Raw text can be released without reinterpreting its geometry.
        if (!_chapters.isResident(event.chapterId)) {
          _blocks.remove(event.chapterId);
          _blocksInFlight.remove(event.chapterId);
        }
        return false;
      case ChapterEventKind.invalidated:
        _releaseChapter(event.chapterId);
        _documentIndex.invalidateChapter(event.chapterId);
        return true;
    }
  }

  /// 丟掉還沒開始的段落排版（章節換行計畫照常進行）。
  void clearPendingLayouts() {
    _pump.scrollDemand = null;
    _pump.clearPendingLayouts();
  }

  void onScrollStateChanged(PumpState state) =>
      _pump.onScrollStateChanged(state);

  /// 作廢這個世代：放掉段落與排版工作，把量到的段落尺寸存進磁碟快取。
  void dispose() {
    if (_disposed) return;
    _disposed = true;
    final diskCache = _diskCache;
    if (diskCache != null) {
      // 只有已排完、沒有插圖的章節能重用尺寸。
      final identities = <int, String>{
        for (final plan in _layoutPlans.values.whereType<ChapterLayoutPlan>())
          if (!plan.hasIllustrations) plan.chapterIndex: plan.layoutIdentity,
      };
      final snapshot = <BlockKey, BlockMetrics>{
        for (final entry in _measurementStore.snapshot(_namespace).entries)
          if (identities.containsKey(entry.key.chapterIndex))
            entry.key: entry.value,
      };
      unawaited(
        diskCache.writeMetrics(
          snapshot,
          fingerprint: _namespace.fingerprint,
          chapterLayoutIdentities: identities,
        ),
      );
    }
    _releaseViewportLeases();
    _pumpEventsSub.cancel();
    _pump.dispose();
    _paragraphCache.dispose();
    _measurementStore.invalidateNamespace(_namespace);
  }

  void _setDemandRange(int first, int last) {
    _pump.setDemandRange(first, last);
    if (_chapters.residentFirst == first && _chapters.residentLast == last) {
      return;
    }
    _chapters.setResidentRange(first, last);
  }

  void _requestChapter(
    int chapter, {
    LayoutTaskPriority priority = LayoutTaskPriority.prefetch,
  }) {
    if (chapter < 0 || chapter >= _chapterCount()) return;
    debugRequestChapterCallCount++;
    final first = math.min(_chapters.residentFirst ?? chapter, chapter);
    final last = math.max(_chapters.residentLast ?? chapter, chapter);
    _setDemandRange(first, last);
    if (_blocks[chapter] != null) return;
    // 已經在取得這一章的，只把優先度提高；不再多開一次 materialize。
    // 每次 materialize 完成都會 [_onProgress]，重複的請求會讓 reconcile
    // 和後續請求一起乘開。
    final pending = _blocksInFlight[chapter];
    if (pending != null) {
      pending.promote(priority);
      _pump.promoteChapterVisualLines(chapter, pending.priority);
      return;
    }
    unawaited(_materializeChapter(chapter, priority));
  }

  Future<void> _materializeChapter(
    int chapter,
    LayoutTaskPriority priority,
  ) async {
    try {
      final blocks = await ensureChapter(chapter, priority: priority);
      if (blocks != null && !_disposed) _onProgress();
    } on ReaderContentUnavailableException {
      // Speculative neighbor acquisition may be unavailable. This is neither
      // operation cancellation nor a text-view deterministic-core failure.
    }
  }

  Future<({int chapter, bool unavailable})> _observeSpeculativeMaterialization(
    int chapter,
    Future<ChapterBlocks?> load,
  ) async {
    try {
      await load;
      return (chapter: chapter, unavailable: false);
    } on ReaderContentUnavailableException {
      // The operation target was acquired before this wait. A neighboring
      // speculative chapter being unavailable is a bounded external frontier,
      // not cancellation and not a failure of the target or text-view core.
      return (chapter: chapter, unavailable: true);
    }
  }

  void _releaseChapter(int chapter) {
    _blocks.remove(chapter);
    _layoutPlans.remove(chapter);
    _blocksInFlight.remove(chapter);
    _warmedChapters.removeWhere((entry) => entry.chapter == chapter);
    _pump.invalidateChapter(chapter);
    _measurementStore.invalidateChapter(chapter);
    _paragraphCache.invalidateChapter(chapter);
    _admission.invalidateChapter(chapter);
  }

  void _releaseViewportLeases() {
    _window = null;
    _revisit.clear();
    for (final lease in _viewportLeases.values) {
      lease.release();
    }
    _viewportLeases.clear();
  }

  void _submitGroupTask(
    ChapterBlocks blocks,
    List<ChapterBlock> group, {
    bool anchor = false,
  }) {
    final head = group.first;
    if (head.illustration != null) {
      _submitIllustration(blocks, head);
      return;
    }
    final headKey = head.key;
    final last = group.last;
    final spec = layoutSpec;
    _pump.submit(
      LayoutTask(
        block: head,
        continuationBlocks: group.length > 1
            ? group.sublist(1)
            : const <ChapterBlock>[],
        epoch: _epoch,
        fingerprint: _namespace.fingerprint,
        textStyle: BlockTextStyle.fromLayoutStyle(
          spec.style,
          isTitle: head.isTitle,
        ),
        contentWidth: spec.textLayoutFrame.width,
        cellWidth: spec.cellWidth,
        textColor: _textColor(),
        priority: _priorityFor(headKey, anchor: anchor),
        indentChars: indentCharsFor(head, spec),
        trailingSpacing: _trailingSpacingFor(blocks, last, spec),
        readerOwnedLinePlan: true,
      ),
    );
  }

  /// 插圖塊不排字：照圖的大小算高度，圖解碼好才交給排版（ADR 0050），
  /// 紙掀開時圖一定畫得出來。解不開的圖當作不存在：交出沒有高度的塊（章末
  /// 的照樣留章節間距），不畫。
  void _submitIllustration(ChapterBlocks blocks, ChapterBlock block) {
    final illustration = block.illustration!;
    if (_illustrationsInFlight.containsKey(block.key)) return;
    final spec = layoutSpec;
    final isChapterEnd = block.blockIndex == blocks.blocks.length - 1;
    // 章末留章節間距，同字的章末塊（[readerBlockTrailingSpacing]）。
    final trailingSpacing = isChapterEnd
        ? readerBlockTrailingSpacing(
            spec.style,
            isTitle: false,
            isChapterEnd: true,
          )
        : 0.0;
    final box = IllustrationBox.layout(
      illustration,
      contentWidth: spec.textLayoutFrame.width,
      maxHeight: spec.contentHeight,
      devicePixelRatio: _devicePixelRatio(),
      gap: readerIllustrationGap(spec.style),
      trailingSpacing: trailingSpacing,
    );
    final textColor = _textColor();
    final work = () async {
      final image = await _illustrationImages.load(
        illustration.path,
        box.decodeWidth,
      );
      if (!isCurrentGeneration) return;
      // 完成通知同步送出：回來時排版已經收到這一塊。
      _pump.completeIllustration(
        block: block,
        epoch: _epoch,
        paint: image == null
            ? null
            : IllustrationPaint(path: illustration.path, box: box),
        height: image == null ? trailingSpacing : box.blockHeight,
        textColor: textColor,
      );
    }();
    _illustrationsInFlight[block.key] = work;
    unawaited(
      work.whenComplete(() => _illustrationsInFlight.remove(block.key)),
    );
  }

  static double _devicePixelRatio() {
    final views = WidgetsBinding.instance.platformDispatcher.views;
    return views.isEmpty ? 1.0 : views.first.devicePixelRatio;
  }

  LayoutTaskPriority _priorityFor(BlockKey key, {required bool anchor}) {
    if (anchor) return LayoutTaskPriority.anchor;
    if (_blocksInFlight[key.chapterIndex]?.prefix != null) {
      return LayoutTaskPriority.visible;
    }
    final center = _documentIndex.centerKey;
    if (key.chapterIndex == center.chapterIndex &&
        (key.blockIndex - center.blockIndex).abs() <= 40) {
      return LayoutTaskPriority.visible;
    }
    return LayoutTaskPriority.prefetch;
  }

  static double _trailingSpacingFor(
    ChapterBlocks blocks,
    ChapterBlock block,
    ReaderLayoutSpec spec,
  ) {
    final nextIndex = block.blockIndex + 1;
    final isChapterEnd = nextIndex >= blocks.blocks.length;
    if (!isChapterEnd) {
      final next = blocks.blocks[nextIndex];
      if (next.isContinuation &&
          next.sourceParagraphIndex == block.sourceParagraphIndex) {
        return 0.0;
      }
    }
    return readerBlockTrailingSpacing(
      spec.style,
      isTitle: block.isTitle,
      isChapterEnd: isChapterEnd,
    );
  }

  Future<void> _warmDiskMetricsForChapter(ChapterBlocks blocks) async {
    final diskCache = _diskCache;
    if (diskCache == null) return;
    final warmKey = (
      chapter: blocks.chapterIndex,
      layoutIdentity: blocks.layoutIdentity,
    );
    if (!_warmedChapters.add(warmKey)) return;
    await diskCache.warmMetrics(
      blocks,
      namespace: _namespace,
      put: (key, metrics) {
        if (!_disposed &&
            _warmedChapters.contains(warmKey) &&
            _measurementStore.get(_namespace, key) == null) {
          _measurementStore.put(_namespace, key, metrics);
        }
      },
    );
  }

  static StyleFingerprint _fingerprintFor(ReaderLayoutSpec spec) {
    return StyleFingerprint.fromLayoutSpec(
      spec,
      platformFontSignature:
          '${defaultTargetPlatform.name}:${io.Platform.operatingSystemVersion}',
    );
  }
}

Future<void> _nextFrame() {
  WidgetsBinding.instance.ensureVisualUpdate();
  return WidgetsBinding.instance.endOfFrame;
}

final class _ChapterMaterialization {
  _ChapterMaterialization(this.priority);

  LayoutTaskPriority priority;
  ChapterBlocks? prefix;
  late final Future<ChapterBlocks?> future;
  final _first = Completer<ChapterBlocks?>();
  final _reaching = <_ReachWait>[];

  // 翻頁可能在正文送到之前就已開始等。章首先排好就讓它重查視窗。沒有
  // 章首可交付時由原任務傳回結果。
  Future<ChapterBlocks?> get nextProgress =>
      prefix == null ? Future.any([_first.future, future]) : future;

  /// 等 [charOffset] 所在的那一塊可以畫。停在章尾或章節作廢時不會完成，
  /// 呼叫端和 [future] 一起等。
  Future<ChapterBlocks> reach(int charOffset) {
    final wait = _ReachWait(charOffset);
    final blocks = prefix;
    if (blocks == null || !wait.check(blocks)) _reaching.add(wait);
    return wait.reached.future;
  }

  void publish(ChapterBlocks blocks) {
    if (prefix == null) {
      prefix = blocks;
      _first.complete(blocks);
    }
    if (_reaching.isNotEmpty) {
      _reaching.removeWhere((wait) => wait.check(blocks));
    }
  }

  void attach(Future<ChapterBlocks?> task) {
    future = task;
  }

  void promote(LayoutTaskPriority next) {
    if (next.index < priority.index) priority = next;
  }
}

/// 等一個字排好；看過的塊不重看。
final class _ReachWait {
  _ReachWait(this.charOffset);

  final int charOffset;
  final reached = Completer<ChapterBlocks>();
  int _checked = 0;

  bool check(ChapterBlocks blocks) {
    for (; _checked < blocks.drawableBlockCount; _checked += 1) {
      if (blocks.blocks[_checked].holdsCharOffset(charOffset)) {
        reached.complete(blocks);
        return true;
      }
    }
    return false;
  }
}
