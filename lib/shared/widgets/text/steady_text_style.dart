import 'package:flutter/material.dart';

/// 換深淺時預設字樣一次換好。
///
/// `Material`（`Scaffold`、`Drawer` 都是）會把預設字樣的顏色漸變 200 毫秒，
/// 底下用到預設字樣的字每一格都重建，和墨暈轉場擠在一起；半新半舊的字色也會
/// 露在暈開的圓裡（同 App 根部關掉主題漸變的理由）。包在它的正下方，值和漸變
/// 完一樣。
class SteadyTextStyle extends StatelessWidget {
  const SteadyTextStyle({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => DefaultTextStyle(
    style: Theme.of(context).textTheme.bodyMedium!,
    child: child,
  );
}
