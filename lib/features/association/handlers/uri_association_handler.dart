import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/features/receive_transfer/receive_transfer_flow.dart';

import '../import_content.dart';
import 'association_base.dart';

/// AssociationHandlerService 的 URI 解析邏輯擴展：legado:// 與 yuedu:// 照
/// Legado 的 `OnLineImportActivity`，一定要帶 `src`（沒有就不理），照路徑
/// 判斷類型，認不得的路徑下載後依內容判斷。
///
///   legado://import/{bookSource|rssSource|replaceRule}?src={url}
///   legado://import/addToBookshelf?src={一本書的詳情頁網址}：找書源、抓詳情後
///     打開書籍詳情（[addBookFromLink]）
///   yuedu://{booksource|rsssource|replace}/importonline?src={url}
///   其他路徑（例如 legado://import/auto?src={url}）：下載後依內容判斷
///
/// 訂閱源不支援，只告知。
mixin UriAssociationHandler on AssociationBase {
  void handleUri(BuildContext context, Uri uri) {
    AppLog.d('處理外部連結: $uri');

    final scheme = uri.scheme.toLowerCase();
    // iPhone 的「用夜讀開啟」由系統交給 App，app_links 收到的是 file://
    // （Android 的檔案開啟由分享套件那條處理，不在這裡重複匯入）。
    if (Platform.isIOS && scheme == 'file') {
      unawaited(handleOpenedFile(context, uri.toFilePath()));
      return;
    }
    if (scheme == 'nightreader') {
      if (uri.host.toLowerCase() == 'receive') {
        unawaited(handleReceiveTransferUri(context, uri));
      }
      return;
    }
    if (scheme != 'legado' && scheme != 'yuedu') return;
    final src = uri.queryParameters['src'];
    if (src == null || src.isEmpty) return;

    if (uri.path == '/addToBookshelf') {
      unawaited(addBookFromLink(context, src));
      return;
    }
    final kind = switch (uri.path) {
      '/bookSource' => ImportContentKind.bookSource,
      '/rssSource' => ImportContentKind.rssSource,
      '/replaceRule' => ImportContentKind.replaceRule,
      '/importonline' => switch (uri.host.toLowerCase()) {
        'booksource' => ImportContentKind.bookSource,
        'rsssource' => ImportContentKind.rssSource,
        'replace' => ImportContentKind.replaceRule,
        _ => null,
      },
      _ => null,
    };
    _dispatch(context, kind, src);
  }

  void _dispatch(BuildContext context, ImportContentKind? kind, String src) {
    if (kind == null) {
      unawaited(importUntypedLink(context, src));
    } else {
      showLinkImportDialog(context, kind, src);
    }
  }
}
