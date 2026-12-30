import 'dart:async';
import 'dart:collection';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/scheduler.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/paragraph/paragraph_cache.dart';

import '../geometry/text_geometry.dart';
import '../layout/reader_paragraph_layout.dart';
import '../measure/document_index.dart';
import '../measure/measurement_store.dart';
import '../layout/visual_line_layout_engine.dart';
import 'budget_governor.dart';
import 'layout_cost_model.dart';

/// 這次位移對應的可見範圍、剩餘距離與下一份要接上的換行計畫。
/// 隨視窗重算，轉向後不沿用佇列裡上一次提升的優先度。
final class ScrollDemand {
  const ScrollDemand({
    required this.visible,
    required this.step,
    required this.remaining,
    required this.lead,
    required this.prepareChapter,
  });

  final DocumentWindow visible;
  final double step;
  final double remaining;
  final double lead;
  final int prepareChapter;

  // 保留下一次輸入和交付的時間。慢捲時若連一半的領先量都補不回來，
  // 也要趁還有距離時補，才有時間排完上章的換行。
  bool get urgent =>
      remaining < lead && remaining <= math.max(step.abs() * 2, lead / 2);

  int _rank(_PumpWork work) {
    if (!visible.isCurrent) return work.priority;
    if (work.priority == LayoutTaskPriority.anchor.index) return 0;
    if (work is _LayoutWork) {
      final key = work.task.key;
      if (!visible.isNotEmpty || visible.contains(key)) return 1;
      if (step > 0 ? key > visible.last : key < visible.first) return 2;
    } else if (work.chapter == prepareChapter) {
      return 3;
    }
    return 4 + work.priority;
  }
}

/// I4: this is the only contract allowed to build and lay out [ui.Paragraph].
final class LayoutPump {
  /// 測試用：這個程式累計排了幾段。
  @visibleForTesting
  static int debugLayoutCount = 0;

  static const double _minBlockHeight = 1e-6;
  static const ReaderParagraphLayout _paragraphLayout = ReaderParagraphLayout();
  static const VisualLineLayoutEngine _lineLayoutEngine =
      VisualLineLayoutEngine(paragraphLayout: _paragraphLayout);

  LayoutPump({
    required this._paragraphCache,
    required this._measurementStore,
    required this._namespace,
    BudgetGovernor? governor,
    LayoutCostModel? costModel,
  }) : _governor = governor ?? BudgetGovernor(),
       _costModel = costModel ?? LayoutCostModel() {
    planningBlockChars = _costModel.maxCharsFor(_governor.ballisticSliceBudget);
  }

  final ParagraphCache _paragraphCache;
  final MeasurementStore _measurementStore;
  final MeasurementNamespace _namespace;
  final BudgetGovernor _governor;
  final LayoutCostModel _costModel;
  final Queue<_PumpWork> _queue = Queue<_PumpWork>();
  _PumpWork? _running;
  final StreamController<BlockReady> _completed =
      StreamController<BlockReady>.broadcast(sync: true);
  PumpState _state = PumpState.idle;
  ScrollDemand? scrollDemand;
  ({int first, int last})? _demand;
  int? _scheduledFrame;
  final _frameWork = _WorkClock();
  int _sliceEndMicros = 0;
  int _discardedWorkCount = 0;
  bool _draining = false;
  bool _disposed = false;

  int get queueDepth => _queue.length;
  int get discardedWorkCount => _discardedWorkCount;
  int get frameWorkMicros => _frameWork.elapsedMicros;

  /// 換行切點會決定段落編號與高度，一律用開書時的分批大小。之後量到
  /// 的成本只決定本幀能排幾塊，不能讓捲進一章和直接開那一章排得不同。
  late final int planningBlockChars;

  Stream<BlockReady> get completed => _completed.stream;

  /// Demand belongs to this pump instance. Queued probes and drawable layout
  /// are revoked together, even when navigation does not change layout epoch.
  void setDemandRange(int first, int last) {
    if (_demand == (first: first, last: last)) return;
    _demand = (first: first, last: last);
    _removeWhere((work) => !_wantsChapter(work.chapter));
  }

