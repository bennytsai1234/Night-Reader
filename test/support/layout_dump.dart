// 拍畫面時順便輸出畫面上每個元件的實際位置與樣式，給設計語言盤點對照程式裡
// 的值、設計文件寫的值，並檢查按鈕大小與間距有沒有照規範。
//
// 用法：`writeLayoutDump(tester, '<名稱>')` 寫出 [screenshotDir] 的
// `<名稱>.json`，放在同名 PNG 旁邊；`app_screens_test.dart` 每拍一張就呼叫一次，
// 網站的畫面不輸出。
//
// 檔案格式（座標與尺寸都是邏輯像素，原點在螢幕左上角，矩形是 [左, 上, 寬, 高]）：
//
//   meta   這張畫面的環境：scenario（情境名）、mode、style、pureBlack（由呼叫端
//          給）、size（邏輯寬高）、devicePixelRatio、textScaler（字級倍率）、
//          brightness（畫面實際用的深淺）、padding（系統區的上下左右）、counts
//          （每種節點各幾筆）、limits（這份數據看不到什麼）。
//   nodes  畫面上看得見的元件（沒有值的欄位不寫），依元件樹的順序（大致是由底往上畫）。跳過
//          Offstage、尺寸為 0、整個在螢幕或捲動範圍外、透明度 0 的。
//          共同欄位：kind、rect；opacity（祖先的透明度乘積，小於 1 才有）；
//          clip（元件超出所在的捲動或裁切範圍時，被框住的那一塊，才有）；
//          src（最近一個在 lib/ 建立的 widget 的「檔案:行號」）與 srcWidget（那個
//          widget 的型別）；拿不到 src 時改記 via（往上 6 層的 widget 型別，由近到遠）。
//
//   kind=text      文字（RenderParagraph、輸入框）：text（前 60 字）、fontSize、
//                  scaledFontSize（乘上字級倍率後）、fontWeight（100~900）、
//                  letterSpacing、height、color（#AARRGGBB）、fontFamily、
//                  fontStyle、decoration、maxLines；一段文字裡樣式不只一種時，
//                  runs 列出每一種樣式的第一段（最多 6 種）。field=true 是輸入框。
//   kind=icon      圖示字型（Material Icons 等）：codePoint、size、color、family。
//   kind=box       底色與框（DecoratedBox、Container 的底色、ColoredBox）：color、
//                  radius（四角一樣是一個數字，不同是 [左上, 右上, 右下, 左下]）、
//                  shape（circle、stadium 等，矩形不寫）、border（每邊的寬、色、
//                  樣式，四邊一樣時是 {width, color}）、shadows、gradient、image
//                  （有背景圖）、position（foreground 才寫）。
//   kind=material  Material／PhysicalModel 畫出的底：color、shadowColor、elevation、
//                  radius、shape、border（形狀的框線）。
//   kind=clip      有開的圓角、橢圓、路徑裁切（ClipRRect、ClipOval、ClipPath）：
//                  shape、radius、behavior；一般的矩形裁切（捲動區）不記。
//   kind=image     圖片（RawImage）：只有位置與大小。
//   kind=custom    CustomPaint：painter（畫的人的型別）。畫在裡面的內容（例如閱讀器
//                  的正文）這份數據看不到。
//   kind=backdropFilter  BackdropFilter（玻璃）：只記它佔的位置與 filter 的型別。
//   kind=tappable  可點的：從語意樹取，rect 是語意節點的範圍（可點範圍，不是
//                  畫出來的大小，畫出來的大小看同位置的 box／icon／text）。label、
//                  value、hint、tooltip、actions（tap、longPress）、flags（語意旗標）。
//
// 看不到的：玻璃的模糊、元件之間的遮擋、CustomPaint 自己畫的內容、
// 圖片的內容；框的顏色是元件設定的顏色，不是畫面上混出來的顏色。
//
// 位置來自 flutter test 預設開的「記下 widget 在哪裡建立」；沒開時全部改記 via。

import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';

import 'screenshot.dart';
import 'tap_reach.dart';

/// 把目前畫面的元件數據寫成 [dir]（預設 [screenshotDir]）裡的 `<name>.json`，
/// [meta] 併進 JSON 的 `meta`。回傳檔案。
Future<File> writeLayoutDump(
  WidgetTester tester,
  String name, {
  Map<String, Object?> meta = const {},
  Directory? dir,
}) async {
  // 語意樹要先打開、排一格才有；拍完就關，不影響情境本身的進行。
  final handle = tester.ensureSemantics();
  final _Collector collector;
  try {
    await tester.pump();
    collector = _Collector(tester)..collect();
  } finally {
    handle.dispose();
  }
  final folder = dir ?? screenshotDir;
  folder.createSync(recursive: true);
  final file = File('${folder.path}${Platform.pathSeparator}$name.json');
  final header = <String, Object?>{
    ...collector.meta(),
    ...meta,
    'counts': collector.counts,
    'limits': _limits,
  };
  final out = StringBuffer('{\n"meta": ${jsonEncode(header)},\n"nodes": [\n')
    ..writeAll(collector.nodes.map(jsonEncode), ',\n')
    ..write('\n]\n}\n');
  file.writeAsStringSync(out.toString());
  return file;
}

/// 畫面上一處看不完、疊在一起或太小按不到的地方。
typedef LayoutFault = ({String problem, String what, String where});

