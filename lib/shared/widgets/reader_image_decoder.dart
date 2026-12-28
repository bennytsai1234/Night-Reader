import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/painting.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/exception/app_exception.dart';

/// 漫畫與全螢幕大圖都以實際圖檔的寬高決定解碼尺寸。縮圖的像素會取整，
/// 條漫排版仍用原始比例，才不會在圖載入後改變閱讀位置。
final class ReaderImageDecoder {
  const ReaderImageDecoder._(this.codec, this.aspectRatio, this.large);

  final ui.Codec codec;
  final double aspectRatio;
  final bool large;

  // 每像素以 4 位元組估算，一張 32 MiB，條漫同時預載三張約 96 MiB。
  // 長邊另外限 8192 像素，極細長的圖只看面積仍可能超出貼圖尺寸。
  static const _maxComicPixels = 8 * 1024 * 1024;
  static const _maxSide = 8192;

  // 有些格式需要先展開原圖才能縮放，單張中間圖以 128 MiB 估算。
  static const _maxSourcePixels = 32 * 1024 * 1024;

  /// 條漫在讀取前用頁面清單預估，解碼時再看實際尺寸。
  /// 第一次取線上圖片通常只有網址，未知尺寸也先逐張讀，避免多張原檔
  /// 都下載到記憶體後才開始排隊。
  static bool largeForComic(int? width, int? height) =>
      width == null ||
      height == null ||
      width <= 0 ||
      height <= 0 ||
      width > _maxSide ||
      height > _maxSide ||
      width * height > _maxComicPixels;

  /// [buffer] 交給解碼器收走，呼叫端用完 [codec] 後釋放。
  /// 條漫按 [comicWidth] 和預載上限縮圖；全螢幕一次只看一張，安全範圍內
  /// 保留靜圖的原始細節，雙指放大時仍看得到。
  static Future<ReaderImageDecoder> open(
    ui.ImmutableBuffer buffer, {
    int? comicWidth,
    ImageDecoderCallback decode = ui.instantiateImageCodecWithSize,
    ui.TargetImageSizeCallback? getTargetSize,
  }) async {
    late int width;
    late int height;
    late bool large;
    final codec = await decode(
      buffer,
      getTargetSize: (w, h) {
        if (w <= 0 || h <= 0 || h > _maxSourcePixels ~/ w) {
          throw _tooLarge(w, h);
        }
        width = w;
        height = h;
        large = largeForComic(w, h);
        final requested = getTargetSize?.call(w, h);
        final boundWidth = math.min(
          comicWidth ?? _maxSide,
          math.min(_maxSide, requested?.width ?? w),
        );
        final boundHeight = math.min(_maxSide, requested?.height ?? h);
        var scale = math.min(1.0, math.min(boundWidth / w, boundHeight / h));
        if (comicWidth != null && w * h > _maxComicPixels) {
          scale = math.min(scale, math.sqrt(_maxComicPixels / (w * h)));
        }
        if (scale == 1) return const ui.TargetImageSize();
        return ui.TargetImageSize(
          width: math.max(1, (w * scale).floor()),
          height: math.max(1, (h * scale).floor()),
        );
      },
    );
    // 多格圖片的解碼器會忽略目標尺寸，連第一格都會照原始大小展開。
    if (large && codec.frameCount > 1) {
      codec.dispose();
      throw _tooLarge(width, height);
    }
    return ReaderImageDecoder._(codec, height / width, large);
  }

  static ResourceLimitException _tooLarge(int width, int height) {
    AppLog.w('圖片尺寸超過上限：$width × $height');
    return ResourceLimitException('圖片尺寸太大，無法顯示');
  }
}
