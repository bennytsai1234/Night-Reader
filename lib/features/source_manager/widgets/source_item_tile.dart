import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:night_reader/shared/widgets/lists/press_ink.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/source_check/check_source_service.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/context_ext.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/lists/selection_circle.dart';
import 'package:night_reader/shared/widgets/lists/swipe_actions.dart';
import 'package:night_reader/shared/widgets/lists/trailing_swap.dart';
import 'package:night_reader/shared/layout/readable_width.dart';

import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/shared/widgets/hit_slop.dart';
import 'package:night_reader/shared/widgets/loading_spinner.dart';

/// 編輯模式左側勾選圈佔用的寬度（圈 + 間距），文字也往右平移這麼多。
const double _kCheckSlotWidth = SelectionCircle.size + AppGrouped.iconGap;

/// 列尾固定留的寬度：間距加上編輯模式的排序把手（比開關寬）。
const double _kTrailingWidth = AppSpacing.md + AppGlass.buttonSize;

/// 書源列的字能用的寬度，[width] 是整列的寬。平常與編輯模式都用同一個（取
/// 兩者中窄的那個），進出編輯模式時字只平移、不重排，「…」不跳、標籤不換行
/// （ADR 0037「書源管理進出多選」）；骨架也照它排。
double sourceRowTextWidth(double width) => math.max(
  0,
  width - AppGrouped.rowPadding * 2 - _kCheckSlotWidth - _kTrailingWidth,
);

/// 書源清單在不在編輯（多選）模式。列裡只有會跟著變的幾塊讀它，進出編輯
/// 模式時清單與列裡的字都不重建。沒有這一層（長按預覽）就是平常的樣子。
class SourceEditingScope extends InheritedWidget {
  const SourceEditingScope({
    super.key,
    required this.editing,
    required super.child,
  });

  final bool editing;

  static bool of(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<SourceEditingScope>()
          ?.editing ??
      false;

  @override
  bool updateShouldNotify(SourceEditingScope oldWidget) =>
      editing != oldWidget.editing;
}

/// 書源列和載入骨架共用同一套功能標籤，數量及「停發」寬度不可猜。
/// [enabledExplore] 不給時看書源自己；列上用窄的 Selector 傳它，只換標籤。
List<String> sourceFunctionTags(BookSource source, {bool? enabledExplore}) => [
  if (source.hasSearchUrl) '搜',
  if (source.hasExploreUrl)
    (enabledExplore ?? source.enabledExplore) ? '發' : '停發',
  if (source.hasBookInfoRule) '詳',
  if (source.hasTocRule) '目',
  if (source.hasContentRule) '正',
];

/// 書源名稱旁的分組膠囊，書源列與骨架共用：分組以逗號相接。書源有狀態標籤時，
/// 校驗寫進分組的結果標記（「異常」「搜尋失效」……）不列，由狀態標籤顯示一次；
/// 沒有狀態標籤時（例如只有「異常」）照列，提示才不會整個不見。
String? sourceGroupLabel(BookSource source) => groupLabelOf(
  source.bookSourceGroup,
  hasStatus: source.runtimeHealth.category != SourceHealthCategory.healthy,
);

/// [sourceGroupLabel] 的字串版，骨架讀上次記下的分組時也照這個整理。
String? groupLabelOf(String? group, {required bool hasStatus}) {
  final groups = splitSourceGroups(group)
      .where((tag) => !hasStatus || !sourceRuntimeStatusTags.contains(tag));
  return groups.isEmpty ? null : groups.join(',');
}

/// 書源列與骨架共用的錯誤提示，遇到長訊息要留出相同的高度。
String? sourceErrorLine(BookSource source) {
  final comment = source.bookSourceComment?.trim();
  if (comment == null || comment.isEmpty) return null;
  for (final line in comment.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.startsWith('// Error:')) {
      return trimmed.replaceFirst('// Error:', '').trim();
    }
  }
  return null;
}

/// 書源清單的一列（Telegram 聊天列表式）：左滑置頂／刪除、右滑編輯，
/// 長按浮起預覽與動作選單；編輯模式左側出現勾選圈，右側換成排序把手。
///
/// 勾選圈、列裡的字與列尾由頁面用窄的 Selector 各自挑要跟著變的值，建好
/// 傳進 [content]：批次作業鎖住、開關的值變了只重建列尾，列裡的文字與整列
/// 的操作外殼不跟著重建（ADR 0037 策略二）。鎖住時的點擊由外層擋掉。
class SourceItemTile extends StatelessWidget {
  /// 這一列的書源；列裡的內容由 [content] 畫。
  final BookSource source;