  bool _wantsChapter(int chapter) {
    final demand = _demand;
    return demand == null ||
        (chapter >= demand.first && chapter <= demand.last);
  }

  void _removeWhere(bool Function(_PumpWork) remove) {
    final removed = _queue.where(remove).toList(growable: false);
    _queue.removeWhere(remove);
    for (final work in removed) {
      _discardedWorkCount += 1;
      work.cancel();
    }
    if (_queue.isEmpty && _scheduledFrame != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(_scheduledFrame!);
      _scheduledFrame = null;
    }
  }

  void invalidateChapter(int chapterIndex) =>
      _removeWhere((work) => work.chapter == chapterIndex);

  /// A new navigation transaction replaces speculative drawable requests.
  /// Valid chapter preparation can be reused; no screen-side pending ledger
  /// needs a discard callback to roll it back.
  void clearPendingLayouts() => _removeWhere((work) => work is _LayoutWork);

  /// 已經畫得出來、只是要換字色的段落先不排。定位命令要的照排。
  void clearRecolors() => _removeWhere(
    (work) =>
        work is _LayoutWork &&
        work.priority != LayoutTaskPriority.anchor.index &&
        _paragraphCache.contains(work.task.block.key, _namespace.epoch),
  );

  /// 快捲離開的視窗不再排段落。定位命令有獨立的持有者與生命週期。
  void retainViewportLayouts(bool Function(BlockKey key) retained) {
    bool obsolete(_PumpWork work) =>
        work is _LayoutWork &&
        work.priority != LayoutTaskPriority.anchor.index &&
        !retained(work.task.key);
    if (_queue.any(obsolete)) _removeWhere(obsolete);
  }

  Future<ChapterBlocks?> planChapterVisualLines(
    ChapterBlocks source, {
    required int maxBlockChars,
    required BlockTextStyle bodyStyle,
    required BlockTextStyle titleStyle,
    required double contentWidth,
    required double? cellWidth,
    required int textIndent,
    LayoutTaskPriority priority = LayoutTaskPriority.visible,
    void Function(ChapterBlocks chapter)? onProgress,
  }) {
    if (_disposed || !_wantsChapter(source.chapterIndex)) {
      return Future<ChapterBlocks?>.value();
    }
    for (final work in _queue.whereType<_ChapterWork>()) {
      if (work.chapter == source.chapterIndex &&
          (identical(work.source, source) ||
              work.source.layoutIdentity == source.layoutIdentity)) {
        // Priority belongs to current demand, not to the moment this reusable
        // chapter plan happened to enter the queue.
        work.promote(priority.index);
        return work.result.future;
      }
    }
    invalidateChapter(source.chapterIndex);
    late final _ChapterWork work;
    final probe = ParagraphProbe(
      shouldYield: () {
        _chargeMeasured(work);
        return frameWorkMicros >= _sliceEndMicros;
      },
    );
    work = _ChapterWork(
      source,
      priority.index,
      probe,
      onProgress,
      _alignmentSteps(
        source,
        probe: probe,
        maxBlockChars: math.max(1, maxBlockChars),
        bodyStyle: bodyStyle,
        titleStyle: titleStyle,
        contentWidth: contentWidth,
        cellWidth: cellWidth,
        textIndent: textIndent,
      ).iterator,
    );
    _queue.add(work);
    _scheduleFrame();
    return work.result.future;
  }

  /// Promote already queued chapter planning when speculative work becomes
  /// current viewport demand. Promotion reuses progress; it never cancels or
  /// duplicates the existing chapter plan.
  void promoteChapterVisualLines(int chapter, LayoutTaskPriority priority) {
    for (final work in _chapterWorks(chapter)) {
      work.promote(priority.index);
    }
  }