/// 目前畫面上切掉的字、疊在一起的字，與按得到的範圍不到 [minTapTarget] 的
/// 按鈕。只看這一刻露在螢幕上的；捲動範圍外的先捲過去，或把畫面拉長再看。
///
/// - 切字：字比自己的框高、超過行數，或被不能捲動的外框、螢幕邊裁掉。可以
///   左右拖動看完的（`DragOverflowText`）不算；但有底色的膠囊裡只差不到一個字
///   的要算，看起來是最後一個字缺一截，不像還能拖。
/// - 疊字：兩段字畫在同一處，中間也沒有實色的底隔開。捲動的內容與浮在上面
///   的頁首、分頁列不互相比。
/// - 按鈕：語意範圍不夠大時再實際問點擊落在哪裡，`HitSlop` 補出來的算數。
Future<List<LayoutFault>> layoutFaults(WidgetTester tester) async {
  final handle = tester.ensureSemantics();
  try {
    await tester.pump();
    final collector = _Collector(tester)..collect();
    return collector.faults();
  } finally {
    handle.dispose();
  }
}

/// 每個可點的地方至少這麼大（`docs/design/components.md`）。
const minTapTarget = 44.0;

/// 字放不下時照設計收在「…」的地方。
const _ellipsisAllowed = [
  'lib/features/bookshelf/widgets/bookshelf_book_tiles.dart',
  'lib/shared/widgets/book/chapter_scrollbar.dart',
];

/// 照設計就不到 [minTapTarget]、旁邊也沒有空白可以補的地方，與它至少多大。
const _smallAllowed = {
  // 選單最上面那一排排序捷徑，和底下的選項緊接著。
  'lib/features/bookshelf/widgets/bookshelf_menu_shortcuts.dart': 40.0,
};

/// 畫出來的一段字。[clip] 是這一刻看得到的那一塊；[hold] 是不捲動就看不到
/// 外面的那一塊，字要整個在裡面。
class _PaintedText {
  _PaintedText({
    required this.box,
    required this.text,
    required this.rect,
    required this.clip,
    required this.hold,
    required this.scroller,
    required this.dragWidth,
    required this.order,
    required this.fontSize,
    required this.lineHeight,
    required this.where,
  });

  final RenderBox box;
  final String text;
  final Rect rect;
  final Rect clip;
  final Rect hold;
  final RenderObject? scroller;

  /// 見 [_Collector._pillDragWidth]；不是那種字時是 null。
  final double? dragWidth;
  final int order;
  final double fontSize;
  final double lineHeight;
  final String where;

  /// 每一行字實際佔的範圍（螢幕座標）。
  late final List<Rect> lines = switch (box) {
    final RenderParagraph p => [
      for (final line in p.getBoxesForSelection(
        TextSelection(baseOffset: 0, extentOffset: p.text.toPlainText().length),
      ))
        // 換行處的空白會掛到框外，看不見，不算字。
        MatrixUtils.transformRect(
          p.getTransformTo(null),
          line.toRect().intersect(
            Rect.fromLTRB(
              0,
              double.negativeInfinity,
              p.size.width,
              double.infinity,
            ),
          ),
        ),
    ],
    _ => [rect],
  };
}

const _limits = [
  '玻璃的模糊與元件之間的遮擋看不出來',
  'CustomPaint 自己畫的內容（含閱讀器正文）只有位置',
  'color 是元件設定的顏色，不是畫面混出來的顏色',
  'tappable 的 rect 是語意範圍，不是畫出來的大小',
];

String _hex(Color c) =>
    '#${c.toARGB32().toRadixString(16).padLeft(8, '0').toUpperCase()}';

double? _n(double v) => v.isFinite ? double.parse(v.toStringAsFixed(2)) : null;

List<double?> _rectList(Rect r) => [
  _n(r.left),
  _n(r.top),
  _n(r.width),
  _n(r.height),
];

class _Collector {
  _Collector(this.tester) : _root = _projectRoot();

  final WidgetTester tester;
  final String _root;
  final nodes = <Map<String, Object?>>[];
  final counts = <String, int>{};
  final _path = <Element>[];
  final _creation = <Element, String?>{};
  final _owners = <SemanticsNode, Element>{};
  final _ownerClips = <Element, Rect>{};
  final _texts = <_PaintedText>[];
  final _covers = <({Rect rect, int order})>[];
  final _targets = <({Element owner, String label, Rect rect, String where})>[];
  var _order = 0;
  late final Rect _screen;
  late final double _ratio;

  static String _projectRoot() =>
      Directory.current.absolute.path.replaceAll('\\', '/').toLowerCase();

  Map<String, Object?> meta() {
    final context = _anyContext();
    final padding = tester.view.padding;
    return {
      'size': [_n(_screen.width), _n(_screen.height)],
      'devicePixelRatio': _ratio,
      'textScaler': context == null
          ? null
          : _n(MediaQuery.textScalerOf(context).scale(100) / 100),
      'brightness': context == null ? null : Theme.of(context).brightness.name,
      'padding': {
        'top': _n(padding.top / _ratio),
        'bottom': _n(padding.bottom / _ratio),
        'left': _n(padding.left / _ratio),
        'right': _n(padding.right / _ratio),
      },
    };
  }

  BuildContext? _anyContext() {
    final navigators = find.byType(Navigator).evaluate();
    return navigators.isEmpty ? null : navigators.first;
  }

  void collect() {
    _ratio = tester.view.devicePixelRatio;
    _screen = Offset.zero & (tester.view.physicalSize / _ratio);
    final root = tester.binding.rootElement;
    if (root != null) _visit(root, _screen, _screen, null, 1);
    visitTappables(tester, _addTappable);
  }

  void _add(Map<String, Object?> node) {
    final kind = node['kind']! as String;
    counts[kind] = (counts[kind] ?? 0) + 1;
    nodes.add(node);
  }

