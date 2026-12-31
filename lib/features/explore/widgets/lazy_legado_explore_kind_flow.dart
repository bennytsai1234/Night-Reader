import 'dart:collection';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart'
    show RenderAbstractViewport, SliverMultiBoxAdaptorParentData;
import 'package:night_reader/core/models/source/explore_kind.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';

import 'legado_explore_kind_flow.dart';

typedef _KindLayoutSignature = ({
  double width,
  double rowGap,
  TextScaler textScaler,
  TextStyle inheritedStyle,
  Locale? locale,
  TextDirection direction,
  bool boldText,
  double? lineHeightScale,
  double? letterSpacing,
  double? wordSpacing,
});

/// 各書源分類的排版：每一列放哪幾個分類、最小寬度與高度。以書源網址存，
/// 再展開同一個書源時分類（同一份清單）與排版條件（寬度、字級等）都沒變就
/// 直接用，不再量字、分列；分類重新整理、書源的發現網址改了（換一份清單）
/// 或排版條件變了就重排。
class ExploreKindLayouts {
  ExploreKindLayouts({this.capacity = 32});

  /// 最多記幾個書源，最久沒展開的先丟。
  final int capacity;
  final LinkedHashMap<String, _KindLayout> _entries =
      LinkedHashMap<String, _KindLayout>();

  _KindLayout _take(
    String key,
    List<ExploreKind> kinds,
    _KindLayoutSignature signature,
  ) {
    final saved = _entries.remove(key);
    final layout =
        saved != null &&
            identical(saved.kinds, kinds) &&
            saved.signature == signature
        ? saved
        : _KindLayout(kinds, signature);
    _entries[key] = layout;
    if (_entries.length > capacity) _entries.remove(_entries.keys.first);
    return layout;
  }
}

/// 一份分類在一種排版條件下排好的列；只排到看得到的地方，往下捲再接著排。
class _KindLayout {
  _KindLayout(this.kinds, this.signature);

  final List<ExploreKind> kinds;
  final _KindLayoutSignature signature;
  final List<_KindRow> rows = [];
  final Map<int, _KindMeasure> measures = {};
  int nextKind = 0;
}

/// 依照頁面可見範圍逐列建立分類，畫面外的列只保留輕量排版資料。
///
/// 展開時（[revealProgress] 還沒到 1）展開完會露出的那一屏在進度還是 0 時
/// 就排好、建好、量好高度，才呼叫 [onReady] 開始播；播的過程不再建列。
class LazyLegadoExploreKindFlow extends StatefulWidget {
  const LazyLegadoExploreKindFlow({
    super.key,
    required this.kinds,
    required this.scrollController,
    this.revealProgress,
    this.onReady,
    this.layouts,
    this.layoutKey,
    required this.tint,
    required this.errorColor,
    required this.measureLabelWidth,
    required this.onOpen,
    required this.onError,
  });

  final List<ExploreKind> kinds;
  final ScrollController scrollController;
  final Animation<double>? revealProgress;

  /// 展開的第一屏建好、量好高度時呼叫一次（每個 [revealProgress] 一次）。
  final VoidCallback? onReady;

  /// 排好的列存在這裡，以 [layoutKey] 為鍵；沒給時只留在這個元件裡。
  final ExploreKindLayouts? layouts;
  final String? layoutKey;
  final Color tint;
  final Color errorColor;
  final double Function(String label) measureLabelWidth;
  final ValueChanged<ExploreKind> onOpen;
  final ValueChanged<ExploreKind> onError;

  /// 每一列往上多接的點擊範圍；第一列的這一截在整區外面，由放它的地方用
  /// [HitSlop] 接，最後一列往下的是 [bottomSlop]。
  static const double topSlop = 4;

  /// 最後一列往下多接的點擊範圍，連同 [topSlop] 補到 44。
  static const double bottomSlop =
      AppGlass.buttonSize - GlassCapsule.height - topSlop;

  @override
  State<LazyLegadoExploreKindFlow> createState() =>
      _LazyLegadoExploreKindFlowState();
}

class _KindRow {
  _KindRow(this.start, this.end, this.minimumWidths);

  final int start;
  final int end;
  final List<double?> minimumWidths;
  double height = GlassCapsule.height;
}

