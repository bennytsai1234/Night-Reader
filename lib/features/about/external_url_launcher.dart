import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:night_reader/core/app_lock/app_lock.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';

Future<bool> launchExternalUrlWithFeedback(
  BuildContext context,
  String url, {
  Future<bool> Function(Uri uri)? launcher,
}) async {
  String errorMessage;
  try {
    final uri = Uri.parse(url);
    // 夜讀自己打開的瀏覽器，回來不算離開（ADR 0083）。
    if (launcher == null) await AppLock.instance.markOwnExcursion();
    final opened = launcher == null
        ? await launchUrl(uri, mode: LaunchMode.externalApplication)
        : await launcher(uri);
    if (opened) {
      return true;
    }
    errorMessage = failureMessage('開啟連結', '找不到能開啟此連結的應用程式');
  } catch (error, stackTrace) {
    errorMessage = failureMessage('開啟連結', error, stackTrace);
  }
  if (launcher == null) await AppLock.instance.clearOwnExcursion();

  if (!context.mounted) return false;
  final notices = AppNotice.of(context);
  notices.show(
    errorMessage,
    action: (
      label: context.ui('複製連結'),
      onPressed: () async {
        try {
          await Clipboard.setData(ClipboardData(text: url));
          notices.show('已複製連結');
        } catch (error, stackTrace) {
          notices.show(failureMessage('複製連結', error, stackTrace));
        }
      },
    ),
  );
  return false;
}