  // ---- 元件樹 ----

  /// [hold] 與 [scroller] 見 [_PaintedText]。
  void _visit(
    Element element,
    Rect clip,
    Rect hold,
    RenderObject? scroller,
    double opacity,
  ) {
    _path.add(element);
    try {
      var childClip = clip;
      var childHold = hold;
      var childScroller = scroller;
      var childOpacity = opacity;
      if (element is RenderObjectElement) {
        final ro = element.renderObject;
        if (ro is RenderOffstage && ro.offstage) return;
        final alpha = switch (ro) {
          final RenderOpacity o => o.opacity,
          final RenderAnimatedOpacity o => o.opacity.value,
          _ => 1.0,
        };
        if (alpha <= 0) return;
        // 只佔位、不畫出來的（`Visibility.maintain`）。
        // 那個畫面物件是框架私有的，只能照名稱認。
        if ('${ro.runtimeType}' == '_RenderVisibility' &&
            // ignore: avoid_dynamic_calls
            !((ro as dynamic).visible as bool)) {
          return;
        }
        childOpacity *= alpha;
        final semantics = ro.debugSemantics;
        if (semantics != null) {
          _owners[semantics] = element;
          _ownerClips[element] = clip;
        }
        if (ro is RenderBox && ro.hasSize && ro.attached) {
          final rect = _rect(ro);
          if (rect != null) {
            _emit(element, ro, rect, clip, childOpacity);
            _measure(ro, rect, clip, hold, scroller, childOpacity);
            final own = _clipOf(ro, rect);
            if (own != null) {
              childClip = childClip.intersect(own);
              childHold = childHold.intersect(own);
            }
            switch (_scrollAxis(ro)) {
              case Axis.vertical:
                childScroller = ro;
                childHold = Rect.fromLTRB(
                  math.max(hold.left, rect.left),
                  double.negativeInfinity,
                  math.min(hold.right, rect.right),
                  double.infinity,
                );
              case Axis.horizontal:
                childHold = Rect.fromLTRB(
                  double.negativeInfinity,
                  math.max(hold.top, rect.top),
                  double.infinity,
                  math.min(hold.bottom, rect.bottom),
                );
              case null:
            }
          }
        }
      }
      // 沒有交集就整棵不看：看不見的子樹不可能有看得見的元件。
      if (childClip.isEmpty) return;
      // ignore: invalid_use_of_protected_member
      element.debugVisitOnstageChildren(
        (child) =>
            _visit(child, childClip, childHold, childScroller, childOpacity),
      );
    } finally {
      _path.removeLast();
    }
  }

  /// 捲動範圍捲的方向；不是捲動範圍就是 null。`SingleChildScrollView` 的畫面
  /// 物件是框架私有的，只能照名稱讀它的方向。
  Axis? _scrollAxis(RenderBox ro) => switch (ro) {
    final RenderViewportBase v => v.axis,
    RenderAbstractViewport() => axisDirectionToAxis(
      // ignore: avoid_dynamic_calls
      (ro as dynamic).axisDirection as AxisDirection,
    ),
    _ => null,
  };

  // ---- 切字、疊字與按鈕大小 ----

  void _measure(
    RenderBox ro,
    Rect rect,
    Rect clip,
    Rect hold,
    RenderObject? scroller,
    double opacity,
  ) {
    if (!rect.overlaps(clip)) return;
    final order = _order++;
    if (opacity > 0.95 && _isSolid(ro)) {
      _covers.add((rect: rect.intersect(clip), order: order));
      return;
    }
    final (InlineSpan? span, TextScaler scaler) = switch (ro) {
      final RenderParagraph p => (p.text, p.textScaler),
      final RenderEditable e => (e.text, e.textScaler),
      _ => (null, TextScaler.noScaling),
    };
    final text = span?.toPlainText() ?? '';
    if (span == null || text.trim().isEmpty) return;
    TextStyle? style;
    span.visitChildren((child) {
      style = child.style ?? span.style;
      return style?.fontSize == null;
    });
    style ??= span.style;
    if ((style?.color?.a ?? 1) == 0) return;
    final fontSize = scaler.scale(style?.fontSize ?? 14);
    _texts.add(
      _PaintedText(
        box: ro,
        text: _isPrivateUse(text.runes.first)
            ? '圖示 U+${text.runes.first.toRadixString(16)}'
            : _clip(text, 24),
        rect: rect,
        clip: clip,
        hold: hold,
        scroller: scroller,
        dragWidth: _pillDragWidth(),
        order: order,
        fontSize: fontSize,
        lineHeight: fontSize * (style?.height ?? 1.2),
        where: _whereText(),
      ),
    );
  }

  bool _isSolid(RenderBox ro) {
    final color = switch (ro) {
      final RenderDecoratedBox d => switch (d.decoration) {
        final BoxDecoration b => b.color,
        final ShapeDecoration s => s.color,
        _ => null,
      },
      final RenderPhysicalModel m => m.color,
      final RenderPhysicalShape s => s.color,
      _ =>
        _path.last.widget is ColoredBox
            ? (_path.last.widget as ColoredBox).color
            : null,
    };
    return color != null && color.a > 0.95;
  }

  /// 現在這段字是有底色的膠囊裡可拖的那一行（`DragOverflowText`）時，那一行
  /// 露出多寬。
  double? _pillDragWidth() {
    double? width;
    var draggable = false;
    for (final element in _path.reversed) {
      if (element.widget is DragOverflowText) draggable = true;
      final ro = element is RenderObjectElement ? element.renderObject : null;
      if (ro is! RenderBox) continue;
      if (!draggable && _scrollAxis(ro) == Axis.horizontal) {
        width = _rect(ro)?.width;
      } else if (ro is RenderDecoratedBox) {
        final decoration = ro.decoration;
        final pill =
            decoration is BoxDecoration &&
            decoration.color != null &&
            (decoration.borderRadius?.resolve(TextDirection.ltr).topLeft.y ??
                    0) >=
                ro.size.height / 2;
        return draggable && pill ? width : null;
      }
    }
    return null;
  }

