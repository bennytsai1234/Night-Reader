import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';
import 'package:night_reader/core/storage/source_cover_loader.dart';

/// 書源的網路封面（[SourceCoverLoader]）：照書的書源 [origin] 抓 [url]。
@immutable
class SourceCoverImage extends ImageProvider<String> {
  SourceCoverImage(this.url, this.origin);

  final String url;
  final String origin;
  late final _request = SourceCoverRequest(url, origin);

  Future<bool> isOnDevice() => _request.isOnDevice();

  @override
  Future<String> obtainKey(ImageConfiguration configuration) =>
      // 圖片快取只記身分，不因此留著整份書源規則與讀檔結果。
      SynchronousFuture(SourceCoverLoader.sourceKey(origin, url));

  @override
  ImageStreamCompleter loadImage(String key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(
        codec: _load(decode),
        scale: 1,
        debugLabel: url,
      );

  Future<ui.Codec> _load(ImageDecoderCallback decode) async {
    final bytes = await (await _request.file).readAsBytes();
    try {
      return await decode(await ui.ImmutableBuffer.fromUint8List(bytes));
    } catch (error) {
      await _request.discardBroken(bytes, error);
      rethrow;
    }
  }

  @override
  bool operator ==(Object other) =>
      other is SourceCoverImage && other.url == url && other.origin == origin;

  @override
  int get hashCode => Object.hash(url, origin);
}