  final VoidCallback onTap;

  /// 長按：傳回列在螢幕上的範圍與預覽用的列外觀。
  final void Function(Rect sourceRect, Widget preview) onLongPress;
  final VoidCallback onEdit;
  final VoidCallback onMoveToTop;
  final VoidCallback onDelete;

  /// 列裡的內容（勾選圈、名稱、網址、標籤與列尾）。
  final Widget content;

  /// 長按預覽的內容：同一列換成平常的樣子（沒有勾選圈、列尾是開關）。
  final WidgetBuilder previewBuilder;

  final bool showHostHeader;
  final String hostLabel;

  /// 這一列在清單裡的位置；只有照網站分組的卡片頂端要看是不是第一列。
  final int? index;

  /// 列底是否畫分隔線（同組最後一列不畫）；不畫時也是卡片的最後一列，
  /// 帶下圓角。
  final bool showSeparator;

  /// 分組卡片的第一列，帶上圓角。
  final bool firstInGroup;

  const SourceItemTile({
    super.key,
    required this.source,
    required this.onTap,
    required this.onLongPress,
    required this.onEdit,
    required this.onMoveToTop,
    required this.onDelete,
    required this.content,
    required this.previewBuilder,
    this.index,
    this.showHostHeader = false,
    this.hostLabel = '',
    this.showSeparator = true,
    this.firstInGroup = false,
  });

  /// 照網站分組時卡片頂端那一段的高度：和上一組的組間距（第一組沒有）、
  /// 粗字網址列與它下面的分隔線；進場排隊的佔位照它加高。
  static double hostHeaderHeight(
    BuildContext context,
    String hostLabel, {
    required bool first,
  }) {
    final width =
        math.min(MediaQuery.sizeOf(context).width, ReadableWidth.maxWidth) -
        AppGrouped.margin * 2;
    final row = GroupedRow(
      title: hostLabel,
      heading: true,
      translateTitle: false,
      showChevron: false,
    ).skeletonShape(context, width: width);
    return (first ? 0 : AppGrouped.sectionGap) + row.height + AppGlass.hairline;
  }

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);

    // 進出編輯模式只換長按與滑動，列本身不跟著重建。
    final row = Material(
      color: chrome.groupedSurface,
      child: Builder(
        builder: (rowContext) => PressInk(
          onTap: onTap,
          onLongPress: SourceEditingScope.of(rowContext)
              ? null
              : () => onLongPress(
                  globalRectOf(rowContext),
                  // 底色在預覽裡取，選單開著時系統切換深淺也跟著換。
                  Builder(
                    builder: (context) => Material(
                      color: AppChrome.of(context).groupedSurface,
                      child: previewBuilder(context),
                    ),
                  ),
                ),
          child: content,
        ),
      ),
    );

    Widget swipeIn(BuildContext context) => SwipeActions(
      enabled: !SourceEditingScope.of(context),
      leading: [
        SwipeAction(
          label: '編輯',
          icon: Icons.edit_outlined,
          color: AppTint.azurite.color,
          onPressed: onEdit,
        ),
      ],
      trailing: [
        SwipeAction(
          label: '置頂',
          icon: Icons.vertical_align_top_rounded,
          color: AppTint.tea.color,
          onPressed: onMoveToTop,
        ),
        SwipeAction(
          label: '刪除',
          icon: Icons.delete_outline_rounded,
          color: AppTint.rust.color,
          destructive: true,
          onPressed: onDelete,
        ),
      ],
      child: row,
    );
    // 和其他分組清單一樣是左右內縮的圓角卡片，一列一列接起來（同
    // GroupedSliceItem）；滑出的動作也收在卡片裡。
    const corner = Radius.circular(AppGrouped.radius);
    final tile = Padding(
      padding: const EdgeInsets.symmetric(horizontal: AppGrouped.margin),
      child: ClipRRect(
        borderRadius: BorderRadius.vertical(
          top: firstInGroup && !showHostHeader ? corner : Radius.zero,
          bottom: showSeparator ? Radius.zero : corner,
        ),
        child: Builder(builder: swipeIn),
      ),
    );

    if (!showHostHeader) return tile;
    // 照網站分組時，網址是這張卡的第一列（粗字，ADR 0076）；第一組接在
    // 清單頂端，之後每組和上一組隔一段組間距。
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        ColoredBox(
          color: chrome.groupedBackground,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              AppGrouped.margin,
              index == 0 ? 0 : AppGrouped.sectionGap,
              AppGrouped.margin,
              0,
            ),
            child: ClipRRect(
              borderRadius: const BorderRadius.vertical(top: corner),
              child: Material(
                color: chrome.groupedSurface,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    GroupedRow(
                      title: hostLabel,
                      heading: true,
                      translateTitle: false,
                      showChevron: false,
                    ),
                    const InsetSeparator(indent: AppGrouped.rowPadding),
                  ],
                ),
              ),
            ),
          ),
        ),
        tile,
      ],
    );
  }
}