  /// 定位要的那一段已經排好：章尾讓出優先，先排畫面與預備範圍的段落。
  /// 視窗還要更後面的換行時會再提高（[promoteChapterVisualLines]）。
  void relaxChapterVisualLines(int chapter) {
    for (final work in _chapterWorks(chapter)) {
      work.relax();
    }
  }

  /// 排著的和正在跑的都算：跑的途中排好一塊就會回頭改需求。
  Iterable<_ChapterWork> _chapterWorks(int chapter) => [
    ..._queue,
    ?_running,
  ].whereType<_ChapterWork>().where((work) => work.chapter == chapter);

  void submit(LayoutTask task) {
    if (_disposed ||
        !_wantsChapter(task.block.chapterIndex) ||
        task.epoch != _namespace.epoch ||
        task.fingerprint != _namespace.fingerprint) {
      return;
    }
    for (final work in _queue.whereType<_LayoutWork>()) {
      if (work.task.block.key == task.block.key) {
        work.update(task);
        return;
      }
    }
    _queue.add(_LayoutWork(task));
    _scheduleFrame();
  }

  void onScrollStateChanged(PumpState state) {
    _state = state;
    // A gesture changes scheduling priority/budget, not content identity.
    _scheduleFrame();
  }

  void _scheduleFrame() {
    if (_disposed || _queue.isEmpty || _scheduledFrame != null) return;
    _scheduledFrame = SchedulerBinding.instance.scheduleFrameCallback((_) {
      _scheduledFrame = null;
      if (_disposed) return;
      _frameWork.reset();
      _drain();
      _scheduleFrame();
    });
  }

  /// Manual consumers share exactly the same frame credit as scheduled work.
  /// Awaiting this Future cannot mint another budget in the microtask queue.
  Future<int> pumpPending() async {
    final completed = _drain();
    _scheduleFrame();
    return completed;
  }

  int _drain() {
    if (_disposed || _draining) return 0;
    final start = frameWorkMicros;
    final budget = _governor.frameBudgetMicros(
      _state,
      urgent: scrollDemand?.urgent ?? false,
    );
    if (_queue.isEmpty || start >= budget) return 0;
    _draining = true;
    _frameWork.start();
    var completed = 0;
    try {
      final slice = _governor.ballisticSliceBudget.inMicroseconds;
      // 第一筆必須往前。可中斷的章節工作沿用本幀時鐘，量字與斷行
      // 都能在安全邊界交還，不會因為換了步驟就重新拿到一整份時間。
      var spent = start;
      while (!_disposed && _queue.isNotEmpty && spent < budget) {
        final demand = scrollDemand;
        int rank(_PumpWork work) => demand?._rank(work) ?? work.priority;
        var work = _queue.reduce((a, b) => rank(a) <= rank(b) ? a : b);
        if (spent > 0 &&
            work is _LayoutWork &&
            spent + _costModel.predict(work.task).inMicroseconds > budget) {
          // 原生段落不能拆分。剩餘預算改交給同方向、能中斷的換行計畫，
          // 下一幀仍從最近的段落開始。
          if (demand == null) break;
          final plan = _queue
              .whereType<_ChapterWork>()
              .where((candidate) => candidate.chapter == demand.prepareChapter)
              .firstOrNull;
          if (plan == null) break;
          work = plan;
        }
        _sliceEndMicros = math.min(budget, spent + slice);
        _queue.remove(work);
        _running = work;
        bool done;
        try {
          done = work.step(this);
        } catch (error, stack) {
          work.fail(error, stack);
          rethrow;
        }
        if (work is _ChapterWork) _chargeMeasured(work);
        if (done) {
          completed += 1;
        } else if (!_disposed && _wantsChapter(work.chapter)) {
          _queue.add(work);
        } else {
          work.cancel();
        }
        spent = frameWorkMicros;
      }
    } finally {
      _running = null;
      _frameWork.stop();
      final binding = SchedulerBinding.instance;
      if (binding.schedulerPhase == SchedulerPhase.transientCallbacks ||
          binding.schedulerPhase == SchedulerPhase.midFrameMicrotasks ||
          binding.schedulerPhase == SchedulerPhase.persistentCallbacks) {
        // 引擎在 beginFrame 返回後才更新幀號。先結束計時，畫面送出後再配對。
        final elapsed = frameWorkMicros - start;
        binding.addPostFrameCallback((_) {
          _governor.recordPumpWork(
            binding.platformDispatcher.frameData.frameNumber,
            elapsed,
          );
        });
      }
      _draining = false;
    }
    return completed;
  }

