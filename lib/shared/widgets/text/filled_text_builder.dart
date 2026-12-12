import 'package:flutter/material.dart';

/// 輸入框「有沒有填」（去掉空白後有字）：沒填就不能送出的按鈕與鍵盤完成鍵
/// 都看這一個，送出鈕灰掉、完成鍵不送出，做法同一種。
extension FilledText on TextEditingController {
  bool get isFilled => text.trim().isNotEmpty;
}

/// 輸入框每變一次就重建 [builder]，[filled] 是目前有沒有填：拿來決定送出鈕
/// 灰不灰（`enabled: filled`、`onPressed: filled ? submit : null`）。
class FilledTextBuilder extends StatelessWidget {
  const FilledTextBuilder({
    super.key,
    required this.controller,
    required this.builder,
  });

  final TextEditingController controller;
  final Widget Function(BuildContext context, bool filled) builder;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<TextEditingValue>(
      valueListenable: controller,
      builder: (context, _, _) => builder(context, controller.isFilled),
    );
  }
}