  /// 用到這段字的地方；共用的文字元件自己建的那幾層跳過。
  String _whereText() {
    for (final element in _path.reversed) {
      final src = _creationOf(element);
      if (src != null && !src.startsWith('lib/shared/widgets/text/')) {
        return src;
      }
    }
    return '${_where()['src'] ?? _where()['via']}';
  }

  List<LayoutFault> faults() => [
    for (final text in _texts) ?_cut(text),
    ..._overlaps(),
    for (final target in _targets) ?_small(target),
  ];

  LayoutFault? _cut(_PaintedText t) {
    LayoutFault fault(String how) =>
        (problem: '切字', what: '「${t.text}」$how', where: t.where);
    final lines = t.lines;
    // 行高比字高多出來的上下留白被裁到不算；真的字型的字框（字型自己的升降部）
    // 比行高還高，多出來的那一截同樣是空白。
    final glyphBox = lines.fold(t.lineHeight, (h, l) => math.max(h, l.height));
    final slack = math.max(1.0, (glyphBox - t.fontSize) / 2);
    switch (t.box) {
      case final RenderParagraph p:
        // 只允許規則下方帶刪除線的那一句用省略號，點進去看全部。
        final removalSample =
            p.maxLines == 1 &&
            p.overflow == TextOverflow.ellipsis &&
            p.text.style?.decoration == TextDecoration.lineThrough &&
            t.where.startsWith(
              'lib/features/replace_rule/ai_replace_rule_suggestion_view.dart',
            );
        if (p.didExceedMaxLines &&
            !removalSample &&
            !_ellipsisAllowed.any(t.where.startsWith) &&
            !_fitsInRealFont(p)) {
          return fault('超過 ${p.maxLines} 行');
        }
        final wide = p.textSize.width - p.size.width;
        if (wide > 1) return fault('寬度少 ${wide.toStringAsFixed(1)}');
        final lost = p.textSize.height - p.size.height;
        if (lost > slack) return fault('高度少 ${lost.toStringAsFixed(1)}');
      case final RenderEditable e:
        final lost = e.preferredLineHeight - e.size.height;
        if (lost > slack) return fault('高度少 ${lost.toStringAsFixed(1)}');
    }
    if (lines.isEmpty) return null;
    final area = lines.reduce((a, b) => a.expandToInclude(b));
    final over = {
      '左邊': t.hold.left - area.left,
      '上面': t.hold.top - area.top - slack,
      '右邊': area.right - t.hold.right,
      '下面': area.bottom - t.hold.bottom - slack,
    };
    for (final MapEntry(key: side, value: lost) in over.entries) {
      if (lost > 1) return fault('$side被裁掉 ${lost.toStringAsFixed(1)}');
    }
    if (t.dragWidth case final width?) {
      final hidden = area.width - width;
      if (hidden > 1 && hidden < t.fontSize - 1) {
        return fault('最後一個字少 ${hidden.toStringAsFixed(1)}');
      }
    }
    return null;
  }

  /// 測試預設字型的英數和中文一樣寬，實際不到一半（網址平均 0.46 個字寬）：
  /// 一般字級的網址提示在手機上放得下，在這裡卻超出一行。只看一般字級的單行
  /// 字，英數照 0.52 個字寬重算。
  bool _fitsInRealFont(RenderParagraph p) {
    if (p.maxLines != 1 || p.textScaler.scale(1) > 1) return false;
    final text = p.text;
    if (text is! TextSpan || text.children?.isNotEmpty == true) return false;
    final size = text.style?.fontSize;
    if (size == null) return false;
    final ems = text.toPlainText().runes.fold(
      0.0,
      (sum, rune) => sum + (rune < 0x80 ? 0.52 : 1),
    );
    return ems * size <= p.size.width;
  }

  Iterable<LayoutFault> _overlaps() sync* {
    for (var i = 0; i < _texts.length; i++) {
      final a = _texts[i];
      for (var j = i + 1; j < _texts.length; j++) {
        final b = _texts[j];
        if (a.scroller != b.scroller || !a.rect.overlaps(b.rect)) continue;
        for (final (one, other) in [
          for (final one in a.lines)
            for (final other in b.lines) (one, other),
        ]) {
          final shared = one
              .intersect(other)
              .intersect(a.clip)
              .intersect(b.clip);
          final deep = math.min(a.fontSize, b.fontSize) / 4;
          if (shared.width <= 2 || shared.height <= deep) continue;
          final hidden = _covers.any(
            (cover) =>
                cover.order > a.order &&
                cover.order < b.order &&
                cover.rect.inflate(0.5).contains(shared.center),
          );
          if (hidden) continue;
          yield (
            problem: '疊字',
            what:
                '「${a.text}」和「${b.text}」疊了 '
                '${shared.width.toStringAsFixed(1)}×'
                '${shared.height.toStringAsFixed(1)}',
            where: '${a.where}、${b.where}',
          );
          break;
        }
      }
    }
  }

