import 'dart:io';
import 'dart:typed_data';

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
  late final Future<File>? _preview = switch (_cover) {
    final cover? when CoverFetcher.isNetworkCover(cover.url) =>
      SourceCoverLoader.file(cover.url, cover.origin),
    _ => null,
  };
  Future<Uint8List?>? _displayed;
  bool _failed = false;

  // 只保留畫得出來的原圖，滑出格子時一起釋放。若快取已被清掉，存檔時
  // 仍可照給圖的書源重抓，重新驗證能畫出來才換圖。
  Future<Uint8List?> _remember(File file) async {
    try {
      return await file.readAsBytes();
    } on FileSystemException {
      return null;
    }
  }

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

  // 先拿到圖片快取裡的原檔，預覽與存檔都用這一份，不用縮小過的縮圖。
  Widget _picture(File? file, {bool failed = false}) {
    final cover = _cover;
    return BookCoverWidget(
      coverUrl: failed
          ? null
          : file == null
          ? cover?.url
          : 'local://${file.path}',
      origin: cover?.origin,
      bookName: _book.name,
      author: _book.author,
      kind: _book.bookKind,
      width: double.infinity,
      height: double.infinity,
      borderRadius: AppRadius.cardSm,
      onShown: (_) {
        _failed = false;
        if (file != null) _displayed = _remember(file);
      },
      onFailed: (_) => _failed = true,
      onTooLarge: (_) => _failed = true,
    );
  }

  Widget _buildPreview() {
    if (_preview == null) return _picture(null);
    return FutureBuilder<File>(
      future: _preview,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const SkeletonBox(
            width: double.infinity,
            borderRadius: AppRadius.cardSm,
          );
        }
        if (snapshot.hasError) _failed = true;
        return _picture(snapshot.data, failed: snapshot.hasError);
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
