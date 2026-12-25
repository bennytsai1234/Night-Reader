import 'dart:async';
import 'dart:io';

import 'package:audio_service_platform_interface/audio_service_platform_interface.dart';
import 'package:night_reader/core/models/source/book_source_logic.dart';
import 'package:night_reader/core/playback/now_playing_artwork.dart';

/// 不畫封面：給絕對路徑的 file 網址，audio_service 直接讀檔、不連網。
class NoArtwork extends NowPlayingArtwork {
  @override
  Future<Uri> resolve(
    String? coverSource,
    String bookName, {
    BookSourceKind kind = BookSourceKind.novel,
    String? origin,
  }) async => Uri.file(
    '${Directory.systemTemp.path}${Platform.pathSeparator}cover.png',
  );
}

/// 開媒體工作階段時一直不回應的系統。
class SilentAudioPlatform extends AudioServicePlatform {
  final _never = Completer<void>();

  @override
  void setHandlerCallbacks(AudioHandlerCallbacks callbacks) {}

  @override
  Future<void> configure(ConfigureRequest request) => _never.future;
}