/// 列尾：平常是啟用開關，編輯模式是排序把手；換模式時在固定的寬度裡交叉
/// 淡換，列裡的字不必讓位。頁面用窄的 [Selector] 只挑列尾要跟著變的值建它，
/// 批次作業鎖住、開關的值變了只重建這一塊（ADR 0037 策略二）。
///
/// 換模式的那一格整頁都在換，畫面上每一列的列尾晚一格才換：那一格淡換還沒
/// 開始，看起來一樣。系統關閉動畫時馬上換。
class SourceRowTrailing extends StatefulWidget {
  const SourceRowTrailing({super.key, required this.editing, this.child});

  final bool editing;
  final Widget? child;

  @override
  State<SourceRowTrailing> createState() => _SourceRowTrailingState();
}

class _SourceRowTrailingState extends State<SourceRowTrailing> {
  late SourceRowTrailing _shown = widget;

  @override
  void didUpdateWidget(SourceRowTrailing oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_shown.editing == widget.editing ||
        MediaQuery.disableAnimationsOf(context)) {
      _shown = widget;
    } else if (oldWidget.editing != widget.editing) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() => _shown = widget);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final SourceRowTrailing(:editing, :child) = _shown;
    // 整個固定寬度都在裡面，開關左右補到 44 的點擊範圍才收得到。
    final shown = SizedBox(
      key: ValueKey(editing),
      width: _kTrailingWidth,
      child: child == null
          ? null
          : Align(
              alignment: Alignment.centerRight,
              heightFactor: 1,
              child: child,
            ),
    );
    // 開關、把手比一列矮：上下補到 44 的點擊範圍。
    return HitSlop.toMinSize(
      const Size(0, AppGlass.buttonSize),
      child: MediaQuery.disableAnimationsOf(context)
          ? shown
          : AnimatedSwitcher(
              duration: AppMotion.fade,
              switchInCurve: AppMotion.fadeCurve,
              switchOutCurve: AppMotion.fadeCurve,
              layoutBuilder: TrailingSwap.layers,
              child: shown,
            ),
    );
  }
}

/// 一列進出編輯模式的位移：0 是平常，1 是勾選圈滑進來、字讓到右邊。每一列
/// 自己播，播的時候只動繪製的位置。
class _EditMotion extends StatefulWidget {
  const _EditMotion({required this.child});

  final Widget child;

  @override
  State<_EditMotion> createState() => _EditMotionState();
}

class _EditMotionState extends State<_EditMotion>
    with SingleTickerProviderStateMixin {
  AnimationController? _controller;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final to = SourceEditingScope.of(context) ? 1.0 : 0.0;
    final controller = _controller;
    if (controller == null) {
      // 彈簧會越過終點，值不能夾在 0 與 1 之間。
      _controller = AnimationController.unbounded(vsync: this, value: to);
    } else if (_to != to) {
      if (MediaQuery.disableAnimationsOf(context)) {
        controller.value = to;
      } else {
        controller.animateTo(
          to,
          duration: AppMotion.spring,
          curve: AppMotion.springCurve,
        );
      }
    }
    _to = to;
  }

  double _to = 0;

  @override
  void dispose() {
    _controller?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      _EditMotionScope(position: _controller!, child: widget.child);
}

class _EditMotionScope extends InheritedWidget {
  const _EditMotionScope({required this.position, required super.child});

  final Animation<double> position;

