// 巡檢的逐幀數值取樣：每一幀合成完、還沒跑這一幀的 post-frame 回呼之前
// （排在框架繪製之後的 persistent frame callback），讀畫面上每個「有畫東西」
// 的元件這一幀實際合成上去的數值；post-frame 回呼改的元件樹要到下一幀才畫
// 出來，推完再讀會讀到還沒畫的樣子。交給
// `tool/animation_survey/jumps.py` 判斷收尾跳變、過程跳變與閃一格。不擷取
// 畫面、不重跑繪製。
//
// 讀的值與從哪裡讀：
// - 哪些元件有畫：從元素樹走「在台上」的孩子（`debugVisitOnstageChildren`，
//   和 `find` 略過 Offstage、Overlay 底下被蓋住的頁、IndexedStack 沒選到的
//   同一套）；`PaintedWhen(shown: false)` 底下不算；重繪邊界的圖層已經不在
//   這一幀的圖層樹裡（`layer.attached` 為 false）表示這一幀沒畫它。
// - 位置與大小：元件的 `paintBounds` 照祖先的 `applyPaintTransform` 換到
//   螢幕座標（邏輯像素）；遇到重繪邊界改用它的圖層在圖層樹裡的位移
//   （`ContainerLayer.applyTransform`，合成時用的值），畫的時候才平移的
//   元件（例如書架換位、多選時封面縮小）也照合成的位置算。兩者不一致的
//   次數與當中的元件記在 `mismatch`。濾鏡圖層（清單拉到底的拉伸）的變形
//   讀不出來，底下照 render 樹。
// - 裁切：祖先的 `describeApproximatePaintClip`，交集後只留在螢幕裡的部分。
// - 透明度：祖先的 OpacityLayer（合成用的 alpha）相乘；沒有圖層的
//   Opacity（0 或 1）照屬性；骨架換場層照左右兩緣的濃度平均；閱讀器的紙
//   照紙的進度（同 `tool/reader_stress/smooth.dart` 讀紙的方式）。
// - 內容：字（純文字）、圖片物件、顏色。
// - 遮住：整片不透明、透明度 1 的元件（底色、Material、紙蓋滿）蓋住
//   先畫的元件時，先畫的那個記為被蓋住；定格換場（拍好的圖）蓋著時，底下
//   全部算被蓋住。
//
// 每一幀只記和上一幀不同的元件（`set`）與消失的元件（`del`）。第 -1 幀是
// 做動作之前的樣子。取樣時還有手指按著（拖動、慢慢滑）的幀記 `touch`：
// 那幾幀畫面跟著手指走，不照曲線；這一幀之前有手指按下去（點、連點）的
// 記 `input`：新的動作從這裡開始。
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:night_reader/features/reader/text_view/view/cached_block_widget.dart';
import 'package:night_reader/shared/navigation/app_transition_switch.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/skeleton/painted_when.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton_reveal.dart';

/// 一個元件這一幀的數值，順序同 JSON 陣列：種類、內容、外框（未裁切，
/// x0 y0 x1 y1）、裁切範圍（祖先裁切與螢幕的交集；外框和它的交集是看得
/// 到的部分）、透明度、顏色、不透明、被蓋住、畫滿外框的程度（[_Kind.ink]）。
typedef _Record = List<Object?>;

class SurveySampler {
  SurveySampler(this.tester) {
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
    if (!_hooked) {
      _hooked = true;
      // persistent frame callback 移除不掉，掛一次、照 [_active] 決定讀誰。
      SchedulerBinding.instance.addPersistentFrameCallback(
        (_) => _active?._onFrameComposited(),
      );
    }
    _active = this;
  }

  static var _hooked = false;
  static SurveySampler? _active;

  final WidgetTester tester;

  /// 最近一幀合成完時讀到的（[sample] 收下）。
  ({Map<int, _Record> records, bool touch})? _composited;
  Object? _error;
  StackTrace? _stack;

