import 'dart:async';
import 'dart:io';

import 'package:night_reader/core/app_lock/app_lock.dart';
import 'package:night_reader/shared/widgets/app_scroll_behavior.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/shared/widgets/app_lock_scope.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:workmanager/workmanager.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/foundation.dart';
import 'package:logger/logger.dart';

import 'core/constant/prefer_key.dart';
import 'core/backup/backup_service.dart';
import 'core/download/download_service.dart';
import 'core/sync/sync_service.dart';
import 'core/app_update/app_update_installer.dart';
import 'core/fonts/app_font.dart';
import 'core/input/native_touch.dart';
import 'core/fonts/font_library.dart';
import 'core/chinese/chinese_display.dart';
import 'core/chinese/ui_language.dart';
import 'core/di/configure_dependencies.dart';
import 'core/di/get_it.dart';
import 'core/database/dao/book_dao.dart';
import 'core/local_book/local_book_service.dart';
import 'core/storage/app_storage_paths.dart';
import 'core/storage/reader_layout_cache.dart';
import 'core/storage/temp_files.dart';
import 'app_providers.dart';
import 'shared/layout/tablet_text_scale.dart';
import 'shared/localization/app_localizations.dart';
import 'shared/theme/app_chrome.dart';
import 'shared/theme/app_style.dart';
import 'shared/theme/app_tokens.dart';
import 'shared/theme/custom_app_theme.dart';
import 'shared/navigation/transition_origin.dart';
import 'shared/navigation/app_page_transition.dart';
import 'shared/navigation/app_route_observer.dart';
import 'shared/navigation/open_book_routes.dart';
import 'shared/navigation/status_bar.dart';
import 'shared/theme/theme_reveal_scope.dart';
import 'features/association/association_handler_service.dart';
import 'features/association/continue_shortcut_opener.dart';
import 'features/settings/launch_screen_theme_sync.dart';
import 'features/settings/settings_provider.dart';
import 'features/settings/theme_settings_provider.dart';
import 'features/home/main_page.dart';
import 'features/home/startup_failure_panel.dart';
import 'core/engine/source_isolate/source_isolate.dart';
import 'core/network/cloudflare.dart';
import 'core/network/webview_cloudflare_solver.dart';
import 'core/diagnostics/app_log_service.dart';
import 'core/source_switch/auto_source_switch.dart';
import 'core/background_work/background_work.dart';
import 'core/platform/continue_shortcut.dart';
import 'core/read_books/read_book_recognizer.dart';
import 'core/storage/book_storage_service.dart';
import 'core/diagnostics/crash_handler.dart';
import 'core/startup/startup_retry_gate.dart';
import 'features/search/ai_find/ai_find_run.dart';
import 'features/search/search_provider.dart';
import 'features/search/background_search.dart';
import 'features/source_manager/ai_repair/repair_runs.dart';
import 'features/source_manager/source_check_job.dart';
import 'shared/widgets/animation_latency.dart';
import 'shared/widgets/skeleton/skeleton_text.dart';
import 'shared/navigation/root_navigator.dart';

import 'package:night_reader/shared/shelf_look.dart';
import 'package:night_reader/shared/widgets/glass/tab_bar_look.dart';
import 'package:night_reader/shared/widgets/screen_dim.dart';
import 'package:night_reader/shared/widgets/text/drag_overflow_text.dart';

Future<bool> runBackgroundTask<T>({
  required Future<void> Function() initialize,
  required Future<List<T>> Function() loadBookshelf,
  required void Function(String message) logInfo,
}) async {
  try {
    await initialize();
    final books = await loadBookshelf();
    logInfo('Background Task: Checking updates for ${books.length} books');
    return true;
  } catch (_) {
    return false;
  }
}

