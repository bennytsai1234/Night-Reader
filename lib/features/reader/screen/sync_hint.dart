import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';

/// 正文已經在畫面上之後才抓到另一台較新的進度：問要不要跳過去的那一則提示。
/// 小說與漫畫閱讀器共用，[L] 是各自的位置。
mixin SyncHint<W extends StatefulWidget, L extends Object> on State<W> {
  /// 問的時候畫面停在的位置；一移動、打開選單就收起提示。
  L? syncHintAt;

  NoticeHandle? _syncHintNotice;

  void offerSyncJump(L at, Future<void> Function() jump, String? chapterTitle) {
    final title = chapterTitle?.trim() ?? '';
    syncHintAt = at;
    _syncHintNotice?.close();
    _syncHintNotice = AppNotice.maybeOf(context)?.syncHint(
      title.isEmpty ? '另一台讀到較新的地方' : '另一台讀到：$title',
      action: (label: context.ui('跳過去'), onPressed: () => unawaited(jump())),
      resume: true,
    );
  }

  void dismissSyncHint() {
    syncHintAt = null;
    _syncHintNotice?.close();
    _syncHintNotice = null;
  }
}
