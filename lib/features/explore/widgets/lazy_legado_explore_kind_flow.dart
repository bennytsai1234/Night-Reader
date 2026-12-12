import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:night_reader/core/models/source/explore_kind.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';

import 'legado_explore_kind_flow.dart';

typedef _KindLayoutSignature = ({
  double width,
  TextScaler textScaler,
  TextStyle inheritedStyle,
  Locale? locale,
  TextDirection direction,
  bool boldText,
  double? lineHeightScale,
  double? letterSpacing,
  double? wordSpacing,
});

/// 依照頁面可見範圍逐列建立分類，畫面外的列只保留輕量排版資料。
class LazyLegadoExploreKindFlow extends StatefulWidget {
  const LazyLegadoExploreKindFlow({
    super.key,
    required this.kinds,
    required this.scrollController,
    this.revealProgress,
    this.trailingRevealExtent = 0,
    this.measureThrough = 0,
    this.scrollProgress,
    required this.tint,
    required this.errorColor,
    required this.measureLabelWidth,
    required this.onOpen,
    required this.onError,
  });

  final List<ExploreKind> kinds;
  final ScrollController scrollController;
  final Animation<double>? revealProgress;
  final double trailingRevealExtent;

  /// 清單底部定位需要的高度。只量到足夠的列，不提早建立按鈕。
  final double measureThrough;
  final Animation<double>? scrollProgress;
  final Color tint;
  final Color errorColor;
  final double Function(String label) measureLabelWidth;
  final ValueChanged<ExploreKind> onOpen;
  final ValueChanged<ExploreKind> onError;

  @override
  State<LazyLegadoExploreKindFlow> createState() =>
      _LazyLegadoExploreKindFlowState();
}

class _KindRow {
  _KindRow(this.start, this.end, this.minimumWidths);

  final int start;
  final int end;
  final List<double?> minimumWidths;
  final GlobalKey key = GlobalKey();
  double height = GlassCapsule.height;
}

class _KindMeasure {
  const _KindMeasure({this.naturalWidth, this.minimumWidth});

  final double? naturalWidth;
  final double? minimumWidth;
}

class _LazyLegadoExploreKindFlowState extends State<LazyLegadoExploreKindFlow> {
  static const double _horizontalSpacing = 8;
  static const double _verticalSpacing = 8;
  static const double _geometryCacheExtent = GlassCapsule.height * 3;
  static const double _widgetCacheExtent = GlassCapsule.height;
  static const int _maximumRowsPerFrame = 2;

  final GlobalKey _flowKey = GlobalKey();
  final List<_KindRow> _rows = [];
  final Map<int, _KindMeasure> _measures = {};
  final Map<int, Widget> _rowWidgets = {};
  int _nextKind = 0;
  int _windowStart = 0;
  int _windowEnd = 0;
  _KindLayoutSignature? _signature;
  Animation<double>? _listenedRevealProgress;
  double? _frozenRevealExtent;
  bool _checkScheduled = false;
  bool _heightCheckScheduled = false;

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
    _rows.clear();
    _measures.clear();
    _rowWidgets.clear();
    _nextKind = 0;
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
        if (_signature != signature) {
          _resetRows();
          _signature = signature;
        }

        final createdFirstRow = _rows.isEmpty && widget.kinds.isNotEmpty;
        if (createdFirstRow) {
          // 先排第一列的幾何資料；零高度時不建立膠囊，第一個正高度幀
          // 再建立真正會露出的列。
          _appendRows(width, 1);
          while (_nextKind < widget.kinds.length &&
              _knownHeight < widget.measureThrough) {
            _appendRows(width, 1);
          }
        }

        final viewportRange = _visibleRange(context);
        _ensureGeometryForViewport(context, width, viewportRange);
        final extentHeight = _extentHeightForReveal;
        _updateWindow(_widgetRange(viewportRange, extentHeight));
        _scheduleRowsHeightCheck();

        final beforeHeight =
            _heightThrough(_windowStart) +
            (_windowStart == 0 || _windowStart == _rows.length
                ? 0
                : _verticalSpacing);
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
            if (rowIndex > _windowStart)
              const SizedBox(height: _verticalSpacing),
            _rowWidget(context, _rows[rowIndex], rowIndex, shortHanRise),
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

  _KindLayoutSignature _layoutSignature(BuildContext context, double width) => (
    width: width,
    textScaler: MediaQuery.textScalerOf(context),
    inheritedStyle: DefaultTextStyle.of(context).style,
    locale: Localizations.maybeLocaleOf(context),
    direction: Directionality.of(context),
    boldText: MediaQuery.boldTextOf(context),
    lineHeightScale: MediaQuery.maybeLineHeightScaleFactorOverrideOf(context),
    letterSpacing: MediaQuery.maybeLetterSpacingOverrideOf(context),
    wordSpacing: MediaQuery.maybeWordSpacingOverrideOf(context),
  );