  LayoutFault? _small(
    ({Element owner, String label, Rect rect, String where}) target,
  ) {
    final rect = target.rect;
    const least = minTapTarget - 0.5;
    if (rect.width >= least && rect.height >= least) return null;
    final clip = (_ownerClips[target.owner] ?? _screen).intersect(_screen);
    final object = target.owner.renderObject;
    if (object is! RenderBox) return null;
    final whole = _rect(object);
    // 捲到一半只露出一截的，露出來的那一截本來就小；剛好貼著邊的照量。
    final seen = clip.inflate(0.5);
    if (whole == null ||
        whole.left < seen.left ||
        whole.top < seen.top ||
        whole.right > seen.right ||
        whole.bottom > seen.bottom) {
      return null;
    }
    if ((whole.width - rect.width > 0.5 || whole.height - rect.height > 0.5) &&
        whole.width >= least &&
        whole.height >= least) {
      return null;
    }
    // 中心就點不到的是被別的東西蓋住，例如捲到浮動列底下，不是太小。
    if (!tapReachesObject(tester, rect.center, object)) return null;
    // 分頁列這類由外層照位置判斷點到誰的，看是不是同一個手勢偵測接到。
    final listener = tapListenerAt(tester, rect.center);
    final byPosition = tapDispatchesByPosition(listener);
    // 好幾個目標共用的偵測（分段控件、分頁列）照手指位置決定點到誰：左右走到
    // 隔壁那一段也是它接到，寬度只認自己這一段。
    final shared =
        byPosition ||
        (listener != null &&
            _targets.any(
              (other) =>
                  other.owner != target.owner &&
                  !other.rect.overlaps(rect.deflate(1)) &&
                  tapListenerAt(tester, other.rect.center) == listener,
            ));
    // 從中心往兩邊各走多遠還點得到；出了看得到的範圍當作點得到（分頁列的框
    // 外面是真的點不到，不算）。
    // 走得夠細，按鈕落在半個像素上時才不會少算到不足 44。
    const pace = 0.25;
    final want = Rect.fromCenter(
      center: rect.center,
      width: math.max(rect.width, minTapTarget),
      height: minTapTarget,
    );
    double along(Offset step) {
      final outer = shared && step.dy == 0 ? null : listener;
      var far = 0.0;
      while (far < minTapTarget) {
        final at = rect.center + step * (far + pace);
        if ((byPosition || clip.contains(at)) &&
            !tapReachesObject(tester, at, object) &&
            (outer == null || tapListenerAt(tester, at) != outer)) {
          // 浮在捲動內容上面、捲一下就讓開的東西不算擋：量它底下的內容。
          final under = tapPathUnderFloating(tester, at, target.owner, want);
          if (under == null || !tapPathReaches(under, object, outer)) break;
        }
        far += pace;
      }
      return far;
    }

    final tall =
        _smallAllowed.entries
            .where((allowed) => target.where.startsWith(allowed.key))
            .firstOrNull
            ?.value ??
        least;
    final enough =
        (rect.width >= least ||
            along(const Offset(-1, 0)) + along(const Offset(1, 0)) >= least) &&
        (rect.height >= tall ||
            along(const Offset(0, -1)) + along(const Offset(0, 1)) >= tall);
    if (enough) return null;
    return (
      problem: '按鈕太小',
      what:
          '「${_clip(target.label, 24)}」'
          '${rect.width.toStringAsFixed(1)}×${rect.height.toStringAsFixed(1)}',
      where: target.where,
    );
  }

  Rect? _rect(RenderBox ro) {
    try {
      final rect = MatrixUtils.transformRect(
        ro.getTransformTo(null),
        Offset.zero & ro.size,
      );
      return rect.isFinite ? rect : null;
    } on Object {
      return null;
    }
  }

  /// 這個元件讓子孫被框在哪一塊裡（捲動區、有裁切的元件）；沒有就是 null。
  Rect? _clipOf(RenderBox ro, Rect rect) {
    // `SingleChildScrollView` 的也算：不認它的話，捲到外面看不見的字會被當成
    // 和旁邊那一顆疊在一起。
    if (ro is RenderAbstractViewport) return rect;
    final Clip? behavior = switch (ro) {
      final RenderClipRect o => o.clipBehavior,
      final RenderClipRRect o => o.clipBehavior,
      final RenderClipOval o => o.clipBehavior,
      final RenderClipPath o => o.clipBehavior,
      _ => null,
    };
    if (behavior == null || behavior == Clip.none) return null;
    if (ro is RenderClipRect && ro.clipper != null) {
      final clipRect = ro.clipper!.getClip(ro.size);
      return MatrixUtils.transformRect(ro.getTransformTo(null), clipRect);
    }
    return rect;
  }

  void _emit(
    RenderObjectElement element,
    RenderBox ro,
    Rect rect,
    Rect clip,
    double opacity,
  ) {
    if (rect.width <= 0 || rect.height <= 0) return;
    // 整個在螢幕外或框住它的範圍外。
    if (!rect.overlaps(_screen) || !rect.overlaps(clip)) return;
    final fields = _describe(element, ro)?..removeWhere((_, v) => v == null);
    if (fields == null) return;
    final cut = clip.intersect(_screen);
    final node = <String, Object?>{
      'kind': fields.remove('kind'),
      'rect': _rectList(rect),
      'opacity': ?(opacity < 0.999 ? _n(opacity) : null),
      if (rect.left < cut.left - 0.5 ||
          rect.top < cut.top - 0.5 ||
          rect.right > cut.right + 0.5 ||
          rect.bottom > cut.bottom + 0.5)
        'clip': _rectList(cut),
      ...fields,
      ..._where(),
    };
    _add(node);
  }