@pragma('vm:entry-point')
void callbackDispatcher() {
  // This entry point is kept for Workmanager background execution. The
  // foreground app deliberately does not call Workmanager.initialize on
  // every first frame: there are currently no registered background tasks,
  // and Android/vivo can spend several seconds creating WorkManager's native
  // database on the UI path.
  Workmanager().executeTask((task, inputData) async {
    return runBackgroundTask(
      initialize: configureDependencies,
      loadBookshelf: () => getIt<BookDao>().getInBookshelf(),
      logInfo: (message) => getIt<Logger>().i(message),
    );
  });
}

final GlobalKey<ScaffoldMessengerState> scaffoldMessengerKey =
    GlobalKey<ScaffoldMessengerState>();
const String kAppDisplayName = '夜讀';
final StartupRetryGate _startupRetryGate = StartupRetryGate();

/// 開 App 的進場結束（書架第一次載入、解鎖與換場都做完）。外面進來的分享、
/// 連結與開啟的檔案等它才處理，不在進場途中推頁面（ADR 0093）。
final Completer<void> _appLaunchSettled = Completer<void>();

/// 內建標點字型 NightReaderPunct 的 SIL OFL 授權，列在「開源授權」頁。
Stream<LicenseEntry> _punctFontLicense() async* {
  yield LicenseEntryWithLineBreaks(const <String>[
    'NightReaderPunct (Noto Sans CJK TC)',
  ], await rootBundle.loadString('assets/fonts/OFL.txt'));
}

bool _punctLicenseRegistered = false;

void main() {
  runZonedGuarded(_startApp, (error, stack) {
    AppLog.e('Uncaught Error: $error', error: error, stackTrace: stack);
    CrashHandler.recordError(error, stack);
  });
}

Future<void> _startApp() async {
  NightReaderBinding.ensureInitialized();
  AppLog.i('WidgetsFlutterBinding Initialized');
  // 啟動失敗後的重試會再跑一次 _startApp；授權只註冊一次，授權頁才不會重複。
  if (!_punctLicenseRegistered) {
    LicenseRegistry.addLicense(_punctFontLicense);
    _punctLicenseRegistered = true;
  }
  // 書源工作都在書源 isolate 執行。背景下載的 Workmanager 入口不開，維持
  // 原地執行。
  SourceIsolate.enabled = true;
  // Cloudflare 的瀏覽器檢查交給看不到的瀏覽器通過（[HiddenWebViews]）。
  CloudflareClearance.solver = WebViewCloudflareSolver();

  ErrorWidget.builder = (FlutterErrorDetails details) {
    AppLog.e(
      'Rendering Error: ${details.exception}',
      error: details.exception,
      stackTrace: details.stack,
    );
    CrashHandler.recordFlutterError(details);
    return buildFlutterErrorWidget(details);
  };

  try {
    AppLog.i('Configuring Dependencies...');
    await configureDependencies();
    AppLog.i('Dependencies Configured Successfully');
    // 同步可能在進場前就刪掉書源：先開始接收，進場播完才換（ADR 0069）。
    AutoSourceSwitch.instance.listen();

    FlutterError.onError = (details) {
      FlutterError.presentError(details);
      AppLog.e(
        'Flutter Error: ${details.exception}',
        error: details.exception,
        stackTrace: details.stack,
      );
      CrashHandler.recordFlutterError(details);
    };

    AppLog.i('$kAppDisplayName Ready to Run');

    // 手機和本機已有的字型在第一幀前準備好（ADR 0045），開 App 時不閃一下。
    // 還沒下載的在背景下載。讀不到也照樣開。
    try {
      final prefs = getIt<SharedPreferences>();
      final fonts = FontLibrary.instance;
      fonts.setAppFont(AppFont.fromStorage(prefs.getString(PreferKey.uiFont)));
      await fonts.start([
        fonts.appFont,
        AppFont.forReader(prefs.getString(PreferKey.readerFont)),
      ]);
    } catch (error, stack) {
      AppLog.e('字型載入失敗: $error', error: error, stackTrace: stack);
    }

    // 第一幀前定下書名的繁簡轉換模式；字典在背景載入，書架等它好了才換場。
    unawaited(ChineseDisplay.start(getIt<SharedPreferences>()));
    _restoreWebViewUserAgent(getIt<SharedPreferences>());
    // 開 App 的骨架照上次量的標點位置畫長條。
    PunctuationInk.restore(getIt<SharedPreferences>());
    // 分頁列、換頁動畫與書架列表的樣子：第一幀就照它們畫。
    TabBarLook.restore(getIt<SharedPreferences>());
    AppPageTransition.restore(getIt<SharedPreferences>());
    ShelfLook.restore(getIt<SharedPreferences>());
    // 在 App 的導覽之前註冊：鎖住時返回鍵先問到這裡（ADR 0083）。
    AppLock.instance.start(getIt<SharedPreferences>());

    runApp(
      MultiProvider(
        providers: AppProviders.providers,
        child: const LaunchScreenThemeSync(child: NightReaderApp()),
      ),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      unawaited(_runPostFirstFrameStartupTasks());
    });
  } catch (e, stack) {
    AppLog.e('Startup Critical Error: $e', error: e, stackTrace: stack);
    CrashHandler.recordError(e, stack);
    runApp(_StartupFailureApp(error: e, stackTrace: stack));
  }
}