  Widget _rowWidget(
    BuildContext context,
    _KindRow row,
    int rowIndex,
    double shortHanRise,
  ) {
    return _rowWidgets.putIfAbsent(rowIndex, () {
      final rowKinds = widget.kinds.sublist(row.start, row.end);
      return Semantics(
        key: row.key,
        container: true,
        explicitChildNodes: true,
        child: LegadoExploreKindFlow(
          styles: rowKinds.map((kind) => kind.effectiveStyle).toList(),
          minimumWidths: row.minimumWidths,
          horizontalSpacing: _horizontalSpacing,
          verticalSpacing: _verticalSpacing,
          children: [
            for (final kind in rowKinds)
              _buildKind(context, kind, shortHanRise),
          ],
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
    return _measures.putIfAbsent(index, () {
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
    for (
      var rowIndex = 0;
      rowIndex < maxRows && _nextKind < widget.kinds.length;
      rowIndex++
    ) {
      final start = _nextKind;
      final minimumWidths = <double?>[];
      var rowWidth = 0.0;
      var itemCount = 0;

      while (_nextKind < widget.kinds.length) {
        final kind = widget.kinds[_nextKind];
        final style = kind.effectiveStyle;
        final measured = _measureKind(_nextKind, width);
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
        _nextKind++;
      }

      _rows.add(_KindRow(start, _nextKind, minimumWidths));
    }
  }

  void _onScroll() {
    if (!mounted) return;
    final width = _signature?.width;
    if (width != null) {
      final viewportRange = _visibleRange(context);
      final extentHeight = _extentHeightForReveal;
      final widgetRange = _widgetRange(viewportRange, extentHeight);
      final window = _windowFor(widgetRange);
      final needsGeometry =
          _nextKind < widget.kinds.length &&
          _knownHeight < _geometryTarget(viewportRange);
      if (window.start != _windowStart ||
          window.end != _windowEnd ||
          needsGeometry) {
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
    final viewportRange = _visibleRange(context);
    final widgetRange = _widgetRange(viewportRange, _extentHeightForReveal);
    final window = _windowFor(widgetRange);
    if (window.start != _windowStart || window.end != _windowEnd) {
      setState(() => _updateWindow(widgetRange));
    }
    _scheduleMoreRowsCheck();
  }

  double get _extentHeightForReveal {
    final calculated = math.max(_knownHeight, _estimatedHeight).toDouble();
    final progress = widget.revealProgress;
    if (progress == null || progress.value >= 1) return calculated;
    if (progress.value > 0) return _frozenRevealExtent ??= calculated;
    return _frozenRevealExtent ?? calculated;
  }

  double get _revealedContentEnd {
    final extent = _extentHeightForReveal;
    final progress = widget.revealProgress;
    if (progress == null) return extent;
    final visibleHeight =
        progress.value * (extent + widget.trailingRevealExtent);
    // 自動捲動減速後，逐列準備展開時最先出現的按鈕。
    // 外層仍裁成零高度，沒有自動捲動時照原本可見的高度建立。
    final scroll = widget.scrollProgress?.value ?? 0;
    final rows = ((scroll - 0.4) * 6).floor().clamp(0, 3);
    final prepared =
        rows * (GlassCapsule.height + _verticalSpacing) - _verticalSpacing;
    return math.max(visibleHeight, prepared).clamp(0, extent).toDouble();
  }

  ({double start, double end}) _widgetRange(
    ({double start, double end}) viewportRange,
    double extentHeight,
  ) {
    final progress = widget.revealProgress;
    if (progress == null || progress.value >= 1) {
      return (
        start: math.max(0, viewportRange.start - _widgetCacheExtent).toDouble(),
        end: math
            .min(extentHeight, viewportRange.end + _widgetCacheExtent)
            .toDouble(),
      );
    }

    final start = math.max(0, viewportRange.start).toDouble();
    final end = math
        .min(extentHeight, math.min(viewportRange.end, _revealedContentEnd))
        .toDouble();
    return (start: start, end: math.max(start, end).toDouble());
  }

  double _geometryTarget(({double start, double end}) viewportRange) {
    final progress = widget.revealProgress;
    final visibleEnd = progress == null || progress.value >= 1
        ? viewportRange.end
        : math.min(viewportRange.end, _revealedContentEnd);
    return math.max(0, visibleEnd + _geometryCacheExtent).toDouble();
  }

  void _ensureGeometryForViewport(
    BuildContext context,
    double width,
    ({double start, double end}) viewportRange,
  ) {
    _ensureRowsThrough(width, _geometryTarget(viewportRange));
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
        viewport == null) {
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

  void _ensureRowsThrough(double width, double targetOffset) {
    var appended = 0;
    while (_nextKind < widget.kinds.length &&
        _knownHeight < targetOffset &&
        appended < _maximumRowsPerFrame) {
      _appendRows(width, 1);
      appended++;
    }
    if (_nextKind < widget.kinds.length && _knownHeight < targetOffset) {
      _scheduleMoreRowsCheck();
    }
  }

  void _updateWindow(({double start, double end}) range) {
    final window = _windowFor(range);
    if (window.start == _windowStart && window.end == _windowEnd) return;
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
      nextTop += row.height + _verticalSpacing;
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
    return window.start != _windowStart || window.end != _windowEnd;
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
    return _knownHeight + remainingRows * (averageRowHeight + _verticalSpacing);
  }

  double _heightThrough(int rowCount) {
    if (rowCount <= 0) return 0;
    var height = _verticalSpacing * (rowCount - 1);
    for (var index = 0; index < rowCount; index++) {
      height += _rows[index].height;
    }
    return height;
  }

  void _scheduleRowsHeightCheck() {
    if (_heightCheckScheduled || _windowStart >= _windowEnd) return;
    _heightCheckScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _heightCheckScheduled = false;
      if (!mounted) return;
      var changed = false;
      for (var index = _windowStart; index < _windowEnd; index++) {
        final height = _rows[index].key.currentContext?.size?.height;
        if (height == null || (_rows[index].height - height).abs() < 0.5) {
          continue;
        }
        _rows[index].height = height;
        changed = true;
      }
      if (changed) setState(() {});
    });
  }

  void _scheduleMoreRowsCheck() {
    if (_checkScheduled || !mounted) return;
    _checkScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _checkScheduled = false;
      if (!mounted) return;
      final width = _signature?.width;
      if (width == null) return;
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
