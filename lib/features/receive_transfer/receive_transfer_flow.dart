import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/transfer/local_network_permission.dart';
import 'package:night_reader/core/transfer/receive_transfer_downloader.dart';
import 'package:night_reader/core/transfer/receive_transfer_metadata.dart';
import 'package:night_reader/core/transfer/receive_transfer_protocol.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/features/bookshelf/local_book_update_prompt.dart';
import 'package:night_reader/features/settings/sync_status_text.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/popups/app_bottom_sheet.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:provider/provider.dart';

/// `nightreader://receive?...`：PC 本地書庫「發送到手機」的接收流程。
Future<void> handleReceiveTransferUri(
  BuildContext context,
  Uri uri, {
  ReceiveTransferDownloader? downloader,
  Future<Book?> Function(
    BuildContext context,
    String path,
    ReceiveTransferRequest request,
  )?
  importReceivedBook,
  Future<void> Function(Book book, ReceiveTransferRequest request)?
  applyMetadata,
  Future<void> Function(BuildContext context)? refreshBookshelf,
  LocalNetworkPermissionGate? localNetworkPermission,
}) async {
  final ReceiveTransferRequest request;
  try {
    request = ReceiveTransferRequest.parse(uri);
  } on ReceiveTransferException catch (error) {
    if (!context.mounted) return;
    await _showReceiveError(context, error, title: '無法接收書籍');
    return;
  }

  if (!context.mounted) return;
  final confirmed = await showReceiveTransferConfirmSheet(context, request);
  if (confirmed != true || !context.mounted) return;

  final permission =
      await (localNetworkPermission ?? LocalNetworkPermissionGate())
          .ensureGranted(request.downloadUrl);
  if (!context.mounted) return;
  if (permission != LocalNetworkPermissionStatus.granted) {
    await _showReceiveError(
      context,
      const ReceiveTransferException(
        ReceiveTransferErrorKind.localNetworkPermission,
      ),
      title: '無法接收書籍',
    );
    return;
  }

  final downloaderInstance = downloader ?? ReceiveTransferDownloader();
  ReceiveTransferDownload? downloaded;
  while (downloaded == null) {
    if (!context.mounted) return;
    try {
      final result = await _downloadWithProgress(
        context,
        request,
        downloaderInstance,
      );
      if (result == null) return;
      downloaded = result;
    } on ReceiveTransferException catch (error) {
      if (!context.mounted) return;
      final retry = await _showReceiveError(
        context,
        error,
        title: '接收失敗',
        allowRetry: isRetryableReceiveTransferError(error),
      );
      if (!retry) return;
    }
  }
  if (!context.mounted) {
    await downloaded.cleanup();
    return;
  }

  try {
    final import = importReceivedBook ?? _defaultImport;
    Book? book;
    String? importFailure;
    try {
      book = await import(context, downloaded.file.path, request);
    } catch (error, stackTrace) {
      AppLog.e('接收 PC 傳書失敗：加入書架失敗', error: error, stackTrace: stackTrace);
      importFailure = userErrorReason(error);
      book = null;
    }
    if (book == null) {
      if (!context.mounted) return;
      await _showReceiveError(
        context,
        ReceiveTransferException(
          ReceiveTransferErrorKind.importFailed,
          detail: importFailure,
        ),
        title: '無法加入書架',
      );
      return;
    }

    try {
      if (applyMetadata != null) {
        await applyMetadata(book, request);
      } else {
        await ReceiveTransferMetadataService().apply(book, request);
      }
    } catch (error, stackTrace) {
      AppLog.e('接收 PC 傳書失敗：寫入書架資料失敗', error: error, stackTrace: stackTrace);
    }
    try {
      if (!context.mounted) return;
      if (refreshBookshelf != null) {
        await refreshBookshelf(context);
      } else {
        await context.read<BookshelfProvider>().loadBooks();
      }
    } catch (error, stackTrace) {
      AppLog.e('接收 PC 傳書失敗：重新載入書架失敗', error: error, stackTrace: stackTrace);
    }

    if (!context.mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: UiText('已加入書架：《${book.name}》')));
  } finally {
    await downloaded.cleanup();
  }
}

Future<Book?> _defaultImport(
  BuildContext context,
  String path,
  ReceiveTransferRequest request,
) {
  final bookshelf = context.read<BookshelfProvider>();
  return bookshelf.importReceivedLocalBook(
    path,
    name: request.name,
    author: request.author,
    askUpdate: (existing) => askLocalBookUpdate(context, existing),
  );
}

Future<bool> showReceiveTransferConfirmSheet(
  BuildContext context,
  ReceiveTransferRequest request,
) async {
  final result = await AppBottomSheet.showCustom<bool>(
    context: context,
    builder: (sheetContext) => AppBottomSheet(
      title: '接收書籍',
      trailing: GlassTextButton(
        label: '接收',
        emphasized: true,
        onPressed: () => Navigator.pop(sheetContext, true),
      ),
      children: [
        GroupedSection(
          margin: EdgeInsets.zero,
          topGap: AppSpacing.md,
          children: [
            GroupedRow(
              title: request.name,
              heading: true,
              translateTitle: false,
              showChevron: false,
              maxTitleLines: 3,
            ),
            if (request.author.isNotEmpty)
              GroupedRow(
                title: '作者',
                value: request.author,
                translateValue: false,
                showChevron: false,
              ),
            GroupedRow(
              title: '檔案大小',
              value: formatReceiveTransferSize(request.size),
              translateValue: false,
              showChevron: false,
            ),
          ],
        ),
      ],
    ),
  );
  return result == true;
}

Future<ReceiveTransferDownload?> _downloadWithProgress(
  BuildContext context,
  ReceiveTransferRequest request,
  ReceiveTransferDownloader downloader,
) async {
  final cancel = CancelToken();
  final progress = ValueNotifier<({String label, double? value})>((
    label: '正在連線電腦…',
    value: null,
  ));
  final dialog = showClosableAppAlert<bool>(
    context: context,
    barrierDismissible: false,
    builder: (dialogContext, _) => ValueListenableBuilder(
      valueListenable: progress,
      builder: (context, value, _) => AppAlert<bool>(
        title: '接收書籍',
        content: SyncProgressView(value: value.value, label: value.label),
        actions: const [AppAlertAction<bool>(label: '取消', value: true)],
      ),
    ),
  );
  unawaited(dialog.closed.whenComplete(cancel.cancel));
  try {
    final downloaded = await downloader.download(
      request,
      cancelToken: cancel,
      onProgress: (received, total) {
        final fraction = total > 0 ? (received / total).clamp(0.0, 1.0) : 0.0;
        progress.value = (
          label: '下載中 ${(fraction * 100).round()}%',
          value: fraction,
        );
      },
    );
    dialog.close();
    await dialog.closed;
    return downloaded;
  } catch (_) {
    final cancelled = cancel.isCancelled;
    dialog.close();
    await dialog.closed;
    if (cancelled) return null;
    rethrow;
  } finally {
    progress.dispose();
  }
}

Future<bool> _showReceiveError(
  BuildContext context,
  ReceiveTransferException error, {
  required String title,
  bool allowRetry = false,
}) async {
  final retry = await showAppAlert<bool>(
    context: context,
    title: title,
    message: receiveTransferErrorMessage(error),
    actions: [
      AppAlertAction<bool>(label: allowRetry ? '關閉' : '確定', value: false),
      if (allowRetry)
        const AppAlertAction<bool>(label: '重試', value: true, isDefault: true),
    ],
  );
  return retry == true;
}
