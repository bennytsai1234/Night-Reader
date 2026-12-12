import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';

/// 改到一半的表單（頁面或底部面板）的離開守門：改過就先問一次「放棄這次的
/// 修改？」，沒改過直接離開（docs/design/components.md「選單與提示」）。
///
/// 返回鍵、返回手勢、左上叉叉、點面板外面與往下拉都走 [Navigator.maybePop]，
/// 所以守一處就四條路一致。問的框是按返回跳出來的：再按一次返回就是放棄。
class DiscardChangesScope extends StatelessWidget {
  const DiscardChangesScope({
    super.key,
    required this.dirty,
    this.blocked = false,
    required this.child,
  });

  /// 有沒有改過；沒改過時直接離開。
  final bool dirty;

  /// 正在做不能打斷的事（例如儲存中）：不問、也不離開。
  final bool blocked;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return PopScope<Object?>(
      canPop: !dirty && !blocked,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop || blocked) return;
        if (await confirmDiscardChanges(context) && context.mounted) {
          Navigator.pop(context);
        }
      },
      child: child,
    );
  }
}

/// 「放棄這次的修改？」：放棄回傳 true，取消或點框外回傳 false。
Future<bool> confirmDiscardChanges(BuildContext context) => showAppConfirm(
  context: context,
  title: '放棄這次的修改？',
  confirmLabel: '放棄',
  destructive: true,
  irreversible: true,
  // 這個框是按返回跳出來的：再按一次返回就是真的要離開。
  backConfirms: true,
);