  @override
  bool updateShouldNotify(_EditMotionScope oldWidget) =>
      position != oldWidget.position;
}

/// 跟著 [_EditMotion] 左右平移：平常在 [from]，編輯模式在 [to]。
class _EditShift extends SingleChildRenderObjectWidget {
  const _EditShift({this.from = 0, this.to = 0, required super.child});

  final double from;
  final double to;

  static Animation<double> _positionOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<_EditMotionScope>()!.position;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderEditShift(
    from,
    to,
    _positionOf(context),
    MediaQuery.devicePixelRatioOf(context),
  );

  @override
  void updateRenderObject(BuildContext context, _RenderEditShift renderObject) {
    renderObject
      ..position = _positionOf(context)
      ..devicePixelRatio = MediaQuery.devicePixelRatioOf(context);
  }
}

/// 位移直接聽動畫，每一幀只重畫：不重建、不重排。讀屏的框等停下來才更新，
/// 不必每一幀重算畫面上每一列的位置（手機速度下一幀要多花 7 到 11 毫秒）。
class _RenderEditShift extends RenderProxyBox {
  _RenderEditShift(this.from, this.to, this._position, this._devicePixelRatio);

  final double from;
  final double to;

  Animation<double> _position;
  set position(Animation<double> value) {
    if (value == _position) return;
    if (attached) _unlisten();
    _position = value;
    if (attached) _listen();
    markNeedsPaint();
  }

  double _devicePixelRatio;
  set devicePixelRatio(double value) {
    if (value == _devicePixelRatio) return;
    _devicePixelRatio = value;
    markNeedsPaint();
  }

  void _listen() => _position
    ..addListener(markNeedsPaint)
    ..addStatusListener(_onStatus);

  void _unlisten() => _position
    ..removeListener(markNeedsPaint)
    ..removeStatusListener(_onStatus);

  void _onStatus(AnimationStatus status) {
    if (!status.isAnimating) markNeedsSemanticsUpdate();
  }

  @override
  void attach(PipelineOwner owner) {
    super.attach(owner);
    _listen();
  }

  @override
  void detach() {
    _unlisten();
    super.detach();
  }

  /// 對齊到整數個實體像素：字落在像素裡的位置和靜止時一樣，繪製不必補建。
  Offset get _shift {
    final raw = from + (to - from) * _position.value;
    return Offset(
      (raw * _devicePixelRatio).roundToDouble() / _devicePixelRatio,
      0,
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      super.paint(context, offset + _shift);

  /// 位移後的位置可能在自己的範圍外，點擊直接交給子層。
  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) =>
      hitTestChildren(result, position: position);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      result.addWithPaintOffset(
        offset: _shift,
        position: position,
        hitTest: (result, position) =>
            super.hitTestChildren(result, position: position),
      );

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) =>
      transform.translateByDouble(_shift.dx, 0, 0, 1);
}

/// 列尾的啟用開關。名字給讀屏念，值與能不能按由呼叫端決定。
class SourceEnabledSwitch extends StatelessWidget {
  const SourceEnabledSwitch({
    super.key,
    required this.sourceName,
    required this.value,
    required this.onChanged,
  });

  final String sourceName;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return GroupedSwitch(
      value: value,
      onChanged: onChanged,
      semanticLabel: '$sourceName ${context.ui('啟用')}',
    );
  }
}

/// 選起來沒有變了只重建給 [builder] 的那一小塊（[SourceRowContent.selection]）。
typedef SourceSelectionBuilder = Widget Function(
  Widget Function(bool selected) builder,
);

/// 列裡的內容：勾選圈、名稱、網址、標籤、校驗進度與列尾。頁面照這一列
/// 會變的欄位建它，開關的值與批次作業的鎖不列在裡面（ADR 0037 策略二）。
class SourceRowContent extends StatelessWidget {
  const SourceRowContent({
    super.key,
    required this.source,
    required this.checkService,
    this.selection = _unselected,
    required this.showSeparator,
    required this.exploreDot,
    required this.tags,
    required this.trailing,
  });

  final BookSource source;
  final CheckSourceService checkService;

  /// 選起來沒有只換底色與勾選圈：頁面給聽這一筆的窄 Selector，照它的值叫
  /// 裡面的 builder；全選時列裡的字不重建。長按預覽不給，一律沒選。
  final SourceSelectionBuilder selection;
  final bool showSeparator;