  void _onFrameComposited() {
    try {
      _composited = (records: _read(), touch: _down.isNotEmpty);
    } catch (error, stack) {
      _error = error;
      _stack = stack;
    }
  }

  /// 按著的手指。
  final Set<int> _down = {};

  /// 上一次收下之後有手指按下去。
  var _pressed = false;

  void _onPointer(PointerEvent event) {
    if (event is PointerDownEvent) {
      _down.add(event.pointer);
      _pressed = true;
    } else if (event is PointerUpEvent || event is PointerCancelEvent) {
      _down.remove(event.pointer);
    }
  }

  /// 取樣結束：不再看手指、不再讀每一幀。
  void dispose() {
    GestureBinding.instance.pointerRouter.removeGlobalRoute(_onPointer);
    if (identical(_active, this)) _active = null;
  }

  // 同一個解碼結果可有多個控制物件。只在當次操作內辨認同源圖片。
  final _images = <ui.Image>[];
  final _imageIds = Expando<int>();
  int _imageId(ui.Image image) => _imageIds[image] ??= _registerImage(image);

  int _registerImage(ui.Image image) {
    final index = _images.indexWhere(image.isCloneOf);
    if (index >= 0) return index;
    _images.add(image);
    return _images.length - 1;
  }

  final Expando<int> _ids = Expando<int>();
  var _nextId = 0;
  Map<int, _Record> _previous = {};
  final List<Map<String, Object?>> _frames = [];

  /// 重繪邊界的位置照 render 樹與照圖層樹算出來差超過半個實體像素的次數；
  /// Opacity 的屬性和它的 OpacityLayer 對不上的次數。
  var _positionMismatch = 0;
  var _alphaMismatch = 0;
  final Map<String, int> _mismatchTypes = {};

  late double _dpr;
  late Rect _screen;

  final Map<RenderObject, _Info> _infos = Map.identity();
  final Map<ContainerLayer, Matrix4> _layerTransforms = Map.identity();

  /// 祖先有濾鏡圖層（ImageFilterLayer）的圖層：合成時的變形讀不出來。
  final Set<ContainerLayer> _filtered = Set.identity();

  int _id(RenderObject r) => _ids[r] ??= _nextId++;

  /// 收下一幀。[frame] 是幀序號：0 起是剛推完的那一幀合成時讀到的（沒有排
  /// 新的一幀時沿用上一幀）；做動作之前（-1）直接讀現在的畫面。
  void sample(int frame) {
    if (_error case final error?) {
      Error.throwWithStackTrace(error, _stack!);
    }
    final ({Map<int, _Record> records, bool touch}) read;
    if (frame < 0) {
      read = (records: _read(), touch: _down.isNotEmpty);
    } else {
      // 沒排新的一幀時這一次推進沒有畫，螢幕上還是上一幀。
      read = _composited ?? (records: _previous, touch: _down.isNotEmpty);
    }
    _composited = null;
    final input = frame >= 0 && _pressed;
    _pressed = false;
    final current = read.records;
    final changed = <String, _Record>{};
    for (final MapEntry(:key, :value) in current.entries) {
      final before = _previous[key];
      if (before == null || !_same(before, value)) changed['$key'] = value;
    }
    final removed = [
      for (final key in _previous.keys)
        if (!current.containsKey(key)) key,
    ];
    _frames.add({
      'f': frame,
      if (read.touch) 'touch': true,
      if (input) 'input': true,
      if (changed.isNotEmpty) 'set': changed,
      if (removed.isNotEmpty) 'del': removed,
    });
    _previous = current;
  }

