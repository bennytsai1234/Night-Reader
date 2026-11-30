import 'dart:async';

import 'package:dio/dio.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:provider/provider.dart';

import '../import_content.dart';
import 'association_base.dart';

import 'package:night_reader/core/database/dao/replace_rule_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/features/replace_rule/widgets/replace_rule_import_sheet.dart';
import 'package:night_reader/core/backup/bookshelf_exchange_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/source/book_link_service.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/bookshelf/bookshelf_import_flow.dart';
import 'package:night_reader/features/settings/sync_status_text.dart';
import 'package:night_reader/features/source_manager/source_manager_provider.dart';
import 'package:night_reader/features/source_manager/widgets/import_preview_sheet.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';

/// AssociationHandlerService 的對話框與 UI 邏輯擴展
mixin AssociationDialogHelper on AssociationBase {
  /// 加入書架的連結找書用的（測試換成假的書源）。
  @visibleForTesting
  BookLinkService Function() bookLinks = BookLinkService.new;

  /// 打開找到的書的書籍詳情（測試換成記下開了哪本）。
  @visibleForTesting
  Future<void> Function(BuildContext context, Book book) openBookDetail =
      openBookDetailPage;

  /// 找書時開一個點外面關不掉的進度框，可以按「取消」或返回鍵收掉；收掉
  /// （含進度框被拿掉）就停掉正在抓的請求，什麼都不提示。
  @override
  Future<void> addBookFromLink(BuildContext context, String url) async {
    final cancel = CancelToken();
    final dialog = showClosableAppAlert<void>(
      context: context,
      barrierDismissible: false,
      builder: (context, _) => _CancelOnDispose(
        cancelToken: cancel,
        child: const AppAlert<bool>(
          title: '加入書架',
          content: SyncProgressView(value: null, label: '正在找書…'),
          actions: [AppAlertAction(label: '取消', value: true)],
        ),
      ),
    );
    unawaited(dialog.closed.whenComplete(cancel.cancel));

    Book? book;
    Object? failure;
    StackTrace? failureStack;
    try {
      book = await bookLinks().findBook(url, cancelToken: cancel);
    } catch (error, stackTrace) {
      failure = error;
      failureStack = stackTrace;
    }
    if (cancel.isCancelled) return;
    dialog.close();
    await dialog.closed;
    if (!context.mounted) return;
    if (book == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: UiText(switch (failure) {
            BookAlreadyOnShelfException(:final message) => message,
            _ => failureMessage('加入書架', failure!, failureStack),
          }),
        ),
      );
      return;
    }
    // 同 Legado：直接開書籍詳情，讀者看過簡介、目錄再決定要不要加入書架。
    await openBookDetail(context, book);
  }

  @override
  void showLinkImportDialog(
    BuildContext context,
    ImportContentKind kind,
    String url,
  ) {
    unawaited(_runImportDialog(context, kind, url, url: url));
  }

  @override
  Future<void> importUntypedLink(BuildContext context, String url) async {
    final uri = Uri.tryParse(url.trim());
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.isEmpty) {
      final message = failureMessage('讀取匯入內容', FormatException('無效的匯入網址', url));
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: UiText(message)));
      return;
    }
    // 沒標類型的連結從 App 外面來：先問一次，按了才下載。
    final confirmed = await showAppConfirm(
      context: context,
      title: '從這個網址匯入？',
      message: '$url\n下載後照內容匯入。',
      confirmLabel: '匯入',
    );
    if (!confirmed || !context.mounted) return;
    final String text;
    try {
      text = await SourceImportService().fetchImportTextFromUrl(url);
    } catch (error, stackTrace) {
      final message = failureMessage('讀取匯入內容', error, stackTrace);
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: UiText(message)));
      return;
    }
    if (!context.mounted) return;
    final detected = await detectImportContent(text);
    if (!context.mounted) return;
    if (detected == null) {
      _showUnrecognized(context, url);
      return;
    }
    // 書源、替換規則下載後直接進匯入預覽；書架照舊問一次，其他顯示不能匯入。
    final direct =
        detected.kind == ImportContentKind.bookSource ||
        detected.kind == ImportContentKind.replaceRule;
    unawaited(
      _runImportDialog(
        context,
        detected.kind,
        url,
        text: text,
        bookshelf: detected.bookshelf,
        ask: !direct,
      ),
    );
  }

  @override
  Future<void> importContent(
    BuildContext context,
    String label,
    String text,
  ) async {
    final detected = await detectImportContent(text);
    if (!context.mounted) return;
    if (detected == null) {
      _showUnrecognized(context, label);
      return;
    }
    unawaited(
      _runImportDialog(
        context,
        detected.kind,
        label,
        text: text,
        bookshelf: detected.bookshelf,
      ),
    );
  }

  /// 內容不是夜讀能匯入的格式。
  void _showUnrecognized(BuildContext context, String label) {
    unawaited(
      showAppAlert<void>(
        context: context,
        title: '無法辨識',
        message: '「$label」不是夜讀能匯入的格式。',
        actions: const [
          AppAlertAction(label: '關閉', value: null, isDefault: true),
        ],
      ),
    );
  }

  /// 問要不要匯入，按下後才匯入。[text] 是已經拿到的內容；沒有時（類型寫在
  /// 連結上）按下才從 [url] 下載。[bookshelf] 是判斷類型時已經解析好的書架檔。
  /// [ask] 是 false 時不再問（從外面來的連結已經問過），直接匯入。
  Future<void> _runImportDialog(
    BuildContext context,
    ImportContentKind kind,
    String label, {
    String? url,
    String? text,
    BookshelfFile? bookshelf,
    bool ask = true,
  }) async {
    final action = switch (kind) {
      ImportContentKind.bookSource => '匯入書源',
      ImportContentKind.replaceRule => '匯入替換規則',
      ImportContentKind.bookshelf => '匯入書架',
      ImportContentKind.rssSource || ImportContentKind.theme => null,
    };
    if (ask) {
      final confirmed = await showAppAlert<bool>(
        context: context,
        title: kind.title,
        message: '$label\n${kind.consequence}',
        actions: [
          if (action != null)
            AppAlertAction(label: action, value: true, isDefault: true),
          AppAlertAction(
            label: action == null ? '關閉' : '取消',
            value: false,
            isDefault: action == null,
          ),
        ],
      );
      if (confirmed != true || action == null || !context.mounted) return;
    } else if (action == null || !context.mounted) {
      return;
    }

    try {
      // 逐步呼叫會丟出原因的方法（網址、HTTP、JSON 錯誤），交給外層顯示
      // 「匯入書源失敗：原因」。
      final service = SourceImportService();
      final content = normalizeImportJson(
        text ?? await service.fetchImportTextFromUrl(url!),
      );
      final String message;
      switch (kind) {
        case ImportContentKind.bookSource:
          // 和書源管理同一段：開匯入預覽，這台改過、比檔案新的預設不覆蓋。
          if (!context.mounted) return;
          await importSourcesWithPreview(context, content, service: service);
          return;
        case ImportContentKind.bookshelf:
          if (!context.mounted) return;
          final file =
              bookshelf ?? await BookshelfExchangeService.parse(content);
          if (!context.mounted) return;
          message = await importBookshelfFile(context, file);
          if (!context.mounted) return;
          await context.read<BookshelfProvider>().loadBooks();
        case ImportContentKind.replaceRule:
          // 同書源：先開匯入預覽，這台已有的預設不勾。
          if (!context.mounted) return;
          await importReplaceRulesWithPreview(
            context,
            content,
            dao: getIt<ReplaceRuleDao>(),
          );
          return;
        case ImportContentKind.rssSource || ImportContentKind.theme:
          return;
      }
      if (!context.mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: UiText(message)));
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: UiText(failureMessage(action, error))));
    }
  }
}
// AI_PORT: GAP-INTENT-01 extracted from AssociationHandlerService

/// 打開 [book] 的書籍詳情。
Future<void> openBookDetailPage(BuildContext context, Book book) =>
    Navigator.of(
      context,
    ).push(MaterialPageRoute<void>(builder: (_) => BookDetailPage(book: book)));

/// 進度框被拿掉時（例如底下的畫面整個收掉）取消 [cancelToken]。
class _CancelOnDispose extends StatefulWidget {
  const _CancelOnDispose({required this.cancelToken, required this.child});

  final CancelToken cancelToken;
  final Widget child;

  @override
  State<_CancelOnDispose> createState() => _CancelOnDisposeState();
}

class _CancelOnDisposeState extends State<_CancelOnDispose> {
  @override
  void dispose() {
    widget.cancelToken.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