  static Widget _unselected(Widget Function(bool selected) builder) =>
      builder(false);

  /// 名稱後面表示「發現」有沒有啟用的圓點；沒有發現規則時是空的。
  final Widget exploreDot;

  /// 功能標籤那一排；「發／停發」由頁面用窄的 Selector 換。
  final Widget tags;
  final Widget trailing;

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    final scheme = Theme.of(context).colorScheme;

    final content = Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: AppGrouped.rowPadding,
        vertical: AppSpacing.md,
      ),
      child: TrailingSwap.rowEnd(
        child: Row(
          children: [
            Expanded(
              child: _EditShift(
                to: _kCheckSlotWidth,
                child: Padding(
                  // 編輯模式時字往右平移的那一段（[sourceRowTextWidth]）。
                  padding: const EdgeInsets.only(right: _kCheckSlotWidth),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Flexible(
                            child: DragOverflowText(
                              child: UiText(
                                source.bookSourceName,
                                translate: false,
                                style: AppTextStyles.bodyBase.copyWith(
                                  height: 1.3,
                                  fontWeight: FontWeight.w500,
                                  color: scheme.onSurface,
                                ),
                                maxLines: 1,
                              ),
                            ),
                          ),
                          if (sourceGroupLabel(source) case final group?)
                            Padding(
                              padding: const EdgeInsets.only(
                                left: AppSpacing.sm,
                              ),
                              child: _GroupCapsule(group),
                            ),
                          exploreDot,
                          if (source.runtimeHealth.category !=
                              SourceHealthCategory.healthy)
                            Padding(
                              padding: const EdgeInsets.only(
                                left: AppSpacing.sm,
                              ),
                              child: _buildStatusTag(
                                context,
                                source.runtimeHealth,
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      DragOverflowText(
                        child: UiText(
                          source.bookSourceUrl,
                          translate: false,
                          style: AppTextStyles.bodySm.copyWith(
                            height: 1.3,
                            color: chrome.sectionText,
                          ),
                          maxLines: 1,
                        ),
                      ),
                      const SizedBox(height: AppSpacing.xs),
                      tags,
                      _SourceCheckLine(
                        checkService: checkService,
                        sourceUrl: source.bookSourceUrl,
                        errorLine: _errorLine,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            trailing,
          ],
        ),
      ),
    );

    final row = Stack(
      children: [
        content,
        // 勾選圈從卡片左緣外滑進來，平常整個在卡片外、由卡片的裁切擋住。
        Positioned(
          left: 0,
          top: 0,
          bottom: 0,
          child: _EditShift(
            from: -SelectionCircle.size,
            to: AppGrouped.rowPadding,
            child: selection((selected) => SelectionCircle(selected: selected)),
          ),
        ),
      ],
    );

    return _EditMotion(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          selection(
            (selected) => _SelectedTint(selected: selected, child: row),
          ),
          // 分隔線整條平移，右邊多出來的由卡片的裁切擋住。
          if (showSeparator)
            _EditShift(
              to: _kCheckSlotWidth,
              child: Padding(
                padding: const EdgeInsets.only(left: AppGrouped.rowPadding),
                child: Container(
                  height: AppGlass.hairline,
                  color: chrome.separator,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildStatusTag(BuildContext context, SourceRuntimeHealth health) {
    final color = health.cleanupCandidate
        ? context.danger
        : health.quarantined
        ? context.warning
        : AppChrome.of(context).sectionText;
    return Container(
      padding: const EdgeInsets.symmetric(
        horizontal: AppSpacing.xs,
        vertical: 2,
      ),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: AppRadius.cardXs,
      ),
      child: UiText(
        health.label,
        style: AppTextStyles.labelXs.copyWith(
          height: 1.15,
          color: color,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  String? get _errorLine => sourceErrorLine(source);
}

/// 編輯模式選起來的列：底色染一點主色，讀屏念「已選取」。
class _SelectedTint extends StatelessWidget {
  const _SelectedTint({required this.selected, required this.child});

  final bool selected;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final editing = SourceEditingScope.of(context);
    return Semantics(
      selected: editing ? selected : null,
      child: ColoredBox(
        color: selected && editing
            ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.06)
            : Colors.transparent,
        child: child,
      ),
    );
  }
}

/// 名稱後面表示「發現」有沒有啟用的圓點；沒有發現規則時頁面給空的。
class SourceExploreDot extends StatelessWidget {
  const SourceExploreDot({super.key, required this.enabled});

  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(left: AppSpacing.sm),
      child: Icon(
        Icons.circle,
        size: 8,
        color: enabled ? context.success : AppChrome.of(context).sectionText,
      ),
    );
  }
}

/// 書源列的功能標籤那一排。「發／停發」由呼叫端用窄的 Selector 傳進來，
/// 切換發現只重建這一排，不重建整列（ADR 0037 策略二）。
class SourceFunctionTags extends StatelessWidget {
  const SourceFunctionTags({super.key, required this.tags});

  final List<String> tags;

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    return Wrap(
      spacing: AppSpacing.xs,
      runSpacing: AppSpacing.xs,
      children: [
        for (final tag in tags)
          Container(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSpacing.xs,
              vertical: 2,
            ),
            decoration: BoxDecoration(
              color: chrome.sectionText.withValues(alpha: 0.1),
              borderRadius: AppRadius.cardXs,
            ),
            child: UiText(
              tag,
              translate: false,
              style: AppTextStyles.labelXs.copyWith(
                height: 1.15,
                color: chrome.sectionText,
              ),
            ),
          ),
      ],
    );
  }
}

/// 這一列的校驗進度：直接聽校驗服務，進度更新時只重建這一行；沒有進度時
/// 顯示錯誤註解（校驗過、結果寫回書源的那一刻照校驗進度顯示）。
class _SourceCheckLine extends StatelessWidget {
  const _SourceCheckLine({
    required this.checkService,
    required this.sourceUrl,
    required this.errorLine,
  });

  final CheckSourceService checkService;
  final String sourceUrl;
  final String? errorLine;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: checkService,
      builder: (context, _) {
        final progress = checkService.progressOf(sourceUrl);
        if (progress != null) {
          return Padding(
            padding: const EdgeInsets.only(top: AppSpacing.sm),
            child: _buildCheckProgress(context, progress),
          );
        }
        final line = errorLine;
        if (line == null) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(top: AppSpacing.xs),
          child: DragOverflowText(
            child: UiText(
              line,
              style: AppTextStyles.labelSm.copyWith(
                height: 1.3,
                color: context.warning,
              ),
              maxLines: 2,
            ),
          ),
        );
      },
    );
  }

  Widget _buildCheckProgress(
    BuildContext context,
    SourceCheckProgress progress,
  ) {
    final color = progress.isFinal
        ? (progress.hasIssue ? context.warning : context.success)
        : Theme.of(context).colorScheme.primary;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.only(top: 2, right: AppSpacing.sm),
          child: progress.isFinal
              ? Icon(
                  progress.hasIssue
                      ? Icons.info_outline_rounded
                      : Icons.check_circle_rounded,
                  size: 14,
                  color: color,
                )
              : LoadingSpinner(size: 12, strokeWidth: 2, color: color),
        ),
        Expanded(
          child: DragOverflowText(
            child: UiText(
              progress.message,
              style: AppTextStyles.labelSm.copyWith(
                height: 1.3,
                color: color,
                fontWeight: progress.isFinal
                    ? FontWeight.w600
                    : FontWeight.w500,
              ),
              maxLines: 2,
            ),
          ),
        ),
      ],
    );
  }
}

/// 書源名稱旁的分組名稱，取代原本的「[分組]」括號字。
class _GroupCapsule extends StatelessWidget {
  const _GroupCapsule(this.label);

  final String label;

  @override
  Widget build(BuildContext context) {
    final chrome = AppChrome.of(context);
    return ConstrainedBox(
      // 分組名稱可能很長，限寬才不會把書源名稱擠掉。
      constraints: const BoxConstraints(maxWidth: 120),
      child: Container(
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.sm,
          vertical: 2,
        ),
        decoration: BoxDecoration(
          color: chrome.sectionText.withValues(alpha: 0.1),
          borderRadius: AppRadius.pillShape,
        ),
        child: DragOverflowText(
          child: UiText(
            label,
            translate: false,
            maxLines: 1,
            style: AppTextStyles.labelXs.copyWith(
              height: 1.15,
              color: chrome.sectionText,
            ),
          ),
        ),
      ),
    );
  }
}