  /// 讀現在畫面上的每個元件。
  Map<int, _Record> _read() {
    final view = tester.view;
    _dpr = view.devicePixelRatio;
    _screen = Offset.zero & (view.physicalSize / _dpr);
    _infos.clear();
    _layerTransforms.clear();
    _filtered.clear();
    final items = <_Item>[];
    final root = WidgetsBinding.instance.rootElement;
    if (root != null) _visitElement(root, items, covered: false);

    // 遮住：後畫的、整片不透明的元件完整蓋住先畫的元件看得到的範圍時記為
    // 被蓋住；只蓋住一邊（例如換頁時新頁從右邊滑進來）時，看得到的範圍
    // 縮成沒被蓋住的那一段。
    final covers = [
      for (final item in items)
        if (item.opaque) item,
    ];
    final current = <int, _Record>{};
    for (final item in items) {
      var covered = item.covered;
      var bounds = item.bounds;
      if (!covered) {
        var visible = item.visible;
        for (final cover in covers) {
          if (cover.order <= item.order) continue;
          visible = _uncovered(visible, cover.visible);
          if (visible.isEmpty) {
            covered = true;
            break;
          }
        }
        if (!covered) bounds = bounds.intersect(visible);
      }
      current[item.id] = [
        item.type,
        item.sig,
        ..._rect(item.rect),
        ..._rect(bounds),
        _round(item.alpha, 1000),
        item.color,
        item.opaque,
        covered,
        item.ink,
      ];
    }
    return current;
  }

  /// 寫成 `samples.json`：[phases]、[moving] 是每一幀（不含第 -1 幀）的
  /// 段落與圖層有沒有變（`frame_budget.dart` 的 [FrameCost.moving]）。
  void write(File file, {required List<String> phases, List<bool>? moving}) {
    file.parent.createSync(recursive: true);
    file.writeAsStringSync(
      jsonEncode({
        'dpr': _dpr,
        'size': [_screen.width, _screen.height],
        'phases': phases,
        'moving': ?moving,
        'mismatch': {
          'position': _positionMismatch,
          'alpha': _alphaMismatch,
          'types': _mismatchTypes,
        },
        'frames': _frames,
      }),
    );
  }

  int get mismatches => _positionMismatch + _alphaMismatch;

  void _visitElement(
    Element element,
    List<_Item> items, {
    required bool covered,
  }) {
    final widget = element.widget;
    // 保留尺寸時子樹仍在排版，但沒有畫出。不保留尺寸時要繼續走替代內容。
    if (widget is Visibility && widget.maintainSize && !widget.visible ||
        widget is SliverVisibility && widget.maintainSize && !widget.visible ||
        widget is PaintedWhen && !widget.shown) {
      return;
    }
    // 定格換場（`snapshot_sweep.dart`）不是在畫真的畫面時，螢幕上是拍好的
    // 圖，底下的元件都看不到；那張圖記成一個蓋在上面的元件（`snapshot`）。
    final snapshot =
        widget.runtimeType.toString() == '_SnapshotSweepPaint' &&
        ((widget as dynamic).painted as Enum).name != 'live';
    if (snapshot) covered = true;
    if (element is RenderObjectElement) {
      final r = element.renderObject;
      final item = _item(r, element, covered);
      if (item != null) items.add(item..order = items.length);
    }
    element.debugVisitOnstageChildren(
      (child) => _visitElement(child, items, covered: covered),
    );
    if (snapshot && element is RenderObjectElement) {
      final cover = _snapshotCover(element.renderObject);
      if (cover != null) items.add(cover..order = items.length);
    }
  }

  /// 定格換場貼在螢幕上的圖：整片不透明，內容是拍下的畫面。
  _Item? _snapshotCover(RenderObject r) {
    if (r is! RenderBox || !r.hasSize || !r.attached) return null;
    final info = _info(r);
    if (!info.painted) return null;
    final rect = MatrixUtils.transformRect(info.transform, r.paintBounds);
    var bounds = _screen;
    if (info.clip case final clip?) bounds = bounds.intersect(clip);
    final visible = rect.intersect(bounds);
    if (visible.isEmpty) return null;
    return _Item(
      id: _id(r),
      type: 'image',
      sig: 'snapshot',
      rect: rect,
      visible: visible,
      bounds: bounds,
      alpha: info.alpha,
      color: null,
      opaque: info.alpha >= 0.999 && _axisAligned(info.transform),
      covered: false,
      ink: 1,
    );
  }

