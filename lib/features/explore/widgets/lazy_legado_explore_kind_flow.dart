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
    required this.tint,
    required this.errorColor,
    required this.measureLabelWidth,
    required this.onOpen,
    required this.onError,
  });

  final List<ExploreKind> kinds;
  final ScrollController scrollController;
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
  static const double _rowCacheExtent = GlassCapsule.height * 2;
  static const int _maximumRowsPerFrame = 2;

  final GlobalKey _flowKey = GlobalKey();
  final List<_KindRow> _rows = [];
  final Map<int, _KindMeasure> _measures = {};
  final Map<int, Widget> _rowWidgets = {};
  int _nextKind = 0;
  int _windowStart = 0;
  int _windowEnd = 0;
  _KindLayoutSignature? _signature;
  bool _checkScheduled = false;
  bool _heightCheckScheduled = false;

  @override
  void initState() {
    super.initState();
    widget.scrollController.addListener(_scheduleMoreRowsCheck);
  }

  @override
  void didUpdateWidget(LazyLegadoExploreKindFlow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.scrollController, widget.scrollController)) {
      oldWidget.scrollController.removeListener(_scheduleMoreRowsCheck);
      widget.scrollController.addListener(_scheduleMoreRowsCheck);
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
    widget.scrollController.removeListener(_scheduleMoreRowsCheck);
    super.dispose();
  }

  void _resetRows() {
    _rows.clear();
    _measures.clear();
    _rowWidgets.clear();
    _nextKind = 0;
    _windowStart = 0;
    _windowEnd = 0;
    _signature = null;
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
          // 先完成一列，讓第一個動畫幀有實際分類可露出；後續列依頁面
          // 可見範圍準備，零高度時不先排版整批分類。
          _appendRows(width, 1);
        }

        final viewportRange = _visibleRange(context);
        if (!createdFirstRow) {
          _ensureRowsThrough(
            width,
            math.max(
              0,
              math.max(viewportRange.start, viewportRange.end) +
                  _rowCacheExtent,
            ),
          );
        } else {
          _scheduleMoreRowsCheck();
        }
        _updateWindow(viewportRange);
        _scheduleRowsHeightCheck();

        final extentHeight = math
            .max(_knownHeight, _estimatedHeight)
            .toDouble();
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
      return SizedBox(
        key: row.key,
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
      start: math.max(0, localStart - _rowCacheExtent).toDouble(),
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
    final tops = <double>[];
    var nextTop = 0.0;
    for (final row in _rows) {
      tops.add(nextTop);
      nextTop += row.height + _verticalSpacing;
    }

    var start = 0;
    while (start < _rows.length &&
        tops[start] + _rows[start].height < range.start) {
      start++;
    }
    var end = start;
    while (end < _rows.length && tops[end] <= range.end + _rowCacheExtent) {
      end++;
    }
    if (_rows.isNotEmpty && end == start) {
      end = math.min(start + 1, _rows.length);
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
      final targetOffset = math.max(range.start, range.end) + _rowCacheExtent;
      final needsRows =
          _nextKind < widget.kinds.length && _knownHeight < targetOffset;
      final needsWindow = _windowWouldChange(range);
      if (!needsRows && !needsWindow) {
        return;
      }
      setState(() {
        _ensureRowsThrough(width, targetOffset);
        _updateWindow(range);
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
