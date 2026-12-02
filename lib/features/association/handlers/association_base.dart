import 'dart:async';

import 'package:flutter/material.dart';
import 'package:app_links/app_links.dart';

import '../import_content.dart';

/// AssociationHandlerService 的基礎狀態與生命週期定義
abstract class AssociationBase {
  late AppLinks appLinks;
  StreamSubscription? linkSubscription;
  StreamSubscription? sharedMediaSubscription;

  void init(
    BuildContext context, {
    required Function(BuildContext, Uri) onUri,
    required Function(BuildContext, List<dynamic>) onMedia,
  });

  /// 連結已經寫明類型（`legado://import/bookSource`、
  /// `yuedu://booksource/importonline`）時直接問要不要匯入，按下才下載。
  void showLinkImportDialog(
    BuildContext context,
    ImportContentKind kind,
    String url,
  );

  /// 沒寫類型的連結：先下載內容，再照 [detectImportContent] 判斷。
  Future<void> importUntypedLink(BuildContext context, String url);

  /// 加入書架的連結：[url] 是一本書的詳情頁網址，找到書源、抓到詳情後打開
  /// 這本書的書籍詳情（同 Legado `AddToBookshelfDialog`）。
  /// [restrictToPublicNetwork] 是貼上的網址加書用：找書的請求與轉址不因
  /// 對上的書源在區域網路而放寬（ADR 0093）。
  Future<void> addBookFromLink(
    BuildContext context,
    String url, {
    bool restrictToPublicNetwork = false,
  });

  /// 書架「加入」貼上的書的網址：只收 http、https，區域網路的位址不加入；
  /// 其餘和外部連結一樣找書源、抓詳情後打開書籍詳情（ADR 0093）。
  Future<void> addBookFromPaste(BuildContext context, String url);

  /// 已經拿到內容（分享的檔案或文字）：照 [detectImportContent] 判斷，判斷完
  /// 跳出對話框就結束（不等讀者按）。[label] 是對話框裡指稱這份內容的名字，
  /// 例如檔名。
  Future<void> importContent(BuildContext context, String label, String text);

  /// 分享進來的文字：是書源、替換規則、書架這類內容時照匯入處理，其他當成
  /// 書名帶進搜尋頁。
  Future<void> importSharedText(BuildContext context, String text);

  /// 把 [text] 當成搜尋關鍵字打開搜尋頁；去頭尾空白、只取第一行、最多
  /// 100 個字（[sharedSearchQuery]）。空白的不開。
  Future<void> openSearchWithText(BuildContext context, String text);

  /// 從外面打開的檔案（iPhone 的 `file://`）：照副檔名走本地書或書源匯入。
  Future<void> handleOpenedFile(BuildContext context, String path);

  void dispose() {
    linkSubscription?.cancel();
    sharedMediaSubscription?.cancel();
  }
}