class _KindMeasure {
  const _KindMeasure({this.naturalWidth, this.minimumWidth});

  final double? naturalWidth;
  final double? minimumWidth;
}

class _LazyLegadoExploreKindFlowState extends State<LazyLegadoExploreKindFlow> {
  static const double _horizontalSpacing = 8;

  /// 列與列之間。膠囊 34 高，隔 10 每一列才各有 44 的點擊範圍；螢幕夠寬時
  /// 分類排得開，照原本的 8（中間的列 42）。
  static double _rowGapOf(BuildContext context) =>
      MediaQuery.sizeOf(context).width < _narrowScreen ? 10 : 8;
  static const double _narrowScreen = 360;

  static const double _geometryCacheExtent = GlassCapsule.height * 3;
  static const double _widgetCacheExtent = GlassCapsule.height;
  static const int _maximumRowsPerFrame = 2;

  final GlobalKey _flowKey = GlobalKey();
  _KindLayout? _layout;
  final Map<int, Widget> _rowWidgets = {};
  final Map<int, GlobalKey> _rowKeys = {};
  int _windowStart = 0;
  int _windowEnd = 0;
  _KindLayoutSignature? _signature;
  Animation<double>? _listenedRevealProgress;
  double? _frozenRevealExtent;
  bool _checkScheduled = false;
  bool _heightCheckScheduled = false;
  bool _readySent = false;

  List<_KindRow> get _rows => _layout?.rows ?? const [];
  int get _nextKind => _layout?.nextKind ?? 0;

  @override
  void initState() {
    super.initState();
    widget.scrollController.addListener(_onScroll);
    _listenToRevealProgress(widget.revealProgress);
  }