  /// 固定成本只在離線重播啟用：把上次記帳後新量的字素算進本幀。
  void _chargeMeasured(_ChapterWork work) {
    final measured = work.probe.measured;
    _frameWork.charge(measured - work.charged);
    work.charged = measured;
  }

  void _layoutTask(LayoutTask task) {
    debugLayoutCount += 1;
    final started = _frameWork.lap();
    final paragraph = _buildParagraphFor(task);
    final groupBlocks = task.groupBlocks;
    if (task.readerOwnedLinePlan) {
      if (groupBlocks.length != 1) {
        paragraph.dispose();
        throw StateError(
          'Reader-owned visual-line transactions must be self-contained.',
        );
      }
      final expectedLines =
          groupBlocks.single.visualLineBreakOffsets.length + 1;
      if (paragraph.numberOfLines != expectedLines) {
        final nativeLineCount = paragraph.numberOfLines;
        paragraph.dispose();
        throw StateError(
          'Drawable Paragraph introduced an unowned soft wrap: '
          'planned=$expectedLines native=$nativeLineCount.',
        );
      }
    }
    final splitYs = _groupSplitYs(task, paragraph);
    final metricsList = _metricsFromSplitYs(task, paragraph, splitYs);
    final keys = <BlockKey>[for (final block in groupBlocks) block.key];
    _paragraphCache.putGroup(
      keys,
      splitYs.sublist(0, groupBlocks.length),
      task.epoch,
      paragraph,
      bakedColor: task.textColor,
      emojiBoxes: (paragraph) => _emojiBoxes(task, paragraph),
    );
    for (var i = 0; i < keys.length; i += 1) {
      metricsList[i] = _measurementStore.put(
        _namespace,
        keys[i],
        metricsList[i],
      );
    }
    _frameWork.charge(task.layoutText.length);
    _costModel.record(
      charCount: task.layoutText.length,
      elapsed: started.elapsed,
    );
    for (var i = 0; i < keys.length; i += 1) {
      _completed.add(
        BlockReady(key: keys[i], epoch: task.epoch, metrics: metricsList[i]),
      );
    }
  }

  /// 插圖塊（ADR 0050）：不排字，高 [height]，留一個空段落佔住段落快取的
  /// 位置，畫的時候畫圖（[RenderCachedBlock]）；解不開的圖 [paint] 是 null，
  /// 什麼都不畫。
  void completeIllustration({
    required ChapterBlock block,
    required LayoutEpoch epoch,
    required IllustrationPaint? paint,
    required double height,
  }) {
    if (_disposed ||
        epoch != _namespace.epoch ||
        !_wantsChapter(block.chapterIndex)) {
      return;
    }
    final paragraph =
        (ui.ParagraphBuilder(ui.ParagraphStyle())..addText('')).build()
          ..layout(ui.ParagraphConstraints(width: paint?.box.rect.right ?? 1));
    _paragraphCache.putGroup(
      [block.key],
      const [0.0],
      epoch,
      paragraph,
      bakedColor: null,
      illustration: paint,
    );
    final metrics = _measurementStore.put(
      _namespace,
      block.key,
      BlockMetrics(height: height, lineCount: 0),
    );
    _completed.add(BlockReady(key: block.key, epoch: epoch, metrics: metrics));
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    _removeWhere((_) => true);
    unawaited(_completed.close());
  }