  _Item? _item(RenderObject r, Element element, bool covered) {
    if (r is! RenderBox || !r.hasSize || !r.attached) return null;
    final widget = element.widget;
    final kind =
        widget is RawImage &&
            widget.image != null &&
            identical(
              element
                  .findAncestorWidgetOfExactType<AppTransitionSwitch>()
                  ?.outgoing,
              widget,
            )
        ? const _Kind('image', 'snapshot', opaque: true, ink: 1)
        : _visual(r);
    if (kind == null) return null;
    final info = _info(r);
    // 定格換場蓋著時底下沒畫，但元件還在（記成被蓋住）；其餘沒畫的不算。
    if (!info.painted && !covered) return null;
    var alpha = info.alpha * kind.alpha;
    if (alpha <= 0.001) return null;
    final rect = MatrixUtils.transformRect(
      info.transform,
      kind.local ?? r.paintBounds,
    );
    var bounds = _screen;
    final clip = info.clip;
    if (clip != null) bounds = bounds.intersect(clip);
    final visible = rect.intersect(bounds);
    if (visible.isEmpty || visible.width <= 0 || visible.height <= 0) {
      return null;
    }
    alpha = math.min(alpha, 1);
    final axisAligned = _axisAligned(info.transform);
    return _Item(
      id: _id(r),
      type: kind.type,
      sig: kind.sig,
      rect: rect,
      visible: visible,
      bounds: bounds,
      alpha: alpha,
      color: kind.color,
      opaque: kind.opaque && alpha >= 0.999 && axisAligned && !covered,
      covered: covered,
      ink: kind.ink == null ? null : _round(kind.ink!, 100),
    );
  }

  _Info _info(RenderObject r) {
    final cached = _infos[r];
    if (cached != null) return cached;
    final parent = r.parent;
    final _Info info;
    if (parent == null) {
      info = _Info(Matrix4.identity(), 1, null, true);
    } else {
      final up = _info(parent);
      var transform = up.transform.clone();
      // 最上層（RenderView）的變形是邏輯像素換實體像素，同 `localToGlobal`
      // 不算它。
      if (parent.parent != null) parent.applyPaintTransform(r, transform);
      var clip = up.clip;
      final own = parent.describeApproximatePaintClip(r);
      if (own != null) {
        final global = MatrixUtils.transformRect(up.transform, own);
        clip = clip == null ? global : clip.intersect(global);
      }
      var painted = up.painted;
      final layer = r.isRepaintBoundary ? r.debugLayer : null;
      if (r.isRepaintBoundary) {
        if (layer == null || !layer.attached) {
          painted = false;
        } else {
          final fromLayer = _layerTransform(layer);
          // 濾鏡圖層（`Transform` 給了 filterQuality，例如清單拉到底的
          // 拉伸）的變形讀不出來，這時照 render 樹。
          if (!_filtered.contains(layer) && !_close(fromLayer, transform)) {
            _positionMismatch++;
            // 記下畫的時候才平移的是誰：到上一個重繪邊界之間的祖先。
            final chain = [r.runtimeType.toString()];
            for (RenderObject? a = parent; a != null; a = a.parent) {
              chain.add(a.runtimeType.toString());
              if (a.isRepaintBoundary) break;
            }
            final name = chain.join(' <- ');
            _mismatchTypes[name] = (_mismatchTypes[name] ?? 0) + 1;
            transform = fromLayer;
          }
        }
      }
      info = _Info(transform, up.alpha * _ownAlpha(r), clip, painted);
    }
    _infos[r] = info;
    return info;
  }

