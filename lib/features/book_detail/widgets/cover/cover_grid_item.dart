import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart' show SynchronousFuture;
import 'package:flutter/material.dart';
import 'package:night_reader/core/engine/web_book/cover_fetcher.dart';
import 'package:night_reader/core/models/search/search_book.dart';
import 'package:night_reader/core/storage/source_cover_loader.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/book/book_cover_widget.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';

import '../../book_detail_provider.dart';
import '../../change_cover_sheet.dart';

class CoverGridItem extends StatefulWidget {
  final AggregatedSearchBook result;

  const CoverGridItem({super.key, required this.result});

  @override
  State<CoverGridItem> createState() => _CoverGridItemState();
}

class _CoverGridItemState extends State<CoverGridItem> {
  SearchBook get _book => widget.result.book as SearchBook;
  late final _cover = _book.cover;
  late final _preview = switch (_cover) {
    final cover? when CoverFetcher.isNetworkCover(cover.url) => _CoverPreview(
      cover,
    ),
    _ => null,
  };
  Future<Uint8List?>? _displayed;
  bool _failed = false;

  void _choose() {
    if (_book.bookUrl == 'use_default_cover') {
      applyCoverFromSheet(context, '');
      return;
    }
    final cover = _cover;
    if (cover == null || _failed) {
      AppNotice.of(context).show(BookDetailProvider.coverUnavailable);
      return;
    }
    if (_preview != null && _displayed == null) return;
    applyCoverFromSheet(
      context,
      cover.url,
      origin: cover.origin,
      displayed: _displayed,
    );
  }

  Widget _picture(_CoverPreview? preview, {bool failed = false}) {
    final cover = _cover;
    return BookCoverWidget(
      coverUrl: failed ? null : cover?.url,
      preview: preview,
      origin: cover?.origin,
      bookName: _book.name,
      author: _book.author,
      kind: _book.bookKind,
      width: double.infinity,
      height: double.infinity,
      borderRadius: AppRadius.cardSm,
      onShown: (_) {
        _failed = false;
        _displayed = preview?.bytes;
      },
      onFailed: (_) => _failed = true,
      onTooLarge: (_) => _failed = true,
    );
  }

  Widget _buildPreview() {
    final preview = _preview;
    if (preview == null) return _picture(null);
    return FutureBuilder<File>(
      future: preview.request.file,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const SkeletonBox(
            width: double.infinity,
            borderRadius: AppRadius.cardSm,
          );
        }
        if (snapshot.hasError) _failed = true;
        return _picture(preview, failed: snapshot.hasError);
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final isDefault = _book.bookUrl == 'use_default_cover';
    final chrome = AppChrome.of(context);
    return PressScale(
      scale: 0.95,
      onTap: _choose,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: isDefault
                ? ClipRRect(
                    borderRadius: AppRadius.cardSm,
                    child: Container(
                      color: Theme.of(context).colorScheme.primary
                          .withValues(alpha: 0.1),
                      child: Center(
                        child: Icon(
                          Icons.settings_backup_restore,
                          color: Theme.of(context).colorScheme.primary,
                          size: 32,
                        ),
                      ),
                    ),
                  )
                : _buildPreview(),
          ),
          const SizedBox(height: 4),
          DragOverflowText(
            child: UiText(
              isDefault ? '恢復預設' : (_book.originName ?? '未知來源'),
              // 書源名稱照原文（ADR 0066）。
              translate: isDefault || _book.originName == null,
              style: AppTextStyles.labelXs.copyWith(color: chrome.sectionText),
              maxLines: 1,
            ),
          ),
        ],
      ),
    );
  }
}

/// 預覽、存檔與損壞比對都用這次讀出的原圖，檔案被換掉也不會讀到另一張。
class _CoverPreview extends ImageProvider<Object> {
  _CoverPreview(CoverRef cover)
    : request = SourceCoverRequest(cover.url, cover.origin);

  final SourceCoverRequest request;
  late final bytes = request.file.then((file) => file.readAsBytes());

  // 重開面板即使檔名相同也是另一次預覽。圖片快取的鍵不留著原圖。
  final _key = Object();

  @override
  Future<Object> obtainKey(ImageConfiguration configuration) =>
      SynchronousFuture(_key);

  // 讀檔失敗沒有可比對的內容。解碼失敗則等清理完成才顯示預設圖，避免
  // 面板立即重開時又讀到同一份壞檔。
  Future<T> _decode<T>(Future<T> Function() decode) async {
    try {
      return await decode();
    } catch (error) {
      await request.discardBroken(await bytes, error);
      rethrow;
    }
  }

  Future<ui.Codec> _open(ImageDecoderCallback decode) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(await bytes);
    return _PreviewCodec(await _decode(() => decode(buffer)), this);
  }

  @override
  ImageStreamCompleter loadImage(Object key, ImageDecoderCallback decode) =>
      MultiFrameImageStreamCompleter(codec: _open(decode), scale: 1);
}

/// 圖片開頭完整也可能解不出第一幀。沿用畫面本來就要解的那一幀，之後
/// 播放動圖與圖片快取都不必留著預覽的原檔。
class _PreviewCodec implements ui.Codec {
  _PreviewCodec(this._codec, this._preview);

  final ui.Codec _codec;
  _CoverPreview? _preview;

  @override
  Future<ui.FrameInfo> getNextFrame() {
    final preview = _preview;
    _preview = null;
    return preview == null
        ? _codec.getNextFrame()
        : preview._decode(_codec.getNextFrame);
  }

  @override
  int get frameCount => _codec.frameCount;

  @override
  int get repetitionCount => _codec.repetitionCount;

  @override
  void dispose() => _codec.dispose();
}