  Map<String, Object?>? _describe(RenderObjectElement element, RenderBox ro) {
    return switch (ro) {
      final RenderParagraph p => _text(p),
      final RenderEditable e => _editable(e),
      final RenderDecoratedBox d => _decorated(d),
      final RenderPhysicalModel m => _physicalModel(m),
      final RenderPhysicalShape s => _physicalShape(s),
      // 一般的矩形裁切（捲動區）到處都有，不記；其他裁切沒開才不記。
      final RenderClipRRect c when c.clipBehavior != Clip.none => {
        'kind': 'clip',
        'shape': 'rrect',
        'radius': _radius(c.borderRadius),
        'behavior': c.clipBehavior.name,
      },
      final RenderClipOval c when c.clipBehavior != Clip.none => {
        'kind': 'clip',
        'shape': 'oval',
        'behavior': c.clipBehavior.name,
      },
      final RenderClipPath c when c.clipBehavior != Clip.none => {
        'kind': 'clip',
        'shape': c.clipper is ShapeBorderClipper
            ? _shape((c.clipper! as ShapeBorderClipper).shape)['shape']
            : 'path',
        'behavior': c.clipBehavior.name,
      },
      RenderImage() => {'kind': 'image'},
      final RenderBackdropFilter b => {
        'kind': 'backdropFilter',
        'filter': b.filterConfig.toString(),
      },
      final RenderCustomPaint c => {
        'kind': 'custom',
        'painter': c.painter?.runtimeType.toString(),
        'foregroundPainter': c.foregroundPainter?.runtimeType.toString(),
      },
      _ when element.widget is ColoredBox => _coloredBox(
        element.widget as ColoredBox,
      ),
      _ => null,
    };
  }

  // ---- 文字 ----

  Map<String, Object?>? _text(RenderParagraph p) {
    final runs = <(String, TextStyle)>[];
    void walk(InlineSpan span, TextStyle? inherited) {
      if (span is! TextSpan) return;
      final style = inherited == null
          ? span.style
          : (span.style == null ? inherited : inherited.merge(span.style));
      final text = span.text;
      if (text != null && text.isNotEmpty) {
        runs.add((text, style ?? const TextStyle()));
      }
      for (final child in span.children ?? const <InlineSpan>[]) {
        walk(child, style);
      }
    }

    walk(p.text, null);
    if (runs.isEmpty) return null;
    final plain = runs.map((r) => r.$1).join();
    final first = runs.first.$2;
    if ((first.color?.a ?? 1) == 0) return null;
    final scaler = p.textScaler;
    final family = first.fontFamily;
    final isIcon =
        (family?.contains('Icons') ?? false) ||
        (plain.runes.length == 1 && _isPrivateUse(plain.runes.first));
    if (isIcon) {
      return {
        'kind': 'icon',
        'codePoint': 'U+${plain.runes.first.toRadixString(16).toUpperCase()}',
        'size': _n(first.fontSize ?? 14),
        'color': first.color == null ? null : _hex(first.color!),
        'family': family,
      };
    }
    final seen = <String>{};
    final extra = <Map<String, Object?>>[];
    for (final (text, style) in runs) {
      final fields = _styleFields(style, scaler);
      if (seen.add(jsonEncode(fields)) && seen.length > 1 && extra.length < 6) {
        extra.add({'text': _clip(text, 20), ...fields});
      }
    }
    return {
      'kind': 'text',
      'text': _clip(plain, 60),
      ..._styleFields(first, scaler),
      'maxLines': p.maxLines,
      if (extra.isNotEmpty) 'runs': extra,
    };
  }

  Map<String, Object?> _editable(RenderEditable e) {
    final style = e.text?.style ?? const TextStyle();
    return {
      'kind': 'text',
      'field': true,
      'text': _clip(e.text?.toPlainText() ?? '', 60),
      ..._styleFields(style, e.textScaler),
    };
  }

  Map<String, Object?> _styleFields(TextStyle s, TextScaler scaler) {
    final size = s.fontSize ?? 14;
    return {
      'fontSize': _n(size),
      'scaledFontSize': _n(scaler.scale(size)),
      'fontWeight': s.fontWeight?.value ?? 400,
      'letterSpacing': s.letterSpacing == null ? null : _n(s.letterSpacing!),
      'height': s.height == null ? null : _n(s.height!),
      'color': s.color == null ? null : _hex(s.color!),
      'fontFamily': s.fontFamily,
      'fontStyle': s.fontStyle == FontStyle.italic ? 'italic' : null,
      'decoration': s.decoration == null || s.decoration == TextDecoration.none
          ? null
          : s.decoration.toString(),
    };
  }

  bool _isPrivateUse(int rune) => rune >= 0xE000 && rune <= 0xF8FF;

  String _clip(String s, int max) {
    final flat = s.replaceAll('\n', ' ');
    final runes = flat.runes.toList();
    return runes.length <= max ? flat : String.fromCharCodes(runes.take(max));
  }

  // ---- 底色與框 ----