  /// 圖層裡（孩子的座標）到螢幕邏輯像素：合成時每一層實際套的位移與變形。
  Matrix4 _layerTransform(ContainerLayer layer) {
    final cached = _layerTransforms[layer];
    if (cached != null) return cached;
    final parent = layer.parent;
    final m = parent == null
        ? (Matrix4.identity()..scaleByDouble(1 / _dpr, 1 / _dpr, 1, 1))
        : _layerTransform(parent).clone();
    if (parent != null &&
        (parent is ImageFilterLayer || _filtered.contains(parent))) {
      _filtered.add(layer);
    }
    final child = layer.firstChild;
    if (child != null) {
      layer.applyTransform(child, m);
    } else if (layer is OffsetLayer) {
      m.translateByDouble(layer.offset.dx, layer.offset.dy, 0, 1);
    }
    _layerTransforms[layer] = m;
    return m;
  }

  bool _close(Matrix4 a, Matrix4 b) {
    final pa = MatrixUtils.transformPoint(a, Offset.zero);
    final pb = MatrixUtils.transformPoint(b, Offset.zero);
    final qa = MatrixUtils.transformPoint(a, const Offset(100, 100));
    final qb = MatrixUtils.transformPoint(b, const Offset(100, 100));
    final tolerance = 0.5 / _dpr;
    return (pa - pb).distance <= tolerance && (qa - qb).distance <= tolerance;
  }

  /// 這一層自己的透明度：有合成用的 OpacityLayer 就照它的 alpha。
  double _ownAlpha(RenderObject r) {
    final layer = r.debugLayer;
    double? property;
    if (r is RenderOpacity) {
      property = r.opacity;
    } else if (r is RenderAnimatedOpacity) {
      property = r.opacity.value;
    } else if (r is RenderSliverOpacity) {
      property = r.opacity;
    } else if (r is RenderSliverAnimatedOpacity) {
      property = r.opacity.value;
    }
    if (layer is OpacityLayer && layer.attached) {
      final alpha = (layer.alpha ?? 255) / 255;
      if (property != null &&
          ((property * 255).round() - (layer.alpha ?? 255)).abs() > 1) {
        _alphaMismatch++;
      }
      return alpha;
    }
    if (r is SkeletonRevealPainting) {
      return (r.alphaAt(0) + r.alphaAt(1)) / 2;
    }
    if (property == null) return 1;
    return property <= 0
        ? 0
        : property >= 1
        ? 1
        : property;
  }

