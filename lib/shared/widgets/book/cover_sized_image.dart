import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/shared/widgets/reader_image_decoder.dart';

/// 封面在圖片快取裡的鍵：原圖，與要蓋滿的寬高、像素上限。
typedef CoverSizedKey = ({
  Object image,
  int? width,
  int? height,
  int? maxPixels,
});

/// 動圖超過這一格的預算，換到較大的格子仍可能顯示。
final class CoverSlotTooSmall extends ResourceLimitException {
  CoverSlotTooSmall() : super('動圖超過封面格子的像素上限');
}

/// 封面照畫的大小縮小解碼，維持原圖比例：縮到剛好蓋滿 [width]×[height]，超出
/// 的由 [BoxFit.cover] 置中裁掉（同 Legado 的 `centerCrop`）；只給一邊時照那
/// 一邊縮。不放大比書封小的圖。[ResizeImage] 兩邊都給時會把圖硬縮成那個寬高，
/// 正方形與橫式封面會被壓扁。
///
/// 極寬、極高的圖要蓋滿書封，另一邊會有上萬像素，再照比例縮到長邊與
/// [maxPixels] 以內，畫出來略糊。原圖太大與多格的大圖由 [ReaderImageDecoder]
/// 擋下（ADR 0094），照載不到處理。
class CoverSizedImage extends ImageProvider<CoverSizedKey> {
  const CoverSizedImage(this.image, {this.width, this.height, this.maxPixels});

  /// 畫在書封格子裡的封面；格子哪一邊不知道就給 null。清單會同時顯示很多張，
  /// 一張最多用格子像素的 [slotBudget] 倍：一般橫式封面不會碰到。
  factory CoverSizedImage.slot(ImageProvider image, {int? width, int? height}) {
    // 只知道一邊時當成正方形的格子算，直式的書封也夠用。
    final (w, h) = (width ?? height, height ?? width);
    return CoverSizedImage(
      image,
      width: width,
      height: height,
      maxPixels: w == null || h == null ? null : slotBudget * w * h,
    );
  }

  static const int slotBudget = 4;
  static const double detailWidth = 108;
  static const double detailHeight = 152;

  /// 替換舊檔前先試讀一幀。尺寸和詳情頁共用，靜圖只試讀一個像素；
  /// 動圖會略過縮圖要求，要在讀第一幀之前就按原圖大小檢查。
  static Future<void> checkForDetail(Uint8List bytes) async {
    final ratio =
        ui.PlatformDispatcher.instance.implicitView?.devicePixelRatio ?? 1;
    final pixels =
        slotBudget *
        (detailWidth * ratio).ceil() *
        (detailHeight * ratio).ceil();
    final codec = await _open(
      await ui.ImmutableBuffer.fromUint8List(bytes),
      decode: ui.instantiateImageCodecWithSize,
      limit: pixels,
      resize: (_, _) => const ui.TargetImageSize(width: 1, height: 1),
    );
    try {
      (await codec.getNextFrame()).image.dispose();
    } finally {
      codec.dispose();
    }
  }

  static Future<ui.Codec> _open(
    ui.ImmutableBuffer buffer, {
    required ImageDecoderCallback decode,
    required int? limit,
    required ui.TargetImageSizeCallback resize,
  }) async {
    late bool overBudget;
    final decoder = await ReaderImageDecoder.open(
      buffer,
      decode: (buffer, {getTargetSize}) => decode(
        buffer,
        getTargetSize: (width, height) {
          // 先檢查原圖上限，封面的縮圖尺寸另按格子決定。
          getTargetSize!(width, height);
          overBudget = limit != null && width * height > limit;
          return resize(width, height);
        },
      ),
    );
    if (overBudget && decoder.codec.frameCount > 1) {
      decoder.codec.dispose();
      throw CoverSlotTooSmall();
    }
    return decoder.codec;
  }

  /// 長邊的上限，同 [ReaderImageDecoder]：再長會超出貼圖尺寸。
  static const int maxSide = 8192;

  final ImageProvider image;
  final int? width;
  final int? height;
  final int? maxPixels;

  @override
  Future<CoverSizedKey> obtainKey(ImageConfiguration configuration) => image
      .obtainKey(configuration)
      .then(
        (key) =>
            (image: key, width: width, height: height, maxPixels: maxPixels),
      );

  @override
  ImageStreamCompleter loadImage(
    CoverSizedKey key,
    ImageDecoderCallback decode,
  ) {
    final stream = image.loadImage(
      key.image,
      (buffer, {getTargetSize}) => _open(
        buffer,
        decode: decode,
        limit: key.maxPixels,
        resize: (width, height) => _targetSize(key, width, height),
      ),
    );
    // 同 [ResizeImage]：失敗時清掉這個鍵，下次顯示重新載入。
    stream.addEphemeralErrorListener((_, _) {
      scheduleMicrotask(() => PaintingBinding.instance.imageCache.evict(key));
    });
    return stream;
  }

  static ui.TargetImageSize _targetSize(CoverSizedKey key, int w, int h) {
    final cover = math.min(
      1.0,
      math.max((key.width ?? 0) / w, (key.height ?? 0) / h),
    );
    // 兩邊都不知道時照原圖大小。
    var scale = cover == 0 ? 1.0 : cover;
    scale = math.min(scale, maxSide / math.max(w, h));
    if (key.maxPixels case final max?) {
      scale = math.min(scale, math.sqrt(max / (w * h)));
    }
    if (scale == 1) return const ui.TargetImageSize();
    // 剛好蓋滿時四捨五入，不差一個像素；被上限縮小的無條件捨去，不超過上限。
    int side(int length) => math.max(
      1,
      scale == cover ? (length * scale).round() : (length * scale).floor(),
    );
    var width = side(w), height = side(h);
    // 極細的圖把短邊補成 1 後，面積可能又超標。
    final limit = key.maxPixels;
    if (limit != null && width * height > limit) {
      if (width > height) {
        width = limit ~/ height;
      } else {
        height = limit ~/ width;
      }
    }
    return ui.TargetImageSize(width: width, height: height);
  }

  @override
  bool operator ==(Object other) =>
      other is CoverSizedImage &&
      other.image == image &&
      other.width == width &&
      other.height == height &&
      other.maxPixels == maxPixels;

  @override
  int get hashCode => Object.hash(image, width, height, maxPixels);
}