  Map<String, Object?>? _decorated(RenderDecoratedBox d) {
    final decoration = d.decoration;
    final fields = <String, Object?>{'kind': 'box'};
    if (d.position == DecorationPosition.foreground) {
      fields['position'] = 'foreground';
    }
    var visible = false;
    if (decoration is BoxDecoration) {
      if (decoration.color != null && decoration.color!.a > 0) {
        fields['color'] = _hex(decoration.color!);
        visible = true;
      }
      if (decoration.shape == BoxShape.circle) {
        fields['shape'] = 'circle';
      }
      final radius = _radius(decoration.borderRadius);
      if (radius != null) fields['radius'] = radius;
      final border = _border(decoration.border);
      if (border != null) {
        fields['border'] = border;
        visible = true;
      }
      final shadows = _shadows(decoration.boxShadow);
      if (shadows != null) {
        fields['shadows'] = shadows;
        visible = true;
      }
      if (decoration.gradient != null) {
        fields['gradient'] = _gradient(decoration.gradient!);
        visible = true;
      }
      if (decoration.image != null) {
        fields['image'] = true;
        visible = true;
      }
    } else if (decoration is ShapeDecoration) {
      if (decoration.color != null && decoration.color!.a > 0) {
        fields['color'] = _hex(decoration.color!);
        visible = true;
      }
      final shape = _shape(decoration.shape);
      fields.addAll({
        for (final MapEntry(:key, :value) in shape.entries)
          if (key != 'side') key: value,
      });
      if (shape['side'] != null) {
        fields['border'] = shape['side'];
        visible = true;
      }
      final shadows = _shadows(decoration.shadows);
      if (shadows != null) {
        fields['shadows'] = shadows;
        visible = true;
      }
      if (decoration.gradient != null) {
        fields['gradient'] = _gradient(decoration.gradient!);
        visible = true;
      }
      if (decoration.image != null) {
        fields['image'] = true;
        visible = true;
      }
    } else {
      // 其他裝飾（分頁指示條之類）：只記是誰畫的。
      fields['decoration'] = decoration.runtimeType.toString();
      visible = true;
    }
    return visible ? fields : null;
  }

  Map<String, Object?>? _coloredBox(ColoredBox box) {
    if (box.color.a == 0) return null;
    return {'kind': 'box', 'color': _hex(box.color)};
  }

  Map<String, Object?> _physicalModel(RenderPhysicalModel m) => {
    'kind': 'material',
    'color': _hex(m.color),
    'shadowColor': _hex(m.shadowColor),
    'elevation': _n(m.elevation),
    if (m.shape == BoxShape.circle) 'shape': 'circle',
    'radius': _radius(m.borderRadius),
  };

  Map<String, Object?> _physicalShape(RenderPhysicalShape s) {
    final clipper = s.clipper;
    final shape = clipper is ShapeBorderClipper ? _shape(clipper.shape) : null;
    return {
      'kind': 'material',
      'color': _hex(s.color),
      'shadowColor': _hex(s.shadowColor),
      'elevation': _n(s.elevation),
      if (shape != null) ...{
        for (final MapEntry(:key, :value) in shape.entries)
          key == 'side' ? 'border' : key: value,
      } else
        'shape': 'path',
    };
  }

  /// ShapeBorder 的形狀、圓角與框線。
  Map<String, Object?> _shape(ShapeBorder shape) {
    final fields = <String, Object?>{};
    BorderSide? side;
    switch (shape) {
      case final RoundedRectangleBorder s:
        fields['shape'] = 'rrect';
        fields['radius'] = _radius(s.borderRadius);
        side = s.side;
      case final ContinuousRectangleBorder s:
        fields['shape'] = 'continuous';
        fields['radius'] = _radius(s.borderRadius);
        side = s.side;
      case final BeveledRectangleBorder s:
        fields['shape'] = 'beveled';
        fields['radius'] = _radius(s.borderRadius);
        side = s.side;
      case final StadiumBorder s:
        fields['shape'] = 'stadium';
        side = s.side;
      case final CircleBorder s:
        fields['shape'] = 'circle';
        side = s.side;
      case final OutlinedBorder s:
        fields['shape'] = s.runtimeType.toString();
        side = s.side;
      default:
        fields['shape'] = shape.runtimeType.toString();
    }
    if (side != null && side.style != BorderStyle.none && side.width > 0) {
      fields['side'] = _side(side);
    }
    return fields;
  }

  Object? _radius(BorderRadiusGeometry? geometry) {
    if (geometry == null) return null;
    final r = geometry.resolve(TextDirection.ltr);
    List<Object?> corner(Radius c) => [_n(c.x), _n(c.y)];
    Object? one(Radius c) => c.x == c.y ? _n(c.x) : corner(c);
    final all = [r.topLeft, r.topRight, r.bottomRight, r.bottomLeft];
    if (all.every((c) => c == r.topLeft)) {
      return r.topLeft == Radius.zero ? null : one(r.topLeft);
    }
    return [for (final c in all) one(c)];
  }

  Map<String, Object?> _side(BorderSide s) => {
    'width': _n(s.width),
    'color': _hex(s.color),
    if (s.style != BorderStyle.solid) 'style': s.style.name,
  };

  Map<String, Object?>? _border(BoxBorder? border) {
    if (border == null) return null;
    final sides = <String, BorderSide>{
      if (border is Border) ...{
        'top': border.top,
        'right': border.right,
        'bottom': border.bottom,
        'left': border.left,
      } else if (border is BorderDirectional) ...{
        'top': border.top,
        'right': border.end,
        'bottom': border.bottom,
        'left': border.start,
      },
    };
    final drawn = {
      for (final e in sides.entries)
        if (e.value.style != BorderStyle.none && e.value.width > 0)
          e.key: e.value,
    };
    if (drawn.isEmpty) return null;
    final values = drawn.values.toList();
    if (drawn.length == 4 &&
        values.every(
          (s) => s.width == values.first.width && s.color == values.first.color,
        )) {
      return _side(values.first);
    }
    return {for (final e in drawn.entries) e.key: _side(e.value)};
  }

  List<Map<String, Object?>>? _shadows(List<BoxShadow>? shadows) {
    if (shadows == null || shadows.isEmpty) return null;
    return [
      for (final s in shadows)
        {
          'color': _hex(s.color),
          'blur': _n(s.blurRadius),
          'spread': _n(s.spreadRadius),
          'dx': _n(s.offset.dx),
          'dy': _n(s.offset.dy),
        },
    ];
  }