  _Kind? _visual(RenderBox r) {
    switch (r) {
      case RenderParagraph():
        final text = r.text.toPlainText(includeSemanticsLabels: false);
        if (text.trim().isEmpty) return null;
        // 外框取字實際排到的範圍：段落的盒子變寬變窄（旁邊的字變長）時
        // 字不一定動。
        Rect? glyphs;
        for (final box in r.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: text.length),
        )) {
          final rect = box.toRect();
          glyphs = glyphs == null ? rect : glyphs.expandToInclude(rect);
        }
        return _Kind(
          'text',
          _sig(text),
          color: _spanColor(r.text),
          ink: _textInk,
          local: glyphs,
        );
      case RenderEditable():
        return _Kind('edit', _sig(r.text?.toPlainText() ?? ''), ink: _textInk);
      case RenderImage():
        final image = r.image;
        if (image == null) return null;
        return _Kind('image', '${_imageId(image)}', ink: 1);
      case RenderDecoratedBox():
        final d = r.decoration;
        if (d is BoxDecoration) {
          if (d.color == null &&
              d.gradient == null &&
              d.image == null &&
              d.border == null &&
              d.boxShadow == null) {
            return null;
          }
          return _Kind(
            'box',
            'box',
            color: d.color?.toARGB32(),
            // 只有框線、陰影的外框只畫邊上，面積不算；漸層、圖片整片算。
            ink: d.gradient != null || d.image != null ? 1 : (d.color?.a ?? 0),
            opaque:
                d.color != null &&
                d.color!.a >= 1 &&
                d.gradient == null &&
                d.image == null,
          );
        }
        if (d is ShapeDecoration) {
          return _Kind(
            'box',
            'shape',
            color: d.color?.toARGB32(),
            ink: d.gradient != null || d.image != null ? 1 : (d.color?.a ?? 0),
            opaque: d.color != null && d.color!.a >= 1 && d.gradient == null,
          );
        }
        return _Kind('box', d.runtimeType.toString(), ink: 1);
      case RenderPhysicalModel():
        return _Kind(
          'surface',
          'model',
          color: r.color.toARGB32(),
          opaque: r.color.a >= 1,
          ink: r.color.a,
        );
      case RenderPhysicalShape():
        return _Kind(
          'surface',
          'shape',
          color: r.color.toARGB32(),
          opaque: r.color.a >= 1,
          ink: r.color.a,
        );
      case RenderCustomPaint():
        final painter = r.painter ?? r.foregroundPainter;
        if (painter == null) return null;
        final name = painter.runtimeType.toString();
        if (name == '_LoadingVeilPainter') return _veil(painter);
        final cover = _colorCover(painter);
        if (cover != null) return cover;
        return _Kind('paint', name);
      case RenderCachedBlock():
        return const _Kind('block', 'block', ink: _textInk);
    }
    final name = r.runtimeType.toString();
    if (name == '_RenderColoredBox') {
      final color = ((r as dynamic).color as Color);
      return _Kind(
        'fill',
        'fill',
        color: color.toARGB32(),
        opaque: color.a >= 1,
      );
    }
    if (name.contains('Skeleton') ||
        name.contains('Shadow') ||
        name.contains('Switch') ||
        name.contains('Checkbox') ||
        name.contains('Radio') ||
        name.contains('Slider')) {
      return _Kind('paint', name);
    }
    return null;
  }

  /// 整片塗一個顏色、照動畫淡入淡出的畫筆（例如書籍詳情的頁面底色蓋板）：
  /// 畫筆有公開的 `opacity`（動畫）與 `color`。其他自己畫的回傳 null。
  _Kind? _colorCover(CustomPainter painter) {
    final Object? opacity;
    final Object? color;
    try {
      opacity = (painter as dynamic).opacity;
      color = (painter as dynamic).color;
    } on NoSuchMethodError {
      return null;
    }
    if (opacity is! Animation<double> || color is! Color) return null;
    final alpha = opacity.value.clamp(0.0, 1.0) * color.a;
    return _Kind(
      'fill',
      'cover',
      color: color.toARGB32(),
      alpha: alpha,
      opaque: alpha >= 0.999,
      ink: 1,
    );
  }

  /// 閱讀器的紙：濃度照紙的進度（整頁淡時套 fadeCurve，由左而右掀時取
  /// 左右兩緣與中間的平均），蓋滿時不透明（同 `smooth.dart` 讀紙的方式）。
  _Kind _veil(CustomPainter painter) {
    final p = painter as dynamic;
    final cover = (p.cover as Animation<double>).value;
    final background = p.backgroundColor as Color;
    double alpha;
    if (cover <= 0) {
      alpha = 0;
    } else if ((p.sweep as bool Function())() && cover < 1) {
      double at(double u) => 1 - SkeletonReveal.incomingOpacityAt(1 - cover, u);
      alpha = (at(0) + at(0.5) + at(1)) / 3;
    } else {
      alpha = AppMotion.fadeCurve.transform(cover);
    }
    return _Kind(
      'veil',
      'veil',
      color: background.toARGB32(),
      alpha: alpha * background.a,
      opaque: background.a >= 1 && alpha >= 0.999,
      ink: 1,
    );
  }
}

