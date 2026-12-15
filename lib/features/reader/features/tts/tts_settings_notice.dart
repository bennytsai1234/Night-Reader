import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';

/// 朗讀面板與設定頁共用，儲存失敗時朗讀服務已還原數值。
void reportTtsSaveFailure(BuildContext context, Future<void> save) {
  unawaited(
    save.catchError((Object error, StackTrace stack) {
      final message = failureMessage('儲存朗讀設定', error, stack);
      if (context.mounted) {
        AppNotice.maybeOf(context)?.show('$message，已恢復原本的值');
      }
    }),
  );
}
