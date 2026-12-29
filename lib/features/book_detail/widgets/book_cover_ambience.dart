import 'dart:io';
import 'dart:ui' show ImageFilter;

import 'package:cached_network_image/cached_network_image.dart';
import 'package:night_reader/shared/widgets/book/source_cover_image.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/shared/widgets/book/cover_sized_image.dart';
import 'package:night_reader/shared/widgets/book/default_book_cover.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';

import 'book_info_header.dart';

/// 書籍詳情頁頂的封面氛圍：封面大幅模糊放大，半透明鋪在頁首與封面後面，
/// 往下漸隱成全透明，露出底下分組清單的底色。封面圖有就用圖；沒有封面、
/// 圖載不到或統一封面時，用詳情頁畫的同一張預設封面（[DefaultBookCover]）。
///
/// 模糊只做一次：圖以很小的尺寸解碼，[ImageFiltered] 包在
/// [RepaintBoundary] 裡，捲動時只移動圖層，不重畫。強度壓在 [_strength]，
/// 而且呼叫端讓它在書名之前就完全漸隱成底色：書名與作者畫在純底色上，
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
    if (image == null) return _defaultCover();
    return Image(
      // 同一本書改用存好的副本時保留原圖，換書時不能沿用上一本的背景。
      key: ValueKey(bookUrl?.isNotEmpty == true ? bookUrl : (bookName, kind)),
      image: image,
      fit: BoxFit.cover,
      gaplessPlayback: true,
      // 讀不到圖時詳情頁封面畫預設封面，氛圍也跟著用它。
      errorBuilder: (context, error, stackTrace) => _defaultCover(),
      frameBuilder: (context, child, frame, synchronous) =>
          _AmbienceFrame(ready: frame != null, child: child),
    );
  }

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: ExcludeSemantics(
        child: RepaintBoundary(
          child: ClipRect(
            child: Stack(
              fit: StackFit.expand,
              clipBehavior: Clip.none,
              children: [
                // 圖往上、左右各多鋪 [_fadeLength]，那幾邊的模糊不會淡掉；下緣
                // 提早 [_fadeLength] 結束，模糊自己往下淡成全透明。這一區的
                // 邊界因此沒有任何顏色：往下拉回彈時整頁會被縮放取樣，邊界若是
                // 一層實色蓋在模糊圖上，那一列會透出模糊圖，在書名上方畫出一條線。
                Positioned(
                  left: -_fadeLength,
                  top: -_fadeLength,
                  right: -_fadeLength,
                  bottom: _fadeLength,
                  child: ImageFiltered(
                    imageFilter: ImageFilter.blur(
                      sigmaX: _blurSigma,
                      sigmaY: _blurSigma,
                      tileMode: TileMode.decal,
                    ),
                    // 只透出 [_strength]，其餘是底下頁面的底色。
                    child: Opacity(opacity: _strength, child: _cover()),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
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