  Iterable<ChapterBlock?> _alignmentSteps(
    ChapterBlocks source, {
    required ParagraphProbe probe,
    required int maxBlockChars,
    required BlockTextStyle bodyStyle,
    required BlockTextStyle titleStyle,
    required double contentWidth,
    required double? cellWidth,
    required int textIndent,
  }) sync* {
    var blockIndex = 0;

    for (final semanticGroup in source.paragraphGroups()) {
      final head = semanticGroup.first;
      final text = semanticGroup.map((block) => block.text).join();
      final groupStart = semanticGroup.first.charRange.start;
      final textStyle = head.isTitle ? titleStyle : bodyStyle;

      if (text.isEmpty) {
        yield ChapterBlock(
          key: BlockKey(
            chapterIndex: source.chapterIndex,
            blockIndex: blockIndex++,
          ),
          text: text,
          charRange: ChapterTextRange(groupStart, groupStart),
          sourceParagraphIndex: head.sourceParagraphIndex,
          isTitle: head.isTitle,
          isContinuation: head.isContinuation,
          layoutBreakBefore: head.layoutBreakBefore,
          illustration: head.illustration,
        );
        continue;
      }

      var cursor = 0;
      while (cursor < text.length) {
        final windowStart = cursor;
        for (final plan in _lineLayoutEngine.planBlockSteps(
          probe: probe,
          text: text,
          start: cursor,
          maxBlockChars: maxBlockChars,
          textStyle: textStyle,
          contentWidth: contentWidth,
          cellWidth: cellWidth,
          indentChars: head.isTitle || head.isContinuation || cursor > 0
              ? 0
              : textIndent,
        )) {
          if (plan == null) {
            yield null;
            continue;
          }
          if (plan.end <= cursor || plan.end > text.length) {
            throw StateError('Invalid visual-line boundary.');
          }

          final planned = ChapterBlock(
            key: BlockKey(
              chapterIndex: source.chapterIndex,
              blockIndex: blockIndex,
            ),
            text: text.substring(cursor, plan.end),
            charRange: ChapterTextRange(
              groupStart + cursor,
              groupStart + plan.end,
            ),
            sourceParagraphIndex: head.sourceParagraphIndex,
            isTitle: head.isTitle,
            isContinuation: head.isContinuation || cursor > 0,
            layoutBreakBefore: head.layoutBreakBefore || cursor > 0,
            visualLineBreakOffsets: plan.visualLineBreakOffsets,
            visualLineSpacers: plan.spacers,
          );
          for (final part in planned.drawableParts) {
            yield part;
            blockIndex++;
          }
          cursor = plan.end;
        }
        if (cursor == windowStart) {
          throw StateError('Visual-line planning did not advance.');
        }
      }
    }
  }

  double _visibleParagraphBottom(LayoutTask task, ui.Paragraph paragraph) {
    if (task.trailingLayoutLookahead.isEmpty) return paragraph.height;
    final indentLength = _indentFor(task).length;
    final semanticEnd = indentLength + task.combinedText.length;
    final lookaheadLineNumber = paragraph.getLineNumberAt(semanticEnd);
    final lookaheadLine = lookaheadLineNumber == null
        ? null
        : paragraph.getLineMetricsAt(lookaheadLineNumber);
    final lookaheadLineTop = lookaheadLine == null
        ? null
        : lookaheadLine.baseline - lookaheadLine.ascent;
    assert(
      lookaheadLineTop != null && lookaheadLineTop > 0,
      'A visual-segment lookahead must begin on the following visual line.',
    );
    return lookaheadLineTop != null && lookaheadLineTop > 0
        ? lookaheadLineTop
        : paragraph.height;
  }

  List<double> _groupSplitYs(LayoutTask task, ui.Paragraph paragraph) {
    final blocks = task.groupBlocks;
    final ys = <double>[0.0];
    final indentLength = _indentFor(task).length;
    final semanticTextLength = indentLength + task.combinedText.length;
    if (blocks.length > 1) {
      final groupStart = blocks.first.charRange.start;
      for (var i = 1; i < blocks.length; i += 1) {
        final localOffset =
            indentLength + (blocks[i].charRange.start - groupStart);
        final top =
            _lineTopForOffset(paragraph, localOffset, semanticTextLength) ??
            ys.last;
        ys.add(math.max(ys.last, top));
      }
    }
    final visibleBottom = _visibleParagraphBottom(task, paragraph);
    ys.add(math.max(ys.last, visibleBottom));
    return ys;
  }

