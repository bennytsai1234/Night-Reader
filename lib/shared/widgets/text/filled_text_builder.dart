import 'package:flutter/material.dart';

/// 輸入框「有沒有填」（去掉空白後有字）：沒填就不能送出的按鈕與鍵盤完成鍵
/// 都看這一個，送出鈕灰掉、完成鍵不送出，做法同一種。
extension FilledText on TextEditingController {
  bool get isFilled => text.trim().isNotEmpty;
}

/// 輸入框每變一次就重建 [builder]，[filled] 是目前有沒有填：拿來決定送出鈕
/// 灰不灰（`enabled: filled`、`onPressed: filled ? submit : null`）。
/// 分組清單裡的一列用 [ValueListenableBuilder] 包、看 [FilledText.isFilled]：
/// 進場骨架穿得過去，照那一列畫。
class FilledTextBuilder extends StatelessWidget {
  FilledTextBuilder({
    super.key,
    required TextEditingController controller,
    required this.builder,
  }) : controllers = [controller];

  /// 好幾格都要填：全部有字才算填了。
  const FilledTextBuilder.all({
    super.key,
    required this.controllers,
    required this.builder,
  });

  final List<TextEditingController> controllers;
  final Widget Function(BuildContext context, bool filled) builder;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge(controllers),
      builder: (context, _) =>
          builder(context, controllers.every((field) => field.isFilled)),
    );
  }
}
