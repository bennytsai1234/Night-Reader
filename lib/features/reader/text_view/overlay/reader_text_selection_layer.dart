import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/core/ai_replace_rule/ai_replace_rule_generator.dart'
    show aiReplaceRuleTitle;
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:provider/provider.dart';

import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/models/reading/excerpt_text.dart';
import 'package:night_reader/features/about/external_url_launcher.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/text_view/core/text_view_types.dart';
import 'package:night_reader/features/reader/text_view/overlay/selection_service.dart';
import 'package:night_reader/features/reader/text_view/reader_text_colors.dart';
import 'package:share_plus/share_plus.dart';

/// 選字「分享」：把選到的字交給手機的分享面板。
Future<void> shareSelectionText(String text) async {
  await SharePlus.instance.share(ShareParams(text: text));
}

/// 正文選字的反白、兩端把手與選單。
///
/// 疊在 [child]（正文與它的點擊／長按手勢）之上、作為兄弟節點：按把手或
/// 選單不會落到正文的點擊層而被當成「取消選取」。座標一律是正文 viewport
/// 本地座標，幾何換算由閱讀畫面提供。把手拖到正文區上下緣時正文自己捲
/// （[autoScrollBy]），選取跟著延伸，最多跨一個章界（見
/// [SelectionPaint]）。拖把手時手指上方出現 Flutter 內建的放大鏡。
final class ReaderTextSelectionLayer extends StatefulWidget {
  const ReaderTextSelectionLayer({
    super.key,
    required this.selection,
    required this.repaint,
    required this.paintFor,
    required this.caretAt,
    this.autoScrollBy,
    this.onAutoScrollEnd,
    this.onHide,
    this.onReplace,
    this.onAiReplace,
    this.onBookmark,
    this.onHighlight,
    this.onReadAloud,
    this.shareText = shareSelectionText,
    required this.highlightColor,
    required this.child,
  });

  final SelectionService selection;

  /// 正文捲動時重算框位置。
  final Listenable repaint;

  /// 選取在高 viewportHeight 的 viewport 上要畫的東西：看得到的字形框、
  /// 兩端的行框與能延伸到的範圍的頭尾在不在畫面上。
  final SelectionPaint Function(
    ReaderTextSelection selection,
    double viewportHeight,
  )
  paintFor;

  /// viewport 上一點最近的游標位置（哪一章、章內 offset）。
  final SelectionPoint? Function(ReaderTextSelection selection, Offset point)
  caretAt;

  /// 把正文捲 delta（往下讀為正）；輪到它時 isWanted 不成立（這次拖曳已經
  /// 結束、選取收掉）就不捲。捲不動時回傳 false。沒給就不自動捲動。
  final Future<bool> Function(double delta, bool Function() isWanted)?
  autoScrollBy;

  /// 自動捲動過的拖曳結束了（最後一下捲動也做完）：沒有別的操作接手時，
  /// 正文停在這裡、記下閱讀位置。
  final VoidCallback? onAutoScrollEnd;

  /// 選單的「隱藏」：用選到的字新增一條換成空白的替換規則（例如藏掉廣
  /// 告）；沒給就不顯示，選取跨過插圖或章界時灰掉。
  final ValueChanged<ReaderTextSelection>? onHide;

  /// 選單的「替換」：用選到的字開一條新的替換規則，要換成的字由使用者填；
  /// 沒給就不顯示，選取跨過插圖或章界時灰掉。
  final ValueChanged<ReaderTextSelection>? onReplace;

  final ValueChanged<ReaderTextSelection>? onAiReplace;

  /// 選單的「書籤」：在選到的字那一句留一個書籤；沒給就不顯示。
  final ValueChanged<ReaderTextSelection>? onBookmark;

  /// 「⋮」裡的「標註」：把選到的字畫上底色或底線；沒給就不顯示，選取
  /// 跨過章界時灰掉。
  final ValueChanged<ReaderTextSelection>? onHighlight;

  /// 「⋮」裡的「朗讀」：從選取開頭那一句的句首開始念
  /// （[ReaderTextSelection.asSpeechStart]）；沒給就不顯示。
  final ValueChanged<ReaderLocation>? onReadAloud;

  /// 「⋮」裡的「分享」：把選到的字交給手機的分享面板；測試換掉它。
  final Future<void> Function(String text) shareText;

  final Color highlightColor;
  final Widget child;

  @override
  State<ReaderTextSelectionLayer> createState() =>
      _ReaderTextSelectionLayerState();
}

