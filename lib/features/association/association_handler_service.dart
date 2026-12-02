import 'dart:async';

import 'package:night_reader/core/app_lock/app_lock.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:app_links/app_links.dart';
import 'package:receive_sharing_intent/receive_sharing_intent.dart';

import 'handlers/association_base.dart';
import 'handlers/uri_association_handler.dart';
import 'handlers/file_association_handler.dart';
import 'handlers/association_dialog_helper.dart';

export 'handlers/association_base.dart';
export 'handlers/uri_association_handler.dart';
export 'handlers/file_association_handler.dart';
export 'handlers/association_dialog_helper.dart';

/// AssociationHandlerService - 外部連結與分享處理服務 (重構後)
/// (原 Android ui/main/IntentHandler.kt)
class AssociationHandlerService extends AssociationBase
    with
        UriAssociationHandler,
        FileAssociationHandler,
        AssociationDialogHelper {
  static final AssociationHandlerService _instance =
      AssociationHandlerService._internal();
  factory AssociationHandlerService() => _instance;
  AssociationHandlerService._internal();

  Future<void> _launchSettled = Future.value();
  bool _initialized = false;
  bool _launchReady = false;
  BuildContext? _context;
  final Set<String> _pendingBeforeLaunch = {};

  @override
  void init(
    BuildContext context, {
    Future<void>? launchSettled,
    Function(BuildContext, Uri)? onUri,
    Function(BuildContext, List<dynamic>)? onMedia,
  }) {
    // 同一個頁面重複 init（例如外層重建）不重訂閱，外面來的內容才不會
    // 處理兩次；換了頁面才重新接。
    if (_initialized && identical(_context, context)) return;
    if (_initialized) dispose();
    _initialized = true;
    _context = context;
    _launchSettled = launchSettled ?? Future.value();
    _launchReady = false;

    appLinks = AppLinks();

    // 1. Deep Link (legado://、yuedu://)：app_links 6 起這個串流也會送出開啟
    // App 的那個連結，不另外呼叫 getInitialLink()，否則冷啟動會跳兩次匯入。
    // 開 App 的進場還沒播完時先等它（[_waitForLaunch]）：外面來的內容不在
    // 進場途中推頁面（ADR 0025、0093）。「離開時」選了會解鎖的選項時也等
    // 解鎖、鎖的畫面收掉（ADR 0083）。
    linkSubscription = appLinks.uriLinkStream.listen((uri) async {
      if (!await _waitForLaunch('uri:$uri')) return;
      if (context.mounted) handleUri(context, uri);
    });

    // 2. Sharing Intent (File/Text)
    sharedMediaSubscription = ReceiveSharingIntent.instance
        .getMediaStream()
        .listen((value) async {
          if (!await _waitForLaunch(_mediaKey(value))) return;
          if (context.mounted) unawaited(handleSharedMedia(context, value));
        }, onError: (err) => AppLog.e('SharingIntent error: $err', error: err));

    // Check initial intents
    // Initial-intent futures are intentionally fire-and-forget because this
    // lifecycle hook cannot delay the first frame.  They still need explicit
    // error handlers: a plugin failure here otherwise becomes an uncaught
    // asynchronous error during startup.
    ReceiveSharingIntent.instance.getInitialMedia().then(
      (value) async {
        if (value.isEmpty) return;
        if (!await _waitForLaunch(_mediaKey(value))) return;
        if (context.mounted) unawaited(handleSharedMedia(context, value));
      },
      onError: (Object error, StackTrace stackTrace) {
        AppLog.e(
          'Initial sharing intent failed: $error',
          error: error,
          stackTrace: stackTrace,
        );
      },
    );
  }

  /// 等開 App 的進場結束（書架第一次載入與解鎖都在進場的準備工作裡）才
  /// 處理外面來的內容；進場還在播時不要推頁面、跳匯入框。進場前同一份內容
  /// 被平台回報兩次時只留一次。
  Future<bool> _waitForLaunch(String key) async {
    final beforeLaunch = !_launchReady;
    if (beforeLaunch && !_pendingBeforeLaunch.add(key)) return false;
    await AppLock.instance.whenOpen();
    await _launchSettled;
    _launchReady = true;
    if (beforeLaunch) _pendingBeforeLaunch.remove(key);
    return true;
  }

  /// 同一份分享內容的身分：型別、MIME 與路徑（或文字）都一樣才算同一份。
  static String _mediaKey(List<SharedMediaFile> media) => media
      .map((item) => '${item.type.name}|${item.mimeType ?? ''}|${item.path}')
      .join('\n');

  @override
  void dispose() {
    super.dispose();
    _initialized = false;
    _launchReady = false;
    _context = null;
    _pendingBeforeLaunch.clear();
  }
}