Widget buildFlutterErrorWidget(FlutterErrorDetails details) {
  // 會被換進任何位置（清單列、Row、整個 App），所以不能撐滿上層：在沒有
  // 上限的方向限制大小，也不依賴主題或 Directionality。詳情已記到 AppLog 與
  // CrashHandler，畫面上只放一句說明。
  return Directionality(
    textDirection: TextDirection.ltr,
    child: LimitedBox(
      maxWidth: 360,
      maxHeight: 120,
      child: ColoredBox(
        color: AppPalette.ink500,
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(AppSpacing.md),
            child: DragOverflowText(
              child: UiText(
                kDebugMode ? '這部分無法顯示：${details.exception}' : '這部分無法顯示',
                translate: false,
                maxLines: 4,
                textAlign: TextAlign.center,
                style: const TextStyle(color: AppPalette.ink50, fontSize: 13),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> _retryCriticalStartup() {
  return _startupRetryGate.run(
    reset: () async {
      try {
        await getIt.reset();
      } catch (e, stack) {
        AppLog.e('Dependency reset failed: $e', error: e, stackTrace: stack);
      }
    },
    start: _startApp,
  );
}

class _StartupFailureApp extends StatelessWidget {
  const _StartupFailureApp({required this.error, required this.stackTrace});

  final Object error;
  final StackTrace stackTrace;

  @override
  Widget build(BuildContext context) {
    // 偏好設定可能也讀不到：照沒設定過時的外觀，接在純黑的啟動畫面後面，
    // 不要落回 Material 預設紫。
    return MaterialApp(
      title: kAppDisplayName,
      debugShowCheckedModeBanner: false,
      scrollBehavior: const AppScrollBehavior(),
      // 系統元件的字換成中文，但不宣告中文語系：`Localizations.localeOf`
      // 維持 en_US，介面漢字才不會跟著換字形（見 AppMaterialLocalizations）。
      localizationsDelegates: const [
        AppMaterialLocalizations.delegate,
        AppCupertinoLocalizations.delegate,
      ],
      themeMode: SettingsProvider.defaultThemeMode,
      theme: buildAppTheme(
        ThemeSettingsProvider.defaultLightStyle,
        Brightness.light,
        glassStrength: GlassStrength.defaultStrength,
        accent: AppAccent.defaultAccent,
      ),
      darkTheme: buildAppTheme(
        ThemeSettingsProvider.defaultDarkStyle,
        Brightness.dark,
        glassStrength: GlassStrength.defaultStrength,
        accent: AppAccent.defaultAccent,
        pureBlack: ThemeSettingsProvider.defaultPureBlack,
      ),
      home: Scaffold(
        body: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(20),
              child: StartupFailurePanel(
                title: '核心初始化失敗',
                message: '核心服務沒有完成初始化，請重試或查看錯誤詳情。',
                details: StartupFailurePanel.detailsOf(error, stackTrace),
                onRetry: () => unawaited(_retryCriticalStartup()),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

Future<void> _runPostFirstFrameStartupTasks() async {
  if (kDebugMode) {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('recordLog', true);
    AppLog.i('Debug Mode: recordLog forced to TRUE');
  }
}

/// 開 App 的進場播完才做的清理，不和進場搶主執行緒（ADR 0018）。
void _runPostLaunchTasks() {
  if (!_appLaunchSettled.isCompleted) _appLaunchSettled.complete();
  unawaited(_cleanupLegacyCustomFontArtifacts());
  unawaited(
    AppStoragePaths.removeLegacyRuleData().catchError(
      (Object e) => AppLog.w('Cleanup legacy rule data failed: $e'),
    ),
  );
  // 選檔、分享、匯出與備份留下的一次性暫存檔，放超過一天的刪掉。
  unawaited(
    TempFiles.sweep().catchError(
      (Object e) => AppLog.w('Cleanup stale temp files failed: $e'),
    ),
  );
  // 已安裝的更新檔不必等下一次連線或手動檢查才回收。
  if (Platform.isAndroid) {
    unawaited(
      AppUpdateInstaller().clearDownloads().catchError(
        (Object e) => AppLog.w('清理舊更新檔失敗：$e'),
      ),
    );
  }
  unawaited(
    _pruneStoredBooks().then(
      (_) => recordShelfOpeningsQuietly(_canRecordOpening),
    ),
  );
  unawaited(PunctuationInk.onLaunchSettled());
  // 進搜尋頁的第一幀就畫得出過去的找書與搜尋紀錄。
  unawaited(SearchProvider.prefetchHistory());
  // 上次被收掉的背景工作：收掉留下的通知，暫停的工作讀回來（ADR 0058）。
  BackgroundWork.instance.clearLeftover();
  unawaited(restorePausedAiFind());
  unawaited(PausedSourceCheck.instance.restore());
  unawaited(restorePausedRepair());
  unawaited(BackgroundSearches.instance.restore());
  // 書源被刪掉的書架網路書：開 App 前記下的這時才換（ADR 0069）。
  unawaited(
    SharedPreferences.getInstance().then(
      AutoSourceSwitch.instance.onLaunchSettled,
    ),
  );
}

/// 補記排在讀者的傳輸工作後面。退到背景就停，下次啟動略過已記好的。
Future<bool> _canRecordOpening() async {
  while (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
    final downloads = DownloadService();
    if (!BackupService().isWriting &&
        !SyncService.instance.status.value.running &&
        !downloads.isDownloading &&
        !downloads.isScheduling &&
        downloads.activeTaskUrls.isEmpty) {
      return true;
    }
    await Future<void>.delayed(const Duration(seconds: 1));
  }
  return false;
}

/// 用上次存下的手機瀏覽器標識與要送它的網站，之後有新的就存起來
/// （[WebViewUserAgent]）。
/// 開 App 時不讀新的：讀一次要載入整個瀏覽器元件。
void _restoreWebViewUserAgent(SharedPreferences prefs) {
  WebViewUserAgent.value = prefs.getString(PreferKey.webViewUserAgent);
  WebViewUserAgent.onStore = (userAgent) =>
      unawaited(prefs.setString(PreferKey.webViewUserAgent, userAgent));
  WebViewUserAgent.restoreSites(
    prefs.getStringList(PreferKey.webViewUserAgentSites) ?? const [],
  );
  WebViewUserAgent.onStoreSites = (sites) =>
      unawaited(prefs.setStringList(PreferKey.webViewUserAgentSites, sites));
}

/// 刪掉書架以外的書留下的資料（剛開 App，還沒有詳情或閱讀器開著），再刪
/// 資料庫裡已經沒有的書、以及其他 App 版本留下的閱讀排版快取。
Future<void> _pruneStoredBooks() async {
  try {
    // 上次更新本地書原檔時被關掉的，先收尾或退回（讀本地書之前也會等它）。
    await LocalBookService.recoverOnce(getIt<BookDao>());
  } catch (e, stack) {
    AppLog.e(
      'Recover local book updates failed: $e',
      error: e,
      stackTrace: stack,
    );
  }
  try {
    await BookStorageService().discardUnshelvedBooks();
  } catch (e, stack) {
    AppLog.e('Discard unshelved books failed: $e', error: e, stackTrace: stack);
  }
  try {
    await ReaderLayoutCache.retainOnly(
      bookUrls: await getIt<BookDao>().bookUrls(),
      build: await ReaderLayoutCache.currentBuild(),
    );
  } catch (e, stack) {
    AppLog.e(
      'Prune reader layout caches failed: $e',
      error: e,
      stackTrace: stack,
    );
  }
}

Future<void> _cleanupLegacyCustomFontArtifacts() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.containsKey('selected_font_family')) {
      await prefs.remove('selected_font_family');
    }
  } catch (e, stack) {
    AppLog.e(
      'Cleanup legacy font pref failed: $e',
      error: e,
      stackTrace: stack,
    );
  }
  try {
    final documents = await AppStoragePaths.documentsDir();
    final fontsDir = Directory(p.join(documents.path, 'fonts'));
    if (await fontsDir.exists()) {
      await fontsDir.delete(recursive: true);
    }
  } catch (e, stack) {
    AppLog.e(
      'Cleanup legacy fonts directory failed: $e',
      error: e,
      stackTrace: stack,
    );
  }
}

/// 算主題用到的外觀設定（[buildAppTheme] 的參數）；有一項變了才重建
/// App 根部。
typedef _AppThemeShape = ({
  AppStyle lightStyle,
  ReaderTextStyle? lightTextStyle,
  AppStyle darkStyle,
  ReaderTextStyle? darkTextStyle,
  AppContrast contrast,
  GlassStrength glassStrength,
  AppAccent accent,
  bool pureBlack,
  String? uiFontFamily,
});

class NightReaderApp extends StatelessWidget {
  const NightReaderApp({super.key});

  static final BackdropKey _glassBackdrop = BackdropKey();

  @override
  Widget build(BuildContext context) {
    // 一般設定只有深淺與語言影響 App 根部；更新與替換規則等通知不必重建
    // 整個 MaterialApp。外觀也只聽算主題用到的那幾項：換頁動畫、分頁列的樣子
    // 不在主題裡（ADR 0029）。
    final (themeMode, locale) = context
        .select<SettingsProvider, (ThemeMode, Locale?)>(
          (settings) => (settings.themeMode, settings.locale),
        );
    // 動畫播放中不讓舊生區的記憶體回收開始（ADR 0036）。
    return AnimationLatency(
      child: Selector<ThemeSettingsProvider, _AppThemeShape>(
        selector: (_, settings) => (
          lightStyle: settings.lightStyle,
          lightTextStyle: settings.lightTextStyle,
          darkStyle: settings.darkStyle,
          darkTextStyle: settings.darkTextStyle,
          contrast: settings.contrast,
          glassStrength: settings.glassStrength,
          accent: settings.accent,
          pureBlack: settings.pureBlack,
          uiFontFamily: settings.uiFontFamily,
        ),
        builder: (context, themeSettings, child) {
          return MaterialApp(
            title: kAppDisplayName,
            navigatorKey: rootNavigatorKey,
            scaffoldMessengerKey: scaffoldMessengerKey,
            navigatorObservers: [
              appRouteObserver,
              statusBarPolicy,
              openBookRoutes,
            ],
            debugShowCheckedModeBanner: false,
            scrollBehavior: const AppScrollBehavior(),
            // 系統元件的字換成中文，語系照舊（見 AppMaterialLocalizations）。
            localizationsDelegates: const [
              AppMaterialLocalizations.delegate,
              AppCupertinoLocalizations.delegate,
            ],
            theme: buildAppTheme(
              themeSettings.lightStyle,
              Brightness.light,
              textStyle: themeSettings.lightTextStyle,
              contrast: themeSettings.contrast,
              glassStrength: themeSettings.glassStrength,
              accent: themeSettings.accent,
              fontFamily: themeSettings.uiFontFamily,
            ),
            darkTheme: buildAppTheme(
              themeSettings.darkStyle,
              Brightness.dark,
              textStyle: themeSettings.darkTextStyle,
              contrast: themeSettings.contrast,
              glassStrength: themeSettings.glassStrength,
              accent: themeSettings.accent,
              pureBlack: themeSettings.pureBlack,
              fontFamily: themeSettings.uiFontFamily,
            ),
            themeMode: themeMode,
            // 使用者切換深淺或風格時由 ThemeRevealScope 從觸發點暈開新配色，
            // 底下的主題要一次到位；預設 200ms 的漸變會讓暈開的圓裡先露出
            // 半新半舊的顏色。系統自己切換深淺時也直接換。
            themeAnimationStyle: AnimationStyle.noAnimation,
            locale: locale,
            // 玻璃元件以 BackdropFilter.grouped 共用這裡的背景取樣。
            builder: (context, child) => ScreenDim(
              child: TabletTextScale(
                child: TransitionOriginRecorder(
                  child: StatusBarStableInset(
                    child: BackdropGroup(
                      // 每次給新的會讓每一塊玻璃跟著重建。
                      backdropKey: _glassBackdrop,
                      child: UiLanguageScope(
                        locale: locale,
                        // 切色時暫存的舊畫面也要留在鎖頁下方。
                        child: AppLockScope(
                          child: ThemeRevealScope(
                            child: ChineseDisplayScope(
                              child: AppLocalizationsScope(
                                child: HiddenWebViews(
                                  child: child ?? const SizedBox.shrink(),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
            home: const _AssociationLifecycleHost(
              child: MainPage(onLaunchSettled: _runPostLaunchTasks),
            ),
          );
        },
      ),
    );
  }
}

class _AssociationLifecycleHost extends StatefulWidget {
  const _AssociationLifecycleHost({required this.child});

  final Widget child;

  @override
  State<_AssociationLifecycleHost> createState() =>
      _AssociationLifecycleHostState();
}

class _AssociationLifecycleHostState extends State<_AssociationLifecycleHost> {
  final AssociationHandlerService _associationHandler =
      AssociationHandlerService();
  ContinueShortcut? _continueShortcut;
  ContinueShortcutOpener? _continueOpener;
  bool _initialized = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_initialized) return;
    _initialized = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        _associationHandler.init(
          context,
          launchSettled: _appLaunchSettled.future,
        );
        unawaited(_startContinueShortcut());
      }
    });
  }

  /// 長按桌面圖示的「繼續：書名」（只有 Android）：點了的馬上接，捷徑本身
  /// 等開 App 的進場播完才更新，不和進場搶（ADR 0018）。
  Future<void> _startContinueShortcut() async {
    final platform = ContinueShortcutPlatform.ofDevice();
    if (platform == null) return;
    _continueOpener = ContinueShortcutOpener(
      platform: platform,
      books: getIt<BookDao>(),
      launchSettled: _appLaunchSettled.future,
    )..start();
    await _appLaunchSettled.future;
    if (!mounted) return;
    _continueShortcut = ContinueShortcut(
      platform: platform,
      books: getIt<BookDao>(),
      prefs: getIt<SharedPreferences>(),
      reading: openBookRoutes,
      readingUrl: () => openBookRoutes.reading?.book.bookUrl,
    )..start();
  }

  @override
  void dispose() {
    _associationHandler.dispose();
    _continueShortcut?.dispose();
    _continueOpener?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