class _ReaderTextSelectionLayerState extends State<ReaderTextSelectionLayer>
    with SingleTickerProviderStateMixin {
  static const double _selectionAlpha = 0.35;
  static const String _webSearchUrl = 'https://www.google.com/search?q=';

  /// 手指進到正文區上下緣往裡這麼多就開始自動捲：正文區外面常常只剩頁首
  /// 頁尾那一條，關掉頁首頁尾時幾乎沒有，等手指拖出正文區才捲會捲不動。
  static const double _autoScrollZone = 40;

  // 速度照 Flutter 內建選字（`Scrollable` 的選取與 `EdgeDraggingAutoScroller`）：
  // 推進的距離最多算到這麼多，乘上速度係數就是每秒捲多少。手指在 [_autoScrollZone]
  // 裡從內緣走到正文區邊上，推進的距離從 0 漲到最多。
  static const double _overDragMax = 20;
  static const double _autoScrollVelocityScalar = 30;

  /// 選單要放在字上方時，離正文區頂端至少要有的空間：工具列高加上和字、
  /// 和邊緣的距離（同 [_SelectionToolbarWithMoreState]）。上方放不下時放
  /// 到把手下方，上下都放不下才疊在畫面中間。
  static const double _toolbarHeight = 44;
  static const double _toolbarRoom = _toolbarHeight + 8 * 3;
  static const double _screenPadding = 8;

  /// 選單放在下方時，選單頂端和把手之間的距離：工具列自己再加的
  /// `kToolbarContentDistanceBelow` 扣掉外框的上緣留白。
  static const double _toolbarBelowGap =
      TextSelectionToolbar.kToolbarContentDistanceBelow - _screenPadding;

  final ProcessTextService _processText = DefaultProcessTextService();
  List<ProcessTextAction> _processTextActions = const <ProcessTextAction>[];

  /// 拖動中的那一端（越過另一端時跟著換）。
  SelectionEdge? _dragEdge;

  /// 接住這次拖曳的把手；那一端捲出畫面時把手照樣留著（看不見），拖曳才
  /// 不會中斷。
  SelectionEdge? _draggedHandle;

  /// 拖動中游標的位置（行的中間）與手指的位置，viewport 座標。
  Offset? _dragPoint;
  Offset? _finger;
  double _viewportHeight = 0;

  /// 最近一次畫的選取（自動捲動看能延伸到的範圍的頭尾在不在畫面上）。
  SelectionPaint? _lastPaint;

  /// 每個把手最後畫在哪一行。
  final Map<SelectionEdge, LineBox> _handleBoxes = <SelectionEdge, LineBox>{};

  late final Ticker _autoScroll = createTicker(_onAutoScrollTick);
  Duration _lastTick = Duration.zero;
  bool _scrollInFlight = false;
  bool _autoScrolled = false;

  /// 拖把手時手指上方的放大鏡（Flutter 內建：Android 是 Material 的、iOS
  /// 是 Cupertino 的）。放開就拿掉，不播退場動畫。
  final MagnifierController _magnifier = MagnifierController();
  final ValueNotifier<MagnifierInfo> _magnifierInfo =
      ValueNotifier<MagnifierInfo>(MagnifierInfo.empty);

  /// 拖曳結束時最後一下捲動還沒做完：做完再記閱讀位置。
  bool _settleAfterScroll = false;

  /// 每次拖曳換號；排隊中的捲動只在同一次拖曳還在時才做。
  int _drag = 0;

  @override
  void initState() {
    super.initState();
    widget.selection.addListener(_onSelectionChanged);
    // 與 EditableText 相同：系統可處理文字的 App（翻譯、字典…）只查一次。
    unawaited(
      _processText.queryTextActions().then((actions) {
        if (mounted) setState(() => _processTextActions = actions);
      }),
    );
  }

  @override
  void didUpdateWidget(ReaderTextSelectionLayer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.selection, widget.selection)) {
      oldWidget.selection.removeListener(_onSelectionChanged);
      widget.selection.addListener(_onSelectionChanged);
    }
  }

  @override
  void dispose() {
    widget.selection.removeListener(_onSelectionChanged);
    _autoScroll.dispose();
    _hideMagnifier();
    _magnifierInfo.dispose();
    super.dispose();
  }

  /// 選取被收掉（捲動、蓋紙、跳章、開選單…）時，拖曳與自動捲動一起作廢；
  /// 捲動位置歸收掉它的那一方，不在這裡記。收掉可能發生在建構途中，所以
  /// 不呼叫 setState；選取層照新的狀態重建。
  void _onSelectionChanged() {
    // 選取換了（拖把手、選別的字、收掉）就從第一層開始，子選單不留著。
    widget.selection.submenuOpen.value = false;
    if (widget.selection.selection == null) _resetDrag(settle: false);
  }

  /// 選取或捲動位置變了。
  Listenable get _moves =>
      Listenable.merge(<Listenable>[widget.selection, widget.repaint]);

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      // 正文會畫出這一區，由閱讀頁框架裁切（見 ReaderTextView）。
      clipBehavior: Clip.none,
      children: <Widget>[
        // 反白墊在字的下面，字保持原色；把手與工具列在字的上面。
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              painter: _SelectionPainter(
                boxesOf: () => _lastPaint?.boxes ?? const <LineBox>[],
                color: ReaderTextColors.of(context)
                    .highlightFill(widget.highlightColor, _selectionAlpha),
                repaint: _moves,
              ),
            ),
          ),
        ),
        widget.child,
        LayoutBuilder(
          builder: (context, constraints) {
            _viewportHeight = constraints.maxHeight;
            return ListenableBuilder(
              listenable: _moves,
              builder: (context, _) => _buildSelection(context),
            );
          },
        ),
      ],
    );
  }

  Widget _buildSelection(BuildContext context) {
    final selection = widget.selection.selection;
    if (selection == null) {
      _lastPaint = null;
      return const SizedBox.shrink();
    }
    final paint = _lastPaint = widget.paintFor(selection, _viewportHeight);
    if (paint.boxes.isEmpty && _draggedHandle == null) {
      return const SizedBox.shrink();
    }
    final startBox = paint.startBox;
    final endBox = paint.endBox;
    // 兩端在同一行：觸控框從兩個游標的中點切開（見 [_buildHandle]）。
    final splitAt =
        startBox != null && endBox != null && _sameLine(startBox, endBox)
        ? (startBox.left + endBox.right) / 2
        : null;
    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        for (final (edge, box) in [
          (SelectionEdge.start, startBox),
          (SelectionEdge.end, endBox),
        ])
          if (box != null)
            _buildHandle(_handleBoxes[edge] = box, edge, splitAt: splitAt)
          else if (_draggedHandle == edge && _handleBoxes[edge] != null)
            _buildHandle(
              _handleBoxes[edge]!,
              edge,
              visible: false,
              splitAt: splitAt,
            ),
        if (_dragEdge == null && paint.boxes.isNotEmpty)
          _buildToolbar(context, selection, paint),
      ],
    );
  }

  Widget _buildHandle(
    LineBox box,
    SelectionEdge edge, {
    bool visible = true,
    double? splitAt,
  }) {
    final controls = materialTextSelectionHandleControls;
    final type = edge == SelectionEdge.start
        ? TextSelectionHandleType.left
        : TextSelectionHandleType.right;
    final lineHeight = box.bottom - box.top;
    final caretX = edge == SelectionEdge.start ? box.left : box.right;
    final anchor = controls.getHandleAnchor(type, lineHeight);
    final size = controls.getHandleSize(lineHeight);
    // 把手本體只有 22dp，四周補到最小觸控尺寸。
    final pad = math.max(0.0, (kMinInteractiveDimension - size.width) / 2);
    final visualLeft = caretX - anchor.dx;
    var hitLeft = visualLeft - pad;
    var hitRight = visualLeft + size.width + pad;
    // 選取只有一個字時兩個把手的觸控框會疊在一起（先畫的開頭把手被結
    // 尾把手蓋掉內側）：兩端在同一行時，從兩個游標的中點切開，各自只
    // 收自己那一側的觸控。把手本體不動。
    if (splitAt != null) {
      if (edge == SelectionEdge.start) {
        hitRight = math.min(hitRight, math.max(hitLeft, splitAt));
      } else {
        hitLeft = math.max(hitLeft, math.min(hitRight, splitAt));
      }
    }
    return Positioned(
      key: ValueKey<SelectionEdge>(edge),
      left: hitLeft,
      top: box.bottom - anchor.dy - pad,
      width: hitRight - hitLeft,
      height: size.height + pad * 2,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onPanStart: (details) {
          setState(() {
            _drag += 1;
            _dragEdge = edge;
            _draggedHandle = edge;
            _dragPoint = Offset(caretX, (box.top + box.bottom) / 2);
            _finger = _localOf(details.globalPosition);
            widget.selection.dragging = true;
            widget.selection.submenuOpen.value = false;
          });
          _showMagnifier(box, edge);
        },
        onPanUpdate: _handleDragUpdate,
        onPanEnd: (_) => _endDrag(),
        onPanCancel: _endDrag,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            Positioned(
              left: visualLeft - hitLeft,
              top: pad + anchor.dy,
              child: Opacity(
                opacity: visible ? 1 : 0,
                child: Theme(
                  data: Theme.of(context).copyWith(
                    textSelectionTheme: TextSelectionThemeData(
                      selectionHandleColor: widget.highlightColor,
                    ),
                  ),
                  child: Builder(
                    builder: (context) =>
                        controls.buildHandle(context, type, lineHeight),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Offset? _localOf(Offset global) {
    final box = context.findRenderObject();
    return box is RenderBox && box.hasSize ? box.globalToLocal(global) : null;
  }

  void _handleDragUpdate(DragUpdateDetails details) {
    final point = _dragPoint;
    if (point == null) return;
    _dragPoint = point + details.delta;
    _finger = _localOf(details.globalPosition);
    _applyDrag();
    if (widget.autoScrollBy != null &&
        _overDrag() != 0 &&
        !_autoScroll.isActive) {
      _lastTick = Duration.zero;
      unawaited(_autoScroll.start());
    }
  }

  /// 照目前拖到的位置移動選取的一端。正文自動捲動時手指不動、底下的字在
  /// 動，所以每捲一下也重算；游標夾在正文區裡，拖出上下緣時選到邊緣那一行。
  void _applyDrag() {
    final selection = widget.selection.selection;
    final edge = _dragEdge;
    final point = _dragPoint;
    if (selection == null || edge == null || point == null) return;
    final inside = Offset(
      point.dx,
      point.dy.clamp(0, math.max(0, _viewportHeight - 1)).toDouble(),
    );
    final target = widget.caretAt(selection, inside);
    if (target == null) return;
    final moved = selection.moveEdge(edge, target);
    _dragEdge = moved.edge;
    final changed = !moved.selection.sameSpan(selection);
    if (changed) widget.selection.select(moved.selection);
    final paint = widget.paintFor(moved.selection, _viewportHeight);
    final after = moved.edge == SelectionEdge.start
        ? paint.startBox
        : paint.endBox;
    _showMagnifier(after ?? _handleBoxes[moved.edge], moved.edge);
    if (!changed) return;
    // 震動只在拖動的那一端換到別的行時；同一行裡每過一個字都震太吵。
    final before = _handleBoxes[edge];
    if (before != null && after != null && !_sameLine(before, after)) {
      unawaited(HapticFeedback.selectionClick());
    }
  }

  /// 拿掉放大鏡，不播退場動畫（iOS 的放大鏡自己帶淡出，先歸零）。
  void _hideMagnifier() {
    if (_magnifier.overlayEntry == null) return;
    _magnifier.animationController?.value = 0;
    unawaited(_magnifier.hide());
  }

  /// 照拖動那一端的行框 [box] 與手指的位置擺放大鏡；還沒出現就叫出來
  /// （直接出現，不播進場動畫）。座標換成整個 App 的 Overlay 的，同
  /// Flutter 內建選字。平台沒有內建放大鏡（桌面）時不顯示。
  void _showMagnifier(LineBox? box, SelectionEdge edge) {
    final finger = _finger;
    final layer = context.findRenderObject();
    final overlay = Overlay.maybeOf(
      context,
      rootOverlay: true,
    )?.context.findRenderObject();
    if (box == null ||
        finger == null ||
        layer is! RenderBox ||
        !layer.hasSize ||
        overlay is! RenderBox) {
      return;
    }
    final transform = layer.getTransformTo(overlay);
    Rect toOverlay(Rect rect) => MatrixUtils.transformRect(transform, rect);
    final caretX = edge == SelectionEdge.start ? box.left : box.right;
    _magnifierInfo.value = MagnifierInfo(
      globalGesturePosition: MatrixUtils.transformPoint(transform, finger),
      caretRect: toOverlay(
        Rect.fromLTRB(caretX - 1, box.top, caretX + 1, box.bottom),
      ),
      currentLineBoundaries: toOverlay(
        Rect.fromLTRB(0, box.top, layer.size.width, box.bottom),
      ),
      fieldBounds: toOverlay(Offset.zero & layer.size),
    );
    if (_magnifier.overlayEntry != null) return;
    final magnifier = TextMagnifier.adaptiveMagnifierConfiguration
        .magnifierBuilder(context, _magnifier, _magnifierInfo);
    if (magnifier == null) return;
    unawaited(_magnifier.show(context: context, builder: (_) => magnifier));
  }

  /// 兩個行框是同一行：垂直有重疊。
  static bool _sameLine(LineBox a, LineBox b) =>
      a.top < b.bottom && b.top < a.bottom;

  /// 手指往上緣（負）或下緣（正）推進多少：進到 [_autoScrollZone] 才算，
  /// 到正文區邊上（或拖出去）時是 [_overDragMax]。
  double _overDrag() {
    final finger = _finger;
    if (finger == null) return 0;
    const scale = _overDragMax / _autoScrollZone;
    final up = _autoScrollZone - finger.dy;
    if (up > 0) return -math.min(up * scale, _overDragMax);
    final down = finger.dy - (_viewportHeight - _autoScrollZone);
    if (down > 0) return math.min(down * scale, _overDragMax);
    return 0;
  }

  void _onAutoScrollTick(Duration elapsed) {
    final dt = elapsed - _lastTick;
    _lastTick = elapsed;
    final selection = widget.selection.selection;
    final scrollBy = widget.autoScrollBy;
    final overDrag = _overDrag();
    if (selection == null || scrollBy == null || overDrag == 0) {
      _autoScroll.stop();
      return;
    }
    if (_scrollInFlight) return;
    var delta =
        overDrag *
        _autoScrollVelocityScalar *
        dt.inMicroseconds /
        Duration.microsecondsPerSecond;
    // 捲到能延伸到的範圍的第一行或最後一行整行在畫面上為止，到了就停：
    // 選取到不了更遠的章。
    final room = overDrag < 0 ? _lastPaint?.reachAbove : _lastPaint?.reachBelow;
    if (room != null) {
      if (room <= 0) {
        _autoScroll.stop();
        return;
      }
      delta = overDrag < 0 ? math.max(delta, -room) : math.min(delta, room);
    }
    if (delta == 0) return;
    _scrollInFlight = true;
    final drag = _drag;
    unawaited(
      scrollBy(delta, () => mounted && _drag == drag && _dragEdge != null).then(
        (moved) {
          _scrollInFlight = false;
          if (!mounted) return;
          if (_drag == drag && _dragEdge != null) {
            if (moved) _autoScrolled = true;
            _applyDrag();
          } else if (_settleAfterScroll) {
            _settleAfterScroll = false;
            widget.onAutoScrollEnd?.call();
          }
        },
      ),
    );
  }

  void _resetDrag({required bool settle}) {
    _autoScroll.stop();
    _hideMagnifier();
    _drag += 1;
    _dragEdge = null;
    _draggedHandle = null;
    widget.selection.dragging = false;
    _dragPoint = null;
    _finger = null;
    final scrolled = _autoScrolled;
    _autoScrolled = false;
    if (!settle || !scrolled) return;
    if (_scrollInFlight) {
      _settleAfterScroll = true;
    } else {
      widget.onAutoScrollEnd?.call();
    }
  }

  void _endDrag() {
    if (!mounted) return;
    setState(() => _resetDrag(settle: true));
  }

  Widget _buildToolbar(
    BuildContext context,
    ReaderTextSelection selection,
    SelectionPaint paint,
  ) {
    final boxes = paint.boxes;
    final left = boxes.map((box) => box.left).reduce(math.min);
    final right = boxes.map((box) => box.right).reduce(math.max);
    final centerX = (left + right) / 2;
    final last = boxes.last;
    final handleHeight = materialTextSelectionHandleControls
        .getHandleSize(last.bottom - last.top)
        .height;
    // 選取跨出畫面時，選單放在看得到的那一段上：開頭在畫面上方外面時
    // （startBox 是 null）不再把上方撐到有空間，改放到把手下方；上下都
    // 放不下時疊在畫面中間，不蓋住開頭那一行。
    final belowY = last.bottom + (paint.endBox == null ? 0 : handleHeight);
    final fitsAbove = boxes.first.top >= _toolbarRoom;
    final fitsBelow =
        belowY + _toolbarBelowGap + _toolbarHeight <=
        _viewportHeight - _screenPadding;
    final primary = Offset(
      centerX,
      fitsAbove || fitsBelow
          ? boxes.first.top
          : math.max(_toolbarRoom, _viewportHeight / 2 + _toolbarRoom / 2),
    );
    final secondary = Offset(centerX, belowY);
    // 跨過插圖時寫不成一條規則（插圖會被一起藏掉），「隱藏」「替換」「AI
    // 找替換規則」灰掉；跨章時規則與標註都只能記在一章裡，連「標註」也灰掉。
    final crossesChapter = selection.crossesChapter;
    final rulesAllowed = !selection.crossesIllustration && !crossesChapter;
    final word = rulesAllowed ? selection.text.trim() : '';
    final items = <ContextMenuButtonItem>[
      ContextMenuButtonItem(
        label: '複製',
        onPressed: () => unawaited(_copy(selection)),
      ),
      ContextMenuButtonItem(
        label: '搜尋',
        onPressed: () => unawaited(_webSearch(selection)),
      ),
      if (widget.onHide case final onHide?)
        ContextMenuButtonItem(
          label: '隱藏',
          onPressed: rulesAllowed
              ? () {
                  widget.selection.clear();
                  onHide(selection);
                }
              : null,
        ),
      if (widget.onReplace case final onReplace?)
        ContextMenuButtonItem(
          label: '替換',
          onPressed: rulesAllowed
              ? () {
                  widget.selection.clear();
                  onReplace(selection);
                }
              : null,
        ),
      if (widget.onBookmark case final onBookmark?)
        ContextMenuButtonItem(
          label: '書籤',
          onPressed: () {
            widget.selection.clear();
            onBookmark(selection);
          },
        ),
    ];
    // 「⋮」裡：夜讀的動作在前，系統能處理文字的 App 在後。
    final moreItems = <ContextMenuButtonItem>[
      if (widget.onReadAloud case final onReadAloud?)
        ContextMenuButtonItem(
          label: '朗讀',
          onPressed: () {
            widget.selection.clear();
            onReadAloud(selection.asSpeechStart);
          },
        ),
      if (widget.onHighlight case final onHighlight?)
        ContextMenuButtonItem(
          label: '標註',
          onPressed: crossesChapter
              ? null
              : () {
                  widget.selection.clear();
                  onHighlight(selection);
                },
        ),
      if (widget.onAiReplace case final onAiReplace?)
        ContextMenuButtonItem(
          label: aiReplaceRuleTitle,
          onPressed: rulesAllowed
              ? () {
                  widget.selection.clear();
                  onAiReplace(selection);
                }
              : null,
        ),
      if (context.read<SettingsProvider?>() case final settings?)
        ContextMenuButtonItem(
          label: '加入雷點',
          onPressed: word.isNotEmpty && !word.contains('\n')
              ? () {
                  widget.selection.clear();
                  unawaited(_addMineWord(settings, word));
                }
              : null,
        ),
      ContextMenuButtonItem(
        label: '分享',
        onPressed: () => unawaited(_share(selection)),
      ),
      for (final action in _processTextActions)
        ContextMenuButtonItem(
          label: action.label,
          onPressed: () => _processTextAction(selection, action),
        ),
    ];
    final anchors = TextSelectionToolbarAnchors(
      primaryAnchor: primary,
      secondaryAnchor: secondary,
    );
    // 工具列以父層為座標系；正文區不在螢幕頂端，狀態列 padding 不適用。
    return MediaQuery.removePadding(
      context: context,
      removeTop: true,
      removeBottom: true,
      child: _SelectionToolbarWithMore(
        // 選了別的字就從收起的樣子開始。
        key: ValueKey((
          selection.start.blocks.chapterIndex,
          selection.start.offset,
          selection.end.blocks.chapterIndex,
          selection.end.offset,
        )),
        anchors: anchors,
        items: items,
        moreItems: moreItems,
        open: widget.selection.submenuOpen,
      ),
    );
  }

  Future<void> _addMineWord(SettingsProvider settings, String word) async {
    try {
      final added = await settings.changeMineWord(word);
      if (!mounted) return;
      if (!added) {
        AppNotice.of(context).show('已在雷點清單中');
        return;
      }
      UndoNotice().show(
        context,
        message: (_) => '已加入雷點',
        undo: () async {
          await settings.changeMineWord('', original: word);
        },
      );
    } catch (_) {
      if (mounted) AppNotice.of(context).show('雷點清單儲存失敗');
    }
  }

  void _processTextAction(
    ReaderTextSelection selection,
    ProcessTextAction action,
  ) {
    final text = withSingleLineBreaks(selection.text);
    widget.selection.clear();
    // 正文唯讀；對方 App 回傳的文字不需要，結果要等使用者從對方 App 返回
    // 才完成，所以不等待。
    unawaited(
      _processText
          .processTextAction(action.id, text, true)
          .then<void>(
            (_) {},
            onError: (Object error, StackTrace stackTrace) => AppLog.e(
              '文字處理動作失敗: ${action.label}',
              error: error,
              stackTrace: stackTrace,
            ),
          ),
    );
  }

  /// 複製與分享給其他 App 時段落之間只換一行；搜尋時換成空格。
  Future<void> _copy(ReaderTextSelection selection) async {
    final text = withSingleLineBreaks(selection.text);
    widget.selection.clear();
    await Clipboard.setData(ClipboardData(text: text));
  }

  Future<void> _share(ReaderTextSelection selection) async {
    final text = withSingleLineBreaks(selection.text);
    widget.selection.clear();
    try {
      await widget.shareText(text);
    } catch (error, stackTrace) {
      final message = failureMessage('分享選到的字', error, stackTrace);
      if (mounted) {
        AppNotice.maybeOf(context)?.show(message);
      }
    }
  }

  Future<void> _webSearch(ReaderTextSelection selection) async {
    final query = Uri.encodeQueryComponent(
      selection.text.trim().replaceAll(RegExp(r'\n+'), ' '),
    );
    widget.selection.clear();
    await launchExternalUrlWithFeedback(context, '$_webSearchUrl$query');
  }
}

/// 有「⋮」的選單：列上固定只有 [items]，[moreItems]（「朗讀」「標註」
/// 「AI 找替換規則」「加入雷點」「分享」與系統能處理文字的 App）一律收在「⋮」裡，按下展開成直式選單、
/// 左上（選單在字上方時是左下）的返回鍵收回。對方 App 的名稱由它自己決定，
/// 會混進簡體字，所以不和自己的按鈕並排；「朗讀」「標註」「分享」不常用，
/// 收起來讓列上放得下。
///
/// Flutter 的 [TextSelectionToolbar] 只在寬度放不下時才把按鈕收進「⋮」，
/// 指定不了哪些收起來；這裡照它的樣子（外框、按鈕、位置、展開的時間與
/// 展開後靠尾端對齊）自己排。一排放不下時整排縮小，App 多到放不下時清單
/// 捲動，按鈕都按得到。
class _SelectionToolbarWithMore extends StatefulWidget {
  const _SelectionToolbarWithMore({
    super.key,
    required this.anchors,
    required this.items,
    required this.moreItems,
    required this.open,
  });

  final TextSelectionToolbarAnchors anchors;
  final List<ContextMenuButtonItem> items;
  final List<ContextMenuButtonItem> moreItems;

  /// 「⋮」子選單開著沒；返回鍵看同一個狀態先收回它。
  final ValueNotifier<bool> open;

  @override
  State<_SelectionToolbarWithMore> createState() =>
      _SelectionToolbarWithMoreState();
}

class _SelectionToolbarWithMoreState extends State<_SelectionToolbarWithMore> {
  // 以下照 Flutter 的 TextSelectionToolbar：工具列高、和選取的距離、離螢幕
  // 邊的距離與展開的時間。
  static const double _toolbarHeight = 44;
  static const double _contentDistance = 8;
  static const double _screenPadding = 8;

  final GlobalKey _toolbarKey = GlobalKey();
  bool _open = false;

  /// 收起時工具列的寬度：展開後的選單比它窄時靠尾端對齊，「⋮」那一側
  /// 不動（Flutter 的 `_TextSelectionToolbarTrailingEdgeAlign`）。
  double? _closedWidth;

  @override
  void initState() {
    super.initState();
    _open = widget.open.value;
    widget.open.addListener(_onOpenChanged);
  }

  @override
  void didUpdateWidget(covariant _SelectionToolbarWithMore oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.open, widget.open)) return;
    oldWidget.open.removeListener(_onOpenChanged);
    _open = widget.open.value;
    widget.open.addListener(_onOpenChanged);
  }

  @override
  void dispose() {
    widget.open.removeListener(_onOpenChanged);
    super.dispose();
  }

  void _onOpenChanged() {
    if (!mounted) return;
    final open = widget.open.value;
    if (open == _open) return;
    setState(() {
      _closedWidth = open ? _toolbarKey.currentContext?.size?.width : null;
      _open = open;
    });
  }

  void _toggle() {
    widget.open.value = !widget.open.value;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) => _build(context, constraints.maxHeight),
  );

  Widget _build(BuildContext context, double maxHeight) {
    final localizations = MaterialLocalizations.of(context);
    final font = Theme.of(context).primaryTextTheme.labelLarge;
    final labelFont = TextStyle(
      fontFamily: font?.fontFamily,
      fontFamilyFallback: font?.fontFamilyFallback,
    );
    final above =
        widget.anchors.primaryAnchor - const Offset(0, _contentDistance);
    final below =
        (widget.anchors.secondaryAnchor ?? widget.anchors.primaryAnchor) +
        const Offset(0, TextSelectionToolbar.kToolbarContentDistanceBelow);
    final paddingAbove = MediaQuery.paddingOf(context).top + _screenPadding;
    final fitsAbove =
        _toolbarHeight <= above.dy - _contentDistance - paddingAbove;
    final local = Offset(_screenPadding, paddingAbove);

    final toggle = IconButton(
      icon: Icon(_open ? Icons.arrow_back : Icons.more_vert),
      tooltip: _open
          ? localizations.backButtonTooltip
          : localizations.moreButtonTooltip,
      onPressed: _toggle,
    );
    // 工具列能用的高度：在字上方時位置最高到頂（選單比上方的空間高就蓋過
    // 選到的字），在字下方時從選取下緣到底。
    final area = maxHeight - paddingAbove - _screenPadding;
    final menuMaxHeight = math.max(
      _toolbarHeight,
      fitsAbove ? area : area - (below.dy - local.dy),
    );
    final Widget content;
    if (_open) {
      final menu = [
        for (final item in widget.moreItems)
          TextSelectionToolbarTextButton(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            alignment: AlignmentDirectional.centerStart,
            onPressed: item.onPressed,
            child: UiText(
              AdaptiveTextSelectionToolbar.getButtonLabel(context, item),
              style: labelFont,
            ),
          ),
      ];
      final back = Align(
        alignment: AlignmentDirectional.centerStart,
        child: toggle,
      );
      // App 多到放不下時清單捲動，返回鍵固定在「⋮」原本那一排；和
      // Flutter 一樣，選單在字上方時往上展開。
      final list = Flexible(
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: menu,
          ),
        ),
      );
      content = ConstrainedBox(
        constraints: BoxConstraints(maxHeight: menuMaxHeight),
        child: IntrinsicWidth(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: fitsAbove ? [list, back] : [back, list],
          ),
        ),
      );
    } else {
      final count = widget.items.length + 1;
      // 窄視窗或系統字級放大到一排放不下時整排等比縮小，每個按鈕都還按得到。
      content = SizedBox(
        height: _toolbarHeight,
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              for (var i = 0; i < widget.items.length; i++)
                TextSelectionToolbarTextButton(
                  padding: TextSelectionToolbarTextButton.getPadding(i, count),
                  onPressed: widget.items[i].onPressed,
                  child: UiText(
                    AdaptiveTextSelectionToolbar.getButtonLabel(
                      context,
                      widget.items[i],
                    ),
                    style: labelFont,
                  ),
                ),
              toggle,
            ],
          ),
        ),
      );
    }
    final toolbar = Material(
      key: _toolbarKey,
      borderRadius: const BorderRadius.all(Radius.circular(_toolbarHeight / 2)),
      clipBehavior: Clip.antiAlias,
      color: Theme.of(context).colorScheme.surface,
      elevation: 1,
      type: MaterialType.card,
      child: content,
    );

    final sized = switch (_closedWidth) {
      final width? => ConstrainedBox(
        constraints: BoxConstraints(minWidth: width),
        child: Align(
          alignment: AlignmentDirectional.centerEnd,
          widthFactor: 1,
          heightFactor: 1,
          child: toolbar,
        ),
      ),
      null => toolbar,
    };

    return Padding(
      padding: EdgeInsets.fromLTRB(
        _screenPadding,
        paddingAbove,
        _screenPadding,
        _screenPadding,
      ),
      child: CustomSingleChildLayout(
        delegate: TextSelectionToolbarLayoutDelegate(
          anchorAbove: above - local,
          anchorBelow: below - local,
          fitsAbove: fitsAbove,
        ),
        // 關閉動畫時直接換：[AnimatedSize] 的時間是零時，排版途中就要求再排一次。
        child: MediaQuery.disableAnimationsOf(context)
            ? sized
            : AnimatedSize(
                duration: AppMotion.selectionMenuExpand,
                curve: AppMotion.menuCurve,
                child: sized,
              ),
      ),
    );
  }
}

final class _SelectionPainter extends CustomPainter {
  const _SelectionPainter({
    required this.boxesOf,
    required this.color,
    required super.repaint,
  });

  /// 這一幀的行框：建置時算好，畫的時候才取。
  final List<LineBox> Function() boxesOf;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    // 跨出正文可視區的行框不畫進上下邊距與頁尾；把手另外畫，不受影響。
    canvas.clipRect(Offset.zero & size);
    final paint = Paint()..color = color;
    for (final box in boxesOf()) {
      canvas.drawRect(
        Rect.fromLTRB(box.left, box.top, box.right, box.bottom),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_SelectionPainter oldDelegate) => true;
}