  List<BlockMetrics> _metricsFromSplitYs(
    LayoutTask task,
    ui.Paragraph paragraph,
    List<double> splitYs,
  ) {
    final blocks = task.groupBlocks;
    List<double>? lineTops;
    final needsExplicitLineCount =
        blocks.length > 1 || task.trailingLayoutLookahead.isNotEmpty;
    final result = <BlockMetrics>[];
    for (var i = 0; i < blocks.length; i += 1) {
      final top = splitYs[i];
      final bottom = splitYs[i + 1];
      final isLast = i == blocks.length - 1;
      final ownHeight = math.max(0.0, bottom - top);
      final height = isLast ? ownHeight + task.trailingSpacing : ownHeight;
      final int lineCount;
      if (!needsExplicitLineCount) {
        lineCount = paragraph.numberOfLines;
      } else {
        lineTops ??= [
          for (final line in paragraph.computeLineMetrics())
            line.baseline - line.ascent,
        ];
        lineCount = lineTops
            .where((t) => t >= top - 0.01 && t < bottom - 0.01)
            .length;
      }
      result.add(
        BlockMetrics(
          height: height <= 0 ? _minBlockHeight : height,
          lineCount: lineCount,
        ),
      );
    }
    return result;
  }

  double? _lineTopForOffset(
    ui.Paragraph paragraph,
    int offset,
    int textLength,
  ) {
    if (textLength <= 0) return 0.0;
    final safeOffset = offset.clamp(0, textLength).toInt();
    final start = safeOffset >= textLength ? textLength - 1 : safeOffset;
    final boxes = TextGeometry.glyphBoxesAt(paragraph, start);
    if (boxes.isEmpty) return null;
    return boxes.first.top;
  }

  ui.Paragraph _buildParagraphFor(LayoutTask task) {
    if (task.readerOwnedLinePlan) {
      final textMap = ParagraphTextMap.forBlocks(
        task.groupBlocks,
        indentLength: _indentFor(task).length,
      );
      return _paragraphLayout.build(
        sourceText: task.combinedText,
        textMap: textMap,
        textStyle: task.textStyle,
        contentWidth: task.contentWidth,
        cellWidth: task.cellWidth,
        textColor: task.textColor,
      );
    }

    final paragraphStyle = ui.ParagraphStyle(
      textDirection: ui.TextDirection.ltr,
      textAlign: task.textStyle.center
          ? ui.TextAlign.center
          : ui.TextAlign.start,
      fontSize: task.textStyle.fontSize,
      height: task.textStyle.lineHeight,
    );
    final indentLength = _indentFor(task).length;
    final body = task.layoutText;
    final builder = ui.ParagraphBuilder(paragraphStyle)
      ..pushStyle(_paragraphLayout.textStyle(task.textStyle, task.textColor));
    final indentCellWidth = task.cellWidth ?? task.textStyle.fontSize;
    for (var i = 0; i < indentLength; i += 1) {
      builder.addPlaceholder(
        indentCellWidth,
        task.textStyle.fontSize,
        ui.PlaceholderAlignment.bottom,
      );
    }
    _paragraphLayout.addFontRuns(builder, body, task.textStyle, task.textColor);
    return builder.build()
      ..layout(ui.ParagraphConstraints(width: task.contentWidth));
  }

  static List<ui.Rect> _emojiBoxes(LayoutTask task, ui.Paragraph paragraph) {
    final runs = emojiRuns(task.combinedText);
    if (runs.isEmpty) return const [];
    final textMap = ParagraphTextMap.forBlocks(
      task.groupBlocks,
      indentLength: _indentFor(task).length,
    );
    return [
      for (final run in runs)
        if (textMap.paragraphRangeForSourceRange(run.start, run.end) case (
          :final start,
          :final end,
        ))
          for (final box in paragraph.getBoxesForRange(
            start,
            end,
            boxHeightStyle: ui.BoxHeightStyle.max,
          ))
            box.toRect(),
    ];
  }

