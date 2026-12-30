import 'dart:io';
import 'dart:ui' as ui;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:night_reader/shared/widgets/book/source_cover_image.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/shared/widgets/book/cover_sized_image.dart';
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

import 'book_info_header.dart';

/// 書籍詳情頁頂的封面氛圍：封面大幅模糊放大，半透明鋪在頁首與封面後面，
/// 往下漸隱成全透明，露出底下分組清單的底色。封面圖有就用圖；沒有封面、
/// 圖載不到或統一封面時，用詳情頁畫的同一張預設封面（[DefaultBookCover]）。
///
/// 模糊只做一次，存成一張圖（[_BlurredOnce]），進場與捲動時每一格只貼圖。
/// 強度壓在 [_strength]，而且呼叫端讓它在書名之前就完全漸隱成底色：書名與作者畫在純底色上，
/// 對比與沒有氛圍時相同（主要文字 7:1、次要 4.5:1）。
class BookCoverAmbience extends StatelessWidget {
  const BookCoverAmbience({
    super.key,
    required this.coverUrl,
    required this.bookName,
    this.bookUrl,
    this.origin,
    this.kind = BookSourceKind.novel,
  });

  /// 詳情頁封面畫的網址；null 或空白時是預設封面。
  final String? coverUrl;

  /// 書的書源網址：網路封面照這個書源抓（[SourceCoverImage]）。
  final String? origin;

  /// 預設封面的星星與有聲書的音量條照書名放。
  final String bookName;

  /// 預設封面用它找書在書架上的位置（決定天空顏色）。
  final String? bookUrl;

  /// 書的類別，預設封面畫哪一種變體。
  final BookSourceKind kind;

  /// 頂端封面色最多透出的比例；其餘是底色。
  static const double _strength = 0.32;

  /// 模糊半徑（邏輯像素）：比詳情頁封面寬度的三分之一還大，鋪滿頁寬後
  /// 只剩色塊，看不出封面的圖案或文字。
  static const double _blurSigma = 36;

  /// 模糊從圖的邊緣淡到看不見的距離（2.5 個標準差，剩不到 1%）。
  static const double _fadeLength = _blurSigma * 2.5;

  /// 解碼寬度：模糊後細節全失，用小圖省記憶體與解碼時間。
  static const int _decodeWidth = 64;

  /// 這個封面能不能鋪氛圍：只存在記憶體的資源（`memory://`）讀不到，
  /// 頁面就不顯示氛圍。沒有封面時鋪預設封面，所以可以。
  static bool supports(String? coverUrl) {
    final source = coverUrl?.trim();
    return source == null || source.isEmpty || _imageOf(source, null) != null;
  }

  static ImageProvider? _imageOf(String source, String? origin) {
    final ImageProvider provider;
    if (source.startsWith('local://')) {
      provider = FileImage(File(source.replaceFirst('local://', '')));
    } else if (source.startsWith('file://')) {
      provider = FileImage(File(Uri.parse(source).toFilePath()));
    } else if (source.startsWith('http://') || source.startsWith('https://')) {
      provider = origin != null && origin.isNotEmpty
          ? SourceCoverImage(source, origin)
          : CachedNetworkImageProvider(source);
    } else {
      return null;
    }
    return CoverSizedImage(provider, width: _decodeWidth);
  }

  /// 預設封面照詳情頁封面的比例畫，再跟封面圖一樣放大裁切鋪滿。
  Widget _defaultCover() => FittedBox(
    fit: BoxFit.cover,
    clipBehavior: Clip.hardEdge,
    child: SizedBox(
      width: BookInfoHeader.coverWidth,
      height: BookInfoHeader.coverHeight,
      child: DefaultBookCover(bookName: bookName, bookUrl: bookUrl, kind: kind),
    ),
  );

  Widget _cover() {
    final source = coverUrl?.trim();
    final image = source == null || source.isEmpty
        ? null
        : _imageOf(source, origin);
    if (image == null) return _BlurredOnce(child: _defaultCover());
    return Image(
      // 同一本書改用存好的副本時保留原圖，換書時不能沿用上一本的背景。
      key: ValueKey(bookUrl?.isNotEmpty == true ? bookUrl : (bookName, kind)),
      image: image,
      fit: BoxFit.cover,
      gaplessPlayback: true,
      // 讀不到圖時詳情頁封面畫預設封面，氛圍也跟著用它。
      errorBuilder: (context, error, stackTrace) =>
          _BlurredOnce(child: _defaultCover()),
      frameBuilder: (context, child, frame, synchronous) => _AmbienceFrame(
        ready: frame != null,
        child: _BlurredOnce(child: child),
      ),
    );
  }