  Map<String, Object?> _gradient(Gradient g) => {
    'type': g.runtimeType.toString(),
    'colors': switch (g) {
      final LinearGradient l => [for (final c in l.colors) _hex(c)],
      final RadialGradient r => [for (final c in r.colors) _hex(c)],
      final SweepGradient s => [for (final c in s.colors) _hex(c)],
      _ => const <String>[],
    },
  };

  // ---- 程式位置 ----

  /// 目前這個元件往上最近一個在 lib/ 建立的 widget，沒有就記往上 6 層的型別。
  Map<String, Object?> _where() {
    for (var i = _path.length - 1; i >= 0; i--) {
      final src = _creationOf(_path[i]);
      if (src != null) {
        return {
          'src': src,
          'srcWidget': _path[i].widget.runtimeType.toString(),
        };
      }
    }
    return {
      'via': [
        for (var i = _path.length - 1; i >= 0 && i >= _path.length - 6; i--)
          _path[i].widget.runtimeType.toString(),
      ],
    };
  }

  String? _creationOf(Element element) {
    if (_creation.containsKey(element)) return _creation[element];
    String? result;
    try {
      final json = element.widget.toDiagnosticsNode().toJsonMap(
        InspectorSerializationDelegate(
          service: WidgetInspectorService.instance,
          includeProperties: false,
          subtreeDepth: 0,
        ),
      );
      final location = json['creationLocation'];
      if (location is Map && location['file'] is String) {
        result = _libPath(location['file'] as String, location['line']);
      }
    } on Object {
      result = null;
    }
    return _creation[element] = result;
  }

  /// 在本專案 lib/ 底下才算；回傳 `lib/…:行`。
  String? _libPath(String file, Object? line) {
    var path = file;
    if (path.startsWith('package:night_reader/')) {
      return 'lib/${path.substring('package:night_reader/'.length)}:$line';
    }
    if (path.startsWith('file:')) path = Uri.parse(path).toFilePath();
    path = path.replaceAll('\\', '/');
    final lower = path.toLowerCase();
    final prefix = '$_root/lib/';
    return lower.startsWith(prefix)
        ? 'lib/${path.substring(prefix.length)}:$line'
        : null;
  }

  // ---- 語意樹：可點範圍 ----

  void _addTappable(
    SemanticsNode node,
    SemanticsData data,
    Rect rect,
    bool tap,
    bool longPress,
  ) {
    Element? owner;
    for (SemanticsNode? n = node; n != null && owner == null; n = n.parent) {
      owner = _owners[n];
    }
    _path
      ..clear()
      ..addAll(owner == null ? const [] : _ancestry(owner));
    // 可以選取的說明文字不是按鈕，也不是要打字的框。
    final readOnly = data.flagsCollection.isReadOnly;
    if (owner != null && !readOnly) {
      final label = [
        data.label,
        data.tooltip,
        data.value,
      ].firstWhere((text) => text.isNotEmpty, orElse: () => '沒有名稱');
      _targets.add((
        owner: owner,
        label: label,
        rect: rect,
        where: _whereText(),
      ));
    }
    _add({
      'kind': 'tappable',
      'rect': _rectList(rect),
      'label': data.label.replaceAll('\n', ' '),
      if (data.value.isNotEmpty) 'value': data.value,
      if (data.hint.isNotEmpty) 'hint': data.hint,
      if (data.tooltip.isNotEmpty) 'tooltip': data.tooltip,
      'actions': [if (tap) 'tap', if (longPress) 'longPress'],
      'flags': data.flagsCollection.toStrings(),
      ..._where(),
    });
  }

  List<Element> _ancestry(Element leaf) {
    final chain = <Element>[leaf];
    leaf.visitAncestorElements((e) {
      chain.add(e);
      return true;
    });
    return chain.reversed.toList();
  }
}

/// 只讀已畫好的這一格，不推進動畫。座標和畫面位置匯出共用。
void visitTappables(
  WidgetTester tester,
  void Function(SemanticsNode, SemanticsData, Rect, bool, bool) visit,
) {
  final screen =
      Offset.zero & (tester.view.physicalSize / tester.view.devicePixelRatio);
  final root =
      tester.binding.renderViews.first.owner?.semanticsOwner?.rootSemanticsNode;
  if (root == null) return;
  final identity = Matrix4.identity();
  // 根節點的座標單位若是實體像素，換成邏輯像素。
  final rootRect = MatrixUtils.transformRect(
    root.transform ?? identity,
    root.rect,
  );
  final scale = rootRect.width > 0 ? rootRect.width / screen.width : 1.0;

  void walk(SemanticsNode node, Matrix4 parent) {
    if (node.isInvisible) return;
    final matrix = parent.multiplied(node.transform ?? Matrix4.identity());
    if (!node.isMergedIntoParent) {
      final data = node.getSemanticsData();
      final tap = data.hasAction(SemanticsAction.tap);
      final longPress = data.hasAction(SemanticsAction.longPress);
      if ((tap || longPress) && !data.flagsCollection.isHidden) {
        final box = MatrixUtils.transformRect(matrix, node.rect);
        final rect = Rect.fromLTRB(
          box.left / scale,
          box.top / scale,
          box.right / scale,
          box.bottom / scale,
        );
        if (rect.width > 0 && rect.height > 0 && rect.overlaps(screen)) {
          visit(node, data, rect, tap, longPress);
        }
      }
    }
    node.visitChildren((child) {
      walk(child, matrix);
      return true;
    });
  }

  walk(root, identity);
}