  static String _indentFor(LayoutTask task) {
    return task.indentChars <= 0 ? '' : '　' * task.indentChars.clamp(0, 8);
  }
}

sealed class _PumpWork {
  int get chapter;
  int get priority;
  bool step(LayoutPump pump);
  void cancel() {}
  void fail(Object error, StackTrace stack) {}
}

final class _LayoutWork extends _PumpWork {
  _LayoutWork(this.task) : _priority = task.priority.index;
  LayoutTask task;
  int _priority;

  void update(LayoutTask next) {
    // 視窗與定位共用一份工作。換色可換掉內容，不能抹掉定位的要求。
    task = next;
    _priority = math.min(_priority, next.priority.index);
  }

  @override
  int get chapter => task.block.chapterIndex;
  @override
  int get priority => _priority;
  @override
  bool step(LayoutPump pump) {
    pump._layoutTask(task);
    return true;
  }
}

final class _ChapterWork extends _PumpWork {
  _ChapterWork(
    this.source,
    int priority,
    this.probe,
    this.onProgress,
    this.steps,
  ) : builder = ChapterBlockBuilder(source),
      _priority = priority;

  @override
  int get chapter => source.chapterIndex;
  final ChapterBlocks source;
  final ChapterBlockBuilder builder;
  int _priority;
  @override
  int get priority => _priority;
  final ParagraphProbe probe;
  int charged = 0;
  final void Function(ChapterBlocks chapter)? onProgress;
  final Iterator<ChapterBlock?> steps;
  final Completer<ChapterBlocks?> result = Completer<ChapterBlocks?>();

  void promote(int priority) {
    if (priority < _priority) _priority = priority;
  }

  void relax() => _priority = LayoutTaskPriority.prefetch.index;

  @override
  bool step(LayoutPump pump) {
    if (!steps.moveNext()) {
      result.complete(builder.finish());
      return true;
    }
    final value = steps.current;
    if (value != null) {
      builder.add(value);
      onProgress?.call(builder.chapter);
    }
    return false;
  }

  @override
  void cancel() {
    // sync* 留在 yield 時不會自行執行 finally。
    probe.dispose();
    if (!result.isCompleted) result.complete();
  }

  @override
  void fail(Object error, StackTrace stack) {
    if (!result.isCompleted) result.completeError(error, stack);
  }
}

/// 排版工作的計時。正式包量真實時間；離線重播用
/// `--dart-define=READER_FIXED_LAYOUT_COST=<微秒>` 改成每量一個字素、每排一個
/// 字各算固定微秒，同一版本在快慢不同的電腦上排出相同的幀。單項測試直接
/// 設這個值。
@visibleForTesting
int debugFixedLayoutCost = const int.fromEnvironment(
  'READER_FIXED_LAYOUT_COST',
);

final class _WorkClock {
  final _watch = Stopwatch();
  int _charged = 0;

  int get elapsedMicros =>
      debugFixedLayoutCost > 0 ? _charged : _watch.elapsedMicroseconds;

  void start() => _watch.start();
  void stop() => _watch.stop();
  void reset() {
    _watch.reset();
    _charged = 0;
  }

  void charge(int chars) {
    if (debugFixedLayoutCost > 0) _charged += chars * debugFixedLayoutCost;
  }

  /// 單筆工作的耗時，給成本估算用。
  _WorkLap lap() => _WorkLap(this);
}

final class _WorkLap {
  _WorkLap(this._clock)
    : _start = _clock._charged,
      _watch = debugFixedLayoutCost > 0 ? null : (Stopwatch()..start());

  final _WorkClock _clock;
  final int _start;
  final Stopwatch? _watch;

  Duration get elapsed =>
      _watch?.elapsed ?? Duration(microseconds: _clock._charged - _start);
}