  @override
  Widget build(BuildContext context) =>
      IgnorePointer(child: ExcludeSemantics(child: _cover()));
}

/// 把 [child] 大幅模糊、壓淡後存成一張圖來畫；[child] 重畫或大小變了才重做。
///
/// 引擎不會留住模糊的結果：直接放 [ImageFiltered] 的話，頁面進場與捲動時每一格
/// 都要重新模糊一次。
///
/// [child] 往上、左右各多鋪 [BookCoverAmbience._fadeLength]，那幾邊的模糊不會
/// 淡掉；下緣提早同樣的距離結束，模糊自己往下淡成全透明。這一區的邊界因此沒有
/// 任何顏色：往下拉回彈時整頁會被縮放取樣，邊界若是一層實色蓋在模糊圖上，那一列
/// 會透出模糊圖，在書名上方畫出一條線。
class _BlurredOnce extends SingleChildRenderObjectWidget {
  const _BlurredOnce({required Widget super.child});

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderBlurredOnce(MediaQuery.devicePixelRatioOf(context));

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderBlurredOnce renderObject,
  ) => renderObject.pixelRatio = MediaQuery.devicePixelRatioOf(context);
}

class _RenderBlurredOnce extends RenderBox
    with RenderObjectWithChildMixin<RenderBox> {
  _RenderBlurredOnce(this._pixelRatio);

  double _pixelRatio;
  set pixelRatio(double value) {
    if (value == _pixelRatio) return;
    _pixelRatio = value;
    markNeedsPaint();
  }

  ui.Image? _image;

  // [paint] 只在 [child] 重畫或大小變了時執行，位置變了不會。
  @override
  bool get isRepaintBoundary => true;

  @override
  bool get sizedByParent => true;

  @override
  Size computeDryLayout(BoxConstraints constraints) => constraints.biggest;

  @override
  void performLayout() => child?.layout(
    BoxConstraints.tightFor(
      width: size.width + BookCoverAmbience._fadeLength * 2,
      height: size.height,
    ),
  );

  @override
  void paint(PaintingContext context, Offset offset) {
    _image?.dispose();
    _image = null;
    if (child == null || size.isEmpty) return;
    final image = _image = _blur(child!);
    context.canvas.drawImageRect(
      image,
      Offset.zero & Size(image.width.toDouble(), image.height.toDouble()),
      offset & size,
      Paint()..filterQuality = FilterQuality.low,
    );
  }

  ui.Image _blur(RenderBox child) {
    final area = Offset.zero & size;
    final strength = OpacityLayer(
      alpha: ui.Color.getAlphaFromOpacity(BookCoverAmbience._strength),
    );
    final blur = ImageFilterLayer(
      imageFilter: ui.ImageFilter.blur(
        sigmaX: BookCoverAmbience._blurSigma,
        sigmaY: BookCoverAmbience._blurSigma,
        tileMode: TileMode.decal,
      ),
    )..append(strength);
    final root = OffsetLayer()..append(blur);
    PaintingContext(strength, area.inflate(BookCoverAmbience._fadeLength))
      ..paintChild(
        child,
        const Offset(
          -BookCoverAmbience._fadeLength,
          -BookCoverAmbience._fadeLength,
        ),
      )
      // 和 [SnapshotWidget] 同一個做法。
      // ignore: invalid_use_of_protected_member
      ..stopRecordingIfNeeded();
    final image = root.toImageSync(area, pixelRatio: _pixelRatio);
    root.dispose();
    return image;
  }

  @override
  void dispose() {
    _image?.dispose();
    super.dispose();
  }
}

/// 換檔會重設格號，但 gaplessPlayback 還畫著上一格。只等第一次出圖，
/// 同步命中一開始就可見。改畫預設封面或讀取失敗時這一層隨圖片拆掉。
class _AmbienceFrame extends StatefulWidget {
  const _AmbienceFrame({required this.ready, required this.child});

  final bool ready;
  final Widget child;

  @override
  State<_AmbienceFrame> createState() => _AmbienceFrameState();
}

class _AmbienceFrameState extends State<_AmbienceFrame> {
  bool _shown = false;

  @override
  Widget build(BuildContext context) {
    if (widget.ready) _shown = true;
    return AnimatedOpacity(
      opacity: _shown ? 1 : 0,
      duration: AppMotion.fade,
      curve: AppMotion.fadeCurve,
      child: widget.child,
    );
  }
}