  @override
  void didUpdateWidget(LazyLegadoExploreKindFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.scrollController, widget.scrollController)) {
      oldWidget.scrollController.removeListener(_onScroll);
      widget.scrollController.addListener(_onScroll);
    }
    if (!identical(oldWidget.revealProgress, widget.revealProgress)) {
      _listenToRevealProgress(widget.revealProgress);
      _frozenRevealExtent = null;
      _readySent = false;
    }
    if (!identical(oldWidget.kinds, widget.kinds)) {
      _resetRows();
    } else if (oldWidget.tint != widget.tint ||
        oldWidget.errorColor != widget.errorColor) {
      _rowWidgets.clear();
    }
  }

  @override
  void dispose() {
    widget.scrollController.removeListener(_onScroll);
    _listenedRevealProgress?.removeListener(_onRevealProgressChanged);
    super.dispose();
  }

  void _listenToRevealProgress(Animation<double>? progress) {
    _listenedRevealProgress?.removeListener(_onRevealProgressChanged);
    _listenedRevealProgress = progress;
    _listenedRevealProgress?.addListener(_onRevealProgressChanged);
  }

  void _resetRows() {
    _layout = null;
    _rowWidgets.clear();
    _rowKeys.clear();
    _windowStart = 0;
    _windowEnd = 0;
    _signature = null;
    _frozenRevealExtent = null;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth.isFinite
            ? constraints.maxWidth
            : constraints.minWidth.isFinite && constraints.minWidth > 0
            ? constraints.minWidth
            : 320.0;
        final signature = _layoutSignature(context, width);
        if (_signature != signature || _layout == null) {
          _resetRows();
          _signature = signature;
          final key = widget.layoutKey;
          _layout =
              widget.layouts?._take(key ?? '', widget.kinds, signature) ??
              _KindLayout(widget.kinds, signature);
        }

        if (_rows.isEmpty && widget.kinds.isNotEmpty) _appendRows(width, 1);

        final viewportRange = _visibleRange(context);
        _ensureGeometryForViewport(context, width, viewportRange);
        final extentHeight = _extentHeightForReveal;
        final flow = _flowKey.currentContext?.findRenderObject();
        // 位置還沒排好，先照一整屏建；排好後再照真的看得到的範圍補。
        if (flow != null && !_placedInList(flow)) _scheduleMoreRowsCheck();
        _updateWindow(_widgetRange(viewportRange, extentHeight));
        _scheduleRowsHeightCheck();

        final beforeHeight =
            _heightThrough(_windowStart) +
            (_windowStart == 0 || _windowStart == _rows.length ? 0 : _rowGap);
        final afterHeight = math
            .max(0, extentHeight - _heightThrough(_windowEnd))
            .toDouble();
        final textScaler = MediaQuery.textScalerOf(context);
        final shortHanRise =
            (textScaler.scale(AppTextStyles.uiSm.fontSize!) / 16).clamp(
              0.0,
              GlassCapsule.verticalPadding,
            );
        final children = <Widget>[
          if (beforeHeight > 0) SizedBox(height: beforeHeight),
          for (
            var rowIndex = _windowStart;
            rowIndex < _windowEnd;
            rowIndex++
          ) ...[
            if (rowIndex > _windowStart) SizedBox(height: _rowGap),
            _rowWidget(context, rowIndex, shortHanRise),
          ],
          if (afterHeight > 0) SizedBox(height: afterHeight),
        ];

        return SizedBox(
          width: width,
          child: ConstrainedBox(
            key: _flowKey,
            constraints: BoxConstraints(minHeight: extentHeight),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: children,
            ),
          ),
        );
      },
    );
  }

  double get _rowGap => _signature!.rowGap;

  _KindLayoutSignature _layoutSignature(BuildContext context, double width) => (
    width: width,
    rowGap: _rowGapOf(context),
    textScaler: MediaQuery.textScalerOf(context),
    inheritedStyle: DefaultTextStyle.of(context).style,
    locale: Localizations.maybeLocaleOf(context),
    direction: Directionality.of(context),
    boldText: MediaQuery.boldTextOf(context),
    lineHeightScale: MediaQuery.maybeLineHeightScaleFactorOverrideOf(context),
    letterSpacing: MediaQuery.maybeLetterSpacingOverrideOf(context),
    wordSpacing: MediaQuery.maybeWordSpacingOverrideOf(context),
  );

  Widget _rowWidget(BuildContext context, int rowIndex, double shortHanRise) {
    return _rowWidgets.putIfAbsent(rowIndex, () {
      final row = _rows[rowIndex];
      final rowKinds = widget.kinds.sublist(row.start, row.end);
      // 列與列之間靠下的 [topSlop] 歸下面那一列，其餘歸上面那一列，兩列各管
      // 各的。最上、最下一列超出整區的那一截由外面接。
      return HitSlop(
        inflate: EdgeInsets.only(
          top: LazyLegadoExploreKindFlow.topSlop,
          bottom: _rowGap - LazyLegadoExploreKindFlow.topSlop,
        ),
        child: Semantics(
          key: _rowKeys.putIfAbsent(rowIndex, GlobalKey.new),
          container: true,
          explicitChildNodes: true,
          child: LegadoExploreKindFlow(
            styles: rowKinds.map((kind) => kind.effectiveStyle).toList(),
            minimumWidths: row.minimumWidths,
            horizontalSpacing: _horizontalSpacing,
            verticalSpacing: _rowGap,
            children: [
              for (final kind in rowKinds)
                _buildKind(context, kind, shortHanRise),
            ],
          ),
        ),
      );
    });
  }

  Widget _buildKind(BuildContext context, ExploreKind kind, double rise) {
    final isError = kind.title.startsWith('ERROR:');
    final hasUrl = kind.url != null && kind.url!.isNotEmpty;
    return GlassCapsule(
      label: isError ? '分類載入失敗' : kind.title,
      translate: isError,
      maxLines: kind.title.characters.length == 2 ? 1 : 2,
      contentRise: _twoHanCharacters.hasMatch(kind.title) ? rise : 0,
      blur: false,
      tint: widget.tint,
      foregroundColor: isError ? widget.errorColor : null,
      onTap: isError
          ? () => widget.onError(kind)
          : hasUrl
          ? () => widget.onOpen(kind)
          : null,
    );
  }

  static final _twoHanCharacters = RegExp(
    r'^\p{Script=Han}{2}$',
    unicode: true,
  );

  _KindMeasure _measureKind(int index, double width) {
    return _layout!.measures.putIfAbsent(index, () {
      final kind = widget.kinds[index];
      final style = kind.effectiveStyle;
      final hasTwoCharacters = kind.title.characters.length == 2;
      final displayLabel = kind.title.startsWith('ERROR:')
          ? '分類載入失敗'
          : kind.title;
      // 百分比寬度不使用自然寬；兩個漢字仍需要精確的最小寬度，並和自然
      // 寬度共用同一次量測。
      final needsNaturalWidth =
          style.layoutFlexBasisPercent < 0 || hasTwoCharacters;
      if (!needsNaturalWidth) return const _KindMeasure();
      final naturalWidth = widget
          .measureLabelWidth(displayLabel)
          .clamp(0.0, width)
          .toDouble();
      return _KindMeasure(
        naturalWidth: naturalWidth,
        // 兩字標籤沿用原本收縮時的 1px 最小寬度餘量；自然寬度仍用精確值
        // 決定換列，不讓這個保護值改變分類列分法。
        minimumWidth: hasTwoCharacters
            ? (naturalWidth + 1).clamp(0.0, width).toDouble()
            : null,
      );
    });
  }

  void _appendRows(double width, int maxRows) {
    final layout = _layout!;
    for (
      var rowIndex = 0;
      rowIndex < maxRows && layout.nextKind < widget.kinds.length;
      rowIndex++
    ) {
      final start = layout.nextKind;
      final minimumWidths = <double?>[];
      var rowWidth = 0.0;
      var itemCount = 0;

      while (layout.nextKind < widget.kinds.length) {
        final kind = widget.kinds[layout.nextKind];
        final style = kind.effectiveStyle;
        final measured = _measureKind(layout.nextKind, width);
        final baseWidth = LegadoExploreKindFlowMetrics.baseWidth(
          style: style,
          maxWidth: width,
          horizontalSpacing: _horizontalSpacing,
          naturalWidth: measured.naturalWidth,
          minimumWidth: measured.minimumWidth,
        );
        final nextWidth =
            rowWidth + (itemCount == 0 ? 0 : _horizontalSpacing) + baseWidth;

        if (LegadoExploreKindFlowMetrics.wrapsBefore(
          rowIsEmpty: itemCount == 0,
          nextWidth: nextWidth,
          maxWidth: width,
          style: style,
        )) {
          break;
        }

        minimumWidths.add(measured.minimumWidth);
        rowWidth = nextWidth;
        itemCount++;
        layout.nextKind++;
      }

      layout.rows.add(_KindRow(start, layout.nextKind, minimumWidths));
    }
  }

  void _onScroll() {
    if (!mounted) return;
    final width = _signature?.width;
    if (width != null && _layout != null) {
      final viewportRange = _visibleRange(context);
      final extentHeight = _extentHeightForReveal;
      final widgetRange = _widgetRange(viewportRange, extentHeight);
      final needsGeometry =
          _nextKind < widget.kinds.length &&
          _knownHeight < _geometryTarget(viewportRange);
      if (_windowWouldChange(widgetRange) || needsGeometry) {
        setState(() {
          _ensureGeometryForViewport(context, width, viewportRange);
          _updateWindow(_widgetRange(viewportRange, _extentHeightForReveal));
        });
      }
    }
    _scheduleMoreRowsCheck();
  }

  void _onRevealProgressChanged() {
    if (!mounted) return;
    final progress = widget.revealProgress;
    if (progress != null && progress.value >= 1) {
      _frozenRevealExtent = null;
    }
    if (_layout == null) return;
    final viewportRange = _visibleRange(context);
    final widgetRange = _widgetRange(viewportRange, _extentHeightForReveal);
    if (_windowWouldChange(widgetRange)) {
      setState(() => _updateWindow(widgetRange));
    }
    _scheduleMoreRowsCheck();
  }

  /// 正在展開：進度還沒到 1。
  bool get _revealing {
    final progress = widget.revealProgress;
    return progress != null && progress.value < 1;
  }

  /// 展開完最多露出到哪裡（以分類區頂端為 0）：清單的一整個可見高度；手指
  /// 在展開中把清單往下拉得更遠時照拉到的地方。
  double _revealEnd(({double start, double end}) viewportRange) {
    final position = widget.scrollController.hasClients
        ? widget.scrollController.position
        : null;
    final viewportHeight =
        position != null &&
            position.hasViewportDimension &&
            position.viewportDimension > 0
        ? position.viewportDimension
        : MediaQuery.sizeOf(context).height;
    return math.max(viewportHeight, viewportRange.end);
  }

  double get _extentHeightForReveal {
    final calculated = math.max(_knownHeight, _estimatedHeight).toDouble();
    final progress = widget.revealProgress;
    if (progress == null || progress.value >= 1) return calculated;
    if (progress.value > 0) return _frozenRevealExtent ??= calculated;
    return _frozenRevealExtent ?? calculated;
  }

  /// 要建成元件的範圍。展開中是展開完會露出的那一整屏，進度還是 0 時就
  /// 全部建好，播的過程（含清單跟著捲到頁首）範圍不變、不再建列；播完後
  /// 照可見範圍前後各多留一點。
  ({double start, double end}) _widgetRange(
    ({double start, double end}) viewportRange,
    double extentHeight,
  ) {
    if (_revealing) {
      return (
        start: 0,
        end: math
            .min(extentHeight, _revealEnd(viewportRange) + _widgetCacheExtent)
            .toDouble(),
      );
    }
    return (
      start: math.max(0, viewportRange.start - _widgetCacheExtent).toDouble(),
      end: math
          .min(extentHeight, viewportRange.end + _widgetCacheExtent)
          .toDouble(),
    );
  }

  double _geometryTarget(({double start, double end}) viewportRange) {
    final visibleEnd = _revealing
        ? _revealEnd(viewportRange)
        : viewportRange.end;
    return math.max(0, visibleEnd + _geometryCacheExtent).toDouble();
  }

  /// 排好到 [_geometryTarget]。捲動中每幀最多排 [_maximumRowsPerFrame] 列；
  /// 展開前一次排完整屏，播的時候就不必再排。
  void _ensureGeometryForViewport(
    BuildContext context,
    double width,
    ({double start, double end}) viewportRange,
  ) {
    _ensureRowsThrough(
      width,
      _geometryTarget(viewportRange),
      maxRows: _revealing ? null : _maximumRowsPerFrame,
    );
  }

  ({double start, double end}) _visibleRange(BuildContext context) {
    if (!widget.scrollController.hasClients) {
      return (start: 0, end: MediaQuery.sizeOf(context).height);
    }
    final position = widget.scrollController.position;
    final flow = _flowKey.currentContext?.findRenderObject();
    final viewport = flow == null ? null : RenderAbstractViewport.maybeOf(flow);
    if (!position.hasContentDimensions ||
        !position.hasViewportDimension ||
        position.viewportDimension <= 0 ||
        flow is! RenderBox ||
        viewport == null ||
        !_placedInList(flow)) {
      return (start: 0, end: MediaQuery.sizeOf(context).height);
    }

    final flowTop = viewport.getOffsetToReveal(flow, 0).offset;
    final localStart = position.pixels - flowTop;
    final localEnd = localStart + position.viewportDimension;
    return (
      start: math.max(0, localStart).toDouble(),
      end: math.max(0, localEnd).toDouble(),
    );
  }

  /// 這個書源在清單裡的位置排好了沒：書源換位置（離開分組、重新排序）的
  /// 那一格，分類區在清單量到它的新位置之前就要建。
  static bool _placedInList(RenderObject flow) {
    for (RenderObject? at = flow; at != null; at = at.parent) {
      if (at.parentData case SliverMultiBoxAdaptorParentData(
        :final layoutOffset,
      )) {
        return layoutOffset != null;
      }
    }
    return true;
  }

  void _ensureRowsThrough(
    double width,
    double targetOffset, {
    int? maxRows = _maximumRowsPerFrame,
  }) {
    var appended = 0;
    while (_nextKind < widget.kinds.length &&
        _knownHeight < targetOffset &&
        (maxRows == null || appended < maxRows)) {
      _appendRows(width, 1);
      appended++;
    }
    if (_nextKind < widget.kinds.length && _knownHeight < targetOffset) {
      _scheduleMoreRowsCheck();
    }
  }

  /// 要建的列已經都在目前建好的範圍裡就不動，只在要多建時才換（順便拿掉
  /// 範圍外的）：展開播完、清單停下時不為了少留幾列重建一次。
  void _updateWindow(({double start, double end}) range) {
    if (!_windowWouldChange(range)) return;
    final window = _windowFor(range);
    _windowStart = window.start;
    _windowEnd = window.end;
    _rowWidgets.removeWhere(
      (index, _) => index < window.start || index >= window.end,
    );
  }

  ({int start, int end}) _windowFor(({double start, double end}) range) {
    if (range.end <= range.start || _rows.isEmpty) {
      return (start: 0, end: 0);
    }
    final tops = <double>[];
    var nextTop = 0.0;
    for (final row in _rows) {
      tops.add(nextTop);
      nextTop += row.height + _rowGap;
    }

    var start = 0;
    while (start < _rows.length &&
        tops[start] + _rows[start].height <= range.start) {
      start++;
    }
    var end = start;
    while (end < _rows.length && tops[end] < range.end) {
      end++;
    }
    return (start: start, end: end);
  }

  bool _windowWouldChange(({double start, double end}) range) {
    final window = _windowFor(range);
    return window.start < _windowStart || window.end > _windowEnd;
  }

  double get _knownHeight => _heightThrough(_rows.length);

  int get _estimatedRowCount {
    if (_nextKind >= widget.kinds.length) return _rows.length;
    final sampledRows = math.min(_rows.length, 3);
    if (sampledRows == 0) return 0;
    final sampledKinds = _rows
        .take(sampledRows)
        .fold<int>(0, (count, row) => count + row.end - row.start);
    final averageKindsPerRow = sampledKinds / sampledRows;
    final remainingKinds = widget.kinds.length - sampledKinds;
    final estimatedRemainingRows = (remainingKinds / averageKindsPerRow).ceil();
    return sampledRows + estimatedRemainingRows;
  }

  double get _estimatedHeight {
    if (_rows.isEmpty) return 0;
    final sampledRows = math.min(_rows.length, 3);
    final averageRowHeight =
        _rows
            .take(sampledRows)
            .fold<double>(0, (height, row) => height + row.height) /
        sampledRows;
    final remainingRows = math.max(0, _estimatedRowCount - _rows.length);
    return _knownHeight + remainingRows * (averageRowHeight + _rowGap);
  }

  double _heightThrough(int rowCount) {
    if (rowCount <= 0) return 0;
    var height = _rowGap * (rowCount - 1);
    for (var index = 0; index < rowCount; index++) {
      height += _rows[index].height;
    }
    return height;
  }

  bool get _readyPending => widget.onReady != null && !_readySent && _revealing;

  /// 畫完後量建好的列的高度，和排的時候估的不同就照量到的重排一次；高度都
  /// 對了，展開的第一屏就準備好了（[LazyLegadoExploreKindFlow.onReady]）。
  void _scheduleRowsHeightCheck() {
    if (_heightCheckScheduled) return;
    if (_windowStart >= _windowEnd && !_readyPending) return;
    _heightCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _heightCheckScheduled = false;
      if (!mounted) return;
      var changed = false;
      for (var index = _windowStart; index < _windowEnd; index++) {
        final height = _rowKeys[index]?.currentContext?.size?.height;
        if (height == null || (_rows[index].height - height).abs() < 0.5) {
          continue;
        }
        _rows[index].height = height;
        changed = true;
      }
      if (changed) {
        setState(() {});
        return;
      }
      if (_readyPending) {
        _readySent = true;
        widget.onReady!();
      }
    });
  }

  void _scheduleMoreRowsCheck() {
    if (_checkScheduled || !mounted) return;
    _checkScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkScheduled = false;
      if (!mounted) return;
      final width = _signature?.width;
      if (width == null || _layout == null) return;
      final range = _visibleRange(context);
      final before = _rows.length;
      final oldStart = _windowStart;
      final oldEnd = _windowEnd;
      final targetOffset = _geometryTarget(range);
      final needsRows =
          _nextKind < widget.kinds.length && _knownHeight < targetOffset;
      final widgetRange = _widgetRange(range, _extentHeightForReveal);
      final needsWindow = _windowWouldChange(widgetRange);
      if (!needsRows && !needsWindow) {
        return;
      }
      setState(() {
        _ensureRowsThrough(width, targetOffset);
        _updateWindow(_widgetRange(range, _extentHeightForReveal));
      });
      if (_rows.length == before &&
          oldStart == _windowStart &&
          oldEnd == _windowEnd) {
        return;
      }
      _scheduleMoreRowsCheck();
    });
  }
}