class _Kind {
  const _Kind(
    this.type,
    this.sig, {
    this.color,
    this.opaque = false,
    this.alpha = 1,
    this.ink,
    this.local,
  });

  /// 元件實際畫到的範圍（自己的座標）；null 時用 `paintBounds`。
  final Rect? local;

  final String type;
  final String sig;
  final int? color;
  final bool opaque;
  final double alpha;

  /// 元件本身畫滿外框的程度（0–1）：字約四分之一、底色照顏色的透明度、
  /// 只有框線陰影是 0；自己畫的（CustomPaint）不知道，是 null。
  final double? ink;
}

class _Info {
  _Info(this.transform, this.alpha, this.clip, this.painted);

  final Matrix4 transform;
  final double alpha;
  final Rect? clip;
  final bool painted;
}

class _Item {
  _Item({
    required this.id,
    required this.type,
    required this.sig,
    required this.rect,
    required this.visible,
    required this.bounds,
    required this.alpha,
    required this.color,
    required this.opaque,
    required this.covered,
    required this.ink,
  });

  final int id;
  final String type;
  final String sig;
  final Rect rect;
  final Rect visible;

  /// 裁切與螢幕的交集：元件移到這個範圍外的部分看不到。
  final Rect bounds;
  final double alpha;
  final int? color;
  final bool opaque;
  final bool covered;
  final double? ink;
  int order = 0;
}

/// 字只畫筆畫，約佔外框的四分之一。
const double _textInk = 0.25;

String _sig(String text) =>
    text.length <= 40 ? text : '${text.length}:${text.hashCode}';

int? _spanColor(InlineSpan span) {
  final color = span.style?.color;
  if (color != null) return color.toARGB32();
  if (span is TextSpan) {
    for (final child in span.children ?? const <InlineSpan>[]) {
      final c = _spanColor(child);
      if (c != null) return c;
    }
  }
  return null;
}

bool _axisAligned(Matrix4 m) =>
    m.entry(0, 1).abs() < 1e-6 && m.entry(1, 0).abs() < 1e-6;

/// [visible] 扣掉 [cover] 之後還看得到的範圍：整個蓋住是空的；蓋住一整邊
/// 時縮成剩下的那一段；只蓋住中間或一角時不縮（多算，不漏算）。
Rect _uncovered(Rect visible, Rect cover) {
  if (!cover.overlaps(visible)) return visible;
  if (_contains(cover, visible)) return Rect.zero;
  final spansY =
      cover.top <= visible.top + 0.01 && cover.bottom >= visible.bottom - 0.01;
  final spansX =
      cover.left <= visible.left + 0.01 && cover.right >= visible.right - 0.01;
  if (spansY && cover.left <= visible.left + 0.01) {
    return Rect.fromLTRB(
      cover.right,
      visible.top,
      visible.right,
      visible.bottom,
    );
  }
  if (spansY && cover.right >= visible.right - 0.01) {
    return Rect.fromLTRB(visible.left, visible.top, cover.left, visible.bottom);
  }
  if (spansX && cover.top <= visible.top + 0.01) {
    return Rect.fromLTRB(
      visible.left,
      cover.bottom,
      visible.right,
      visible.bottom,
    );
  }
  if (spansX && cover.bottom >= visible.bottom - 0.01) {
    return Rect.fromLTRB(visible.left, visible.top, visible.right, cover.top);
  }
  return visible;
}

bool _contains(Rect outer, Rect inner) =>
    outer.left <= inner.left + 0.01 &&
    outer.top <= inner.top + 0.01 &&
    outer.right >= inner.right - 0.01 &&
    outer.bottom >= inner.bottom - 0.01;

double _round(double v, int scale) => (v * scale).roundToDouble() / scale;

List<double> _rect(Rect r) => [
  _round(r.left, 100),
  _round(r.top, 100),
  _round(r.right, 100),
  _round(r.bottom, 100),
];

bool _same(_Record a, _Record b) {
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
