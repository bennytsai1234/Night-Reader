import 'package:night_reader/core/background_work/background_work.dart';

/// 系統要它停或結束都不做事的背景工作：只拿來占住位子。
class IdleBackgroundJob implements BackgroundJob {
  @override
  void pauseFromSystem() {}

  @override
  void endFromSystem() {}

  @override
  void openFromNotification() {}
}
