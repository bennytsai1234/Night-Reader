import 'dart:async';

import 'package:logger/logger.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ai_repair/ai_chat_client.dart';
import '../ai_repair/ai_repair_settings.dart';
import '../ai_replace_rule/ai_replace_rule_generator.dart';
import '../network/source_tls.dart';
import '../network/network_service.dart';
import '../database/app_database.dart';
import '../playback/tts_service.dart';
import '../source_check/check_source_service.dart';
import '../app_update/app_version.dart';
import '../diagnostics/crash_handler.dart';
import '../engine/source_isolate/source_isolate.dart';
import 'injection.dart';

/// Dependency Injection Setup
/// 註冊所有全域服務與單例
Future<void> configureDependencies() async {
  // 1. 日誌服務 (優先註冊)
  getIt.registerSingleton<Logger>(
    Logger(
      printer: PrettyPrinter(
        methodCount: 0, // 設為 0 以隱藏日誌產生的原始碼行號資訊 (#0, #1)
        errorMethodCount: 5,
        lineLength: 80,
        colors: true,
        printEmojis: true,
        dateTimeFormat: DateTimeFormat.onlyTimeAndSinceStart,
        noBoxingByDefault: true, // 預設不畫框框，讓日誌更緊湊
      ),
    ),
  );

  // 2. 核心資料庫與 DAO
  registerDatabase(AppDatabase());

  // 3. 其它核心服務註冊
  getIt.registerSingleton<NetworkService>(NetworkService());
  useSourceConnectionForCovers();
  getIt.registerSingleton<TTSService>(TTSService());
  getIt.registerLazySingleton<CheckSourceService>(CheckSourceService.new);
  getIt.registerFactoryParam<AiReplaceRuleGenerator, AiService, void>(
    (service, _) => AiReplaceRuleGenerator(AiChatClient(service)),
  );

  // 預先載入 SharedPreferences，讓 SettingsProvider / BookshelfProvider 建構時同步讀取，消除第一幀閃爍
  final prefs = await SharedPreferences.getInstance();
  getIt.registerSingleton<SharedPreferences>(prefs);

  // 4. 初始化啟動所需服務。
  await Future.wait([
    CrashHandler.init(),
    getIt<NetworkService>().init(),
    AppVersion.current(),
  ]);

  // 書源的抓取與解析改在書源 isolate（只有 App 的主 isolate 會開，見
  // [SourceIsolate.enabled]）；不等它開好，第一個書源工作才會等。
  SourceIsolate.start();

  // 朗讀引擎現在就開始開，和讀書架、載字典同時進行。開 App 的進場在底色
  // 時只等系統播放資訊的媒體工作階段（[SystemPlayback.ready]），不等引擎。
  unawaited(getIt<TTSService>().init());
}
