import 'dart:async';
import 'dart:io';

import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/storage/import_text_file.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/core/local_book/local_book_formats.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

import 'association_base.dart';
import '../shared_text.dart';

import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/features/bookshelf/local_book_update_prompt.dart';

/// AssociationHandlerService 的檔案分享與解析邏輯擴展
mixin FileAssociationHandler on AssociationBase {
  Future<void> handleSharedMedia(
    BuildContext context,
    List<SharedMediaFile> media,
  ) async {
    for (final item in media) {
      final path = item.path;
      // 點了 legado://、yuedu:// 連結（ACTION_VIEW）時，分享套件也會把同一個
      // 連結回報成一筆 url；連結由 app_links 那條處理，這裡再處理一次會把網址
      // 當成檔案去讀，跳出「無法辨識」。
      if (item.type == SharedMediaType.url) continue;
      // 選字選單（Android PROCESS_TEXT）由 MainActivity 轉成帶這個類型的
      // 文字分享：一定是搜尋，就算選到的是一條網址也不匯入。
      if (item.type == SharedMediaType.text &&
          item.mimeType == processTextMimeType) {
        if (!context.mounted) return;
        await openSearchWithText(context, path);
        continue;
      }
      // text/plain 分享的可能是檔案（套件存成暫存檔，path 是檔案路徑），也可能
      // 是文字本身（path 就是那段文字）。
      final isFile =
          item.type != SharedMediaType.text || await File(path).exists();
      if (!context.mounted) return;
      if (!isFile) {
        // 不存在的絕對路徑是套件沒解析出檔案時給的 URI 路徑，不是分享的文字：
        // 例如帶 text/plain 類型的 yuedu:// 連結會變成 `/importonline`，
        // 連結本身由 app_links 處理。
        if (!p.posix.isAbsolute(path)) await _handleSharedText(context, path);
        continue;
      }
      AppLog.d('收到分享檔案: $path');
      final ext = p.extension(path).toLowerCase();
      final mime = item.mimeType?.toLowerCase();
      if (ext == '.json' || (ext.isEmpty && _isJsonMime(mime))) {
        await _handleSharedJsonFile(context, path);
      } else if (isSupportedLocalBookExtension(ext)) {
        await handleSharedBook(context, path);
      } else if (ext.isEmpty) {
        // Android 的檔案管理器可能只給 MIME、暫存檔沒有副檔名；照 MIME
        // 補上副檔名再走本地書匯入，和一般 TXT、EPUB 同一條。
        final suffix = _extensionForMime(mime);
        if (suffix == null) {
          _showUnsupportedFile(context, path);
        } else {
          await _importFileWithExtension(context, path, suffix);
        }
      } else {
        _showUnsupportedFile(context, path);
      }
    }
  }

  static bool _isJsonMime(String? mime) =>
      mime == 'application/json' || mime == 'text/json';

  /// 沒有副檔名時，MIME 說得出來的那一種本地書要補的副檔名。
  static String? _extensionForMime(String? mime) => switch (mime) {
    'text/plain' => '.txt',
    'application/epub+zip' => '.epub',
    _ => null,
  };

  Future<void> _importFileWithExtension(
    BuildContext context,
    String path,
    String extension,
  ) async {
    final target = File('$path$extension');
    try {
      await File(path).copy(target.path);
      if (!context.mounted) return;
      await handleSharedBook(context, target.path);
    } on FileSystemException catch (error, stackTrace) {
      final message = failureMessage('讀取檔案', error, stackTrace);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: UiText(message)));
    } finally {
      try {
        if (await target.exists()) await target.delete();
      } on FileSystemException {
        // 刪不掉不影響已經匯入的書；暫存檔留給系統清。
      }
    }
  }

  void _showUnsupportedFile(BuildContext context, String path) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(SnackBar(content: UiText('夜讀不能開啟這個檔案：${p.basename(path)}')));
  }

  Future<void> handleSharedBook(BuildContext context, String path) async {
    try {
      final fileName = p.basename(path);
      final imported = await context
          .read<BookshelfProvider>()
          .importLocalBookPath(
            path,
            askUpdate: (existing) => askLocalBookUpdate(context, existing),
          );
      if (!context.mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: UiText(imported ? '已將書籍加入書架：$fileName' : '加入書架失敗：$fileName'),
        ),
      );
    } catch (e) {
      AppLog.e('匯入分享的書籍失敗: $e', error: e);
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: UiText('匯入書籍失敗：${userErrorReason(e)}')));
    }
  }

  /// 從外面打開的檔案（iPhone 的「用夜讀開啟」）：TXT、EPUB 走本地書匯入，
  /// 書源檔先讀成文字再照匯入內容判斷。其他副檔名說不能開啟。
  @override
  Future<void> handleOpenedFile(BuildContext context, String path) async {
    final ext = p.extension(path).toLowerCase();
    if (ext == '.json') {
      await _handleSharedJsonFile(context, path);
    } else if (isSupportedLocalBookExtension(ext)) {
      await handleSharedBook(context, path);
    } else {
      _showUnsupportedFile(context, path);
    }
  }

  /// 分享的文字是網址時照沒寫類型的連結處理（下載後判斷），否則照匯入內容
  /// 判斷，不是能匯入的內容就當成書名帶進搜尋。
  Future<void> _handleSharedText(BuildContext context, String text) async {
    final trimmed = text.trim();
    final uri = Uri.tryParse(trimmed);
    if (uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty) {
      unawaited(importUntypedLink(context, trimmed));
    } else {
      await importSharedText(context, text);
    }
  }

  Future<void> _handleSharedJsonFile(BuildContext context, String path) async {
    final String content;
    try {
      content = await readImportTextFile(path);
    } catch (error, stackTrace) {
      final message = failureMessage('讀取檔案', error, stackTrace);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: UiText(message)));
      return;
    }
    if (!context.mounted) return;
    await importContent(context, p.basename(path), content);
  }
}
