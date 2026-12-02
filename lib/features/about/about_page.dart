import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/shared/widgets/text/ui_text.dart';
import 'package:night_reader/core/app_lock/app_lock.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/app_update/app_version.dart';
import 'package:night_reader/core/app_update/update_preferences.dart';
import 'package:night_reader/core/network/webview_data_service.dart';
import 'package:night_reader/core/storage/cache_cleaner.dart';
import 'package:night_reader/features/downloads/download_manager_page.dart';
import 'package:night_reader/features/settings/local_book_sync_dialog.dart'
    show formatMegabytes;
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:night_reader/shared/theme/app_text_styles.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/shared/widgets/glass/glass.dart';
import 'package:night_reader/shared/widgets/glass/glass_menu.dart';
import 'package:night_reader/shared/widgets/lists/grouped_list.dart';
import 'package:night_reader/shared/widgets/skeleton/grouped_list_skeleton.dart';
import 'package:night_reader/shared/widgets/skeleton/skeleton.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:provider/provider.dart';

import 'app_log_page.dart';
import 'crash_log_page.dart';
import 'external_url_launcher.dart';
import 'licenses_page.dart';
import 'privacy_pages.dart';
import 'release_notes_page.dart';

import 'package:night_reader/core/chinese/ui_language.dart';

/// 「自動更新」的三種：不自動檢查、自動檢查（有新版時問要不要下載）、自動
/// 檢查並在 Wi-Fi 下直接下載。
enum _AppUpdateMode {
  manual('不自動'),
  check('自動檢查'),
  download('Wi-Fi 下自動下載');

  const _AppUpdateMode(this.label);
  final String label;
}

class AboutPage extends StatefulWidget {
  const AboutPage({super.key, this.appLock, this.cacheCleaner});

  /// 測試用；沒給時用全 App 共用的 [AppLock.instance]。
  final AppLock? appLock;

  /// 測試用；沒給時用預設的 [CacheCleaner]。
  final CacheCleaner? cacheCleaner;

  @override
  State<AboutPage> createState() => _AboutPageState();
}

class _AboutPageState extends State<AboutPage> {
  AppLock get _lock => widget.appLock ?? AppLock.instance;

  late final CacheCleaner _cacheCleaner = widget.cacheCleaner ?? CacheCleaner();

  // 版號與更新偏好是進頁後才讀到的，各自是一個訊號，只有用到的那一列跟著
  // 重建：原本讀到時 setState，整頁在進場動畫途中重建一次（ADR 0029）。
  // 版號 App 啟動時就讀好了，進頁第一格（連同骨架）就畫得出來；還沒讀到時
  // 先不顯示，讀不到時顯示「未知版本」，不會停在錯誤的預設值。
  final _package = ValueNotifier<({String? version, String buildNumber})>(
    switch (AppVersion.cached) {
      final cached? => (
        version: cached.versionName,
        buildNumber: '${cached.buildNumber}',
      ),
      null => (version: null, buildNumber: ''),
    },
  );
  final _updatePreferences = UpdatePreferences();
  final _updatePrefs =
      ValueNotifier<({bool betaChannel, bool autoCheck, bool autoDownload})>((
        betaChannel: false,
        autoCheck: true,
        autoDownload: UpdatePreferences.defaultAutoDownload,
      ));

  @override
  void initState() {
    super.initState();
    if (_package.value.version == null) _loadPackageInfo();
    _loadUpdatePreferences();
  }

  @override
  void dispose() {
    _package.dispose();
    _updatePrefs.dispose();
    super.dispose();
  }

  Future<void> _loadUpdatePreferences() async {
    final betaChannel = await _updatePreferences.betaChannel();
    final autoCheck = await _updatePreferences.autoCheck();
    final autoDownload = await _updatePreferences.autoDownload();
    if (!mounted) return;
    _updatePrefs.value = (
      betaChannel: betaChannel,
      autoCheck: autoCheck,
      autoDownload: autoDownload,
    );
  }

  Future<void> _setBetaChannel(bool enabled) async {
    _updatePrefs.value = (
      betaChannel: enabled,
      autoCheck: _updatePrefs.value.autoCheck,
      autoDownload: _updatePrefs.value.autoDownload,
    );
    await _updatePreferences.setBetaChannel(enabled);
  }

  static _AppUpdateMode _modeOf(({bool autoCheck, bool autoDownload}) prefs) =>
      !prefs.autoCheck
      ? _AppUpdateMode.manual
      : prefs.autoDownload
      ? _AppUpdateMode.download
      : _AppUpdateMode.check;

  _AppUpdateMode get _updateMode => _modeOf((
    autoCheck: _updatePrefs.value.autoCheck,
    autoDownload: _updatePrefs.value.autoDownload,
  ));

  /// 「自動檢查」與「在 Wi-Fi 下自動下載」原本是兩個開關，後者只在前者開著
  /// 時有作用；合成一列三選一。
  Future<void> _setUpdateMode(_AppUpdateMode mode) async {
    final current = _updatePrefs.value;
    final autoCheck = mode != _AppUpdateMode.manual;
    final autoDownload = autoCheck
        ? mode == _AppUpdateMode.download
        : current.autoDownload;
    _updatePrefs.value = (
      betaChannel: current.betaChannel,
      autoCheck: autoCheck,
      autoDownload: autoDownload,
    );
    await _updatePreferences.setAutoCheck(autoCheck);
    if (autoCheck) await _updatePreferences.setAutoDownload(autoDownload);
  }

  Future<void> _pickUpdateMode(BuildContext rowContext) async {
    final picked = await showGlassMenu<_AppUpdateMode>(
      context: rowContext,
      anchor: globalRectOf(rowContext),
      entries: [
        for (final mode in _AppUpdateMode.values)
          GlassMenuItem(
            value: mode,
            label: mode.label,
            checked: mode == _updateMode,
          ),
      ],
    );
    if (picked != null) await _setUpdateMode(picked);
  }

  Future<void> _pickLeaveChoice(BuildContext rowContext) async {
    final lock = _lock;
    final picked = await showGlassMenu<AppLeaveChoice>(
      context: rowContext,
      anchor: globalRectOf(rowContext),
      entries: [
        for (final choice in AppLeaveChoice.values)
          GlassMenuItem(
            value: choice,
            label: choice.label,
            checked: choice == lock.leaveChoice,
            // 手機鎖不住時只剩蓋住與不蓋能選。
            enabled: choice.mode == AppLockMode.off || lock.supported,
          ),
      ],
    );
    // 從不鎖改成鎖之前先辨識一次；沒過就維持原樣，系統的辨識框已經說了原因。
    if (picked != null) await lock.setLeaveChoice(picked);
  }

  bool _clearingWebData = false;
  bool _clearingCache = false;

  /// 清掉可以重新產生、不影響閱讀資料的暫存與快取（ADR 0090）：先量一次
  /// 大小，確認框寫清楚會清掉什麼、不會動什麼，清完說釋出了多少。
  Future<void> _clearCache() async {
    if (_clearingCache) return;
    setState(() => _clearingCache = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final usage = await _cacheCleaner.measure();
      if (!mounted) return;
      if (usage.bytes <= 0) {
        messenger
          ..hideCurrentSnackBar()
          ..showSnackBar(const SnackBar(content: UiText('沒有可以清除的快取')));
        return;
      }
      final confirmed = await showAppConfirm(
        context: context,
        title: '清除快取？',
        message:
            '會清掉：${usage.categories.join('、')}，約 ${formatMegabytes(usage.bytes)}。\n\n'
            '不會動：書架、閱讀進度、書籤與標註、已下載的章節與音訊、本地書、書源、設定、登入與同步資料。',
        confirmLabel: '清除',
        destructive: true,
      );
      if (!confirmed || !mounted) return;
      final result = await _cacheCleaner.clear();
      if (!mounted) return;
      messenger
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: UiText(_cacheResultText(result))));
    } finally {
      if (mounted) setState(() => _clearingCache = false);
    }
  }

  String _cacheResultText(CacheClearResult result) {
    if (result.failures.isNotEmpty) {
      return failureMessage('清除快取', result.firstError!);
    }
    if (result.freedBytes <= 0) return '沒有可以清除的快取';
    return '已清除快取，釋出 ${formatMegabytes(result.freedBytes)}';
  }

  /// 書源登入用的 Cookie、WebView 的 localStorage 與快取一起清掉。原本是三個
  /// 分開的按鈕，結果都是「需要網頁驗證的書源可能要重新驗證」。
  Future<void> _clearWebData() async {
    final confirmed = await showAppConfirm(
      context: context,
      title: '清除網頁資料？',
      message: '要登入或網頁驗證的書源得重新驗證，書與正文不受影響。',
      confirmLabel: '清除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    setState(() => _clearingWebData = true);
    final messenger = ScaffoldMessenger.of(context);
    final service = WebViewDataService();
    // 三種互不依賴：一種失敗照樣清其他的，最後說哪幾種沒清掉。
    final failures = <String>[];
    Object? firstError;
    for (final (label, clear) in <(String, Future<void> Function())>[
      ('Cookie', service.clearAllCookies),
      ('localStorage', service.clearWebViewLocalStorage),
      ('快取', service.clearWebViewCache),
    ]) {
      try {
        await clear();
      } catch (error, stackTrace) {
        AppLog.e('清除$label失敗', error: error, stackTrace: stackTrace);
        failures.add(label);
        firstError ??= error;
      }
    }
    if (mounted) setState(() => _clearingWebData = false);
    messenger.showSnackBar(
      SnackBar(
        content: UiText(
          failures.isEmpty
              ? '已清除網頁資料'
              : failureMessage('清除${failures.join('、')}', firstError!),
        ),
      ),
    );
  }

  Future<void> _loadPackageInfo() async {
    try {
      final info = await PackageInfo.fromPlatform();
      if (!mounted) return;
      _package.value = (version: info.version, buildNumber: info.buildNumber);
    } catch (error, stackTrace) {
      AppLog.e('讀取版本資訊失敗', error: error, stackTrace: stackTrace);
      if (mounted) _package.value = (version: '', buildNumber: '');
    }
  }

  /// 頁面上顯示的版號：載入中為空字串，讀不到為「未知版本」。
  static String _versionLabel(String? version) => switch (version) {
    null => '',
    '' => '未知版本',
    final version => 'v$version',
  };

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      extendBodyBehindAppBar: true,
      appBar: const GlassNavHeader(title: '關於夜讀'),
      body: GroupedListView(
        children: [
          _AppLogo(package: _package),
          GroupedSection(
            children: [
              GroupedRow(
                leading: const GroupedIconTile(
                  Icons.code_rounded,
                  tint: AppTint.ink,
                ),
                title: 'GitHub 開源位址',
                subtitle: 'bennytsai1234/Night-Reader',
                onTap: () => launchExternalUrlWithFeedback(
                  context,
                  'https://github.com/bennytsai1234/Night-Reader',
                ),
              ),
              GroupedRow(
                leading: const GroupedIconTile(
                  Icons.description_outlined,
                  tint: AppTint.azurite,
                ),
                title: '開源許可證',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const LicensesPage()),
                ),
              ),
              GroupedRow(
                leading: const GroupedIconTile(
                  Icons.gavel_outlined,
                  tint: AppTint.gold,
                ),
                title: '免責聲明',
                onTap: () => _showDisclaimer(context),
              ),
              GroupedRow(
                leading: const GroupedIconTile(
                  Icons.privacy_tip_outlined,
                  tint: AppTint.ink,
                ),
                title: '隱私說明',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const PrivacyNoticePage()),
                ),
              ),
              GroupedRow(
                leading: const GroupedIconTile(
                  Icons.admin_panel_settings_outlined,
                  tint: AppTint.ink,
                ),
                title: '權限',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const PermissionsPage()),
                ),
              ),
            ],
          ),
          // 這台手機自己的設定（ADR 0083）：不同步、不進備份。
          ValueListenableBuilder(
            valueListenable: _lock.settingsVersion,
            builder: (context, _, _) {
              final lock = _lock;
              return GroupedSection(
                children: [
                  Builder(
                    builder: (rowContext) => GroupedRow(
                      leading: const GroupedIconTile(
                        Icons.visibility_off_outlined,
                        tint: AppTint.ink,
                      ),
                      title: '離開時',
                      value: lock.leaveChoice.label,
                      showChevron: false,
                      onTap: () => _pickLeaveChoice(rowContext),
                    ),
                  ),
                ],
              );
            },
          ),
          GroupedSection(
            children: [
              // 「檢查更新」在「我的」第一層（ADR 0030）。
              GroupedRow(
                leading: const GroupedIconTile(
                  Icons.history_rounded,
                  tint: AppTint.ink,
                ),
                title: '更新紀錄',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const ReleaseNotesPage()),
                ),
              ),
              GroupedRow(
                leading: const GroupedIconTile(
                  Icons.report_problem_outlined,
                  tint: AppTint.ink,
                ),
                title: '崩潰日誌',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const CrashLogPage()),
                ),
              ),
              // 崩潰日誌只收出事的時候；平常的動作、錯誤與日誌在這裡。
              GroupedRow(
                leading: const GroupedIconTile(
                  Icons.article_outlined,
                  tint: AppTint.ink,
                ),
                title: 'App 日誌',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const AppLogPage()),
                ),
              ),
              // 和崩潰日誌一樣平常不看，出事才看（使用者 2026-11-01）。
              GroupedRow(
                leading: const GroupedIconTile(
                  Icons.download_rounded,
                  tint: AppTint.azurite,
                ),
                title: '背景下載佇列',
                onTap: () => Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => const DownloadManagerPage(),
                  ),
                ),
              ),
              ValueListenableBuilder(
                valueListenable: _updatePrefs,
                builder: (rowContext, prefs, _) => GroupedRow(
                  leading: const GroupedIconTile(
                    Icons.update_rounded,
                    tint: AppTint.azurite,
                  ),
                  title: '自動更新',
                  value: _modeOf((
                    autoCheck: prefs.autoCheck,
                    autoDownload: prefs.autoDownload,
                  )).label,
                  showChevron: false,
                  onTap: () => _pickUpdateMode(rowContext),
                ),
              ),
              ValueListenableBuilder(
                valueListenable: _updatePrefs,
                builder: (context, prefs, _) => GroupedSwitchRow(
                  leading: const GroupedIconTile(
                    Icons.science_outlined,
                    tint: AppTint.aubergine,
                  ),
                  title: '接收測試版更新',
                  value: prefs.betaChannel,
                  onChanged: _setBetaChannel,
                ),
              ),
              GroupedSwitchRow(
                leading: const GroupedIconTile(
                  Icons.auto_stories_outlined,
                  tint: AppTint.azurite,
                ),
                title: '啟動時檢查書架更新',
                value: context.select<SettingsProvider, bool>(
                  (settings) => settings.autoRefresh,
                ),
                onChanged: context.read<SettingsProvider>().setAutoRefresh,
              ),
              GroupedRow(
                leading: const GroupedIconTile(
                  Icons.cleaning_services_outlined,
                  tint: AppTint.tea,
                ),
                title: '清除網頁資料',
                showChevron: false,
                enabled: !_clearingWebData,
                onTap: _clearWebData,
              ),
              GroupedRow(
                leading: const GroupedIconTile(
                  Icons.auto_delete_outlined,
                  tint: AppTint.tea,
                ),
                title: '清除快取',
                showChevron: false,
                enabled: !_clearingCache,
                onTap: _clearCache,
              ),
            ],
          ),
        ],
      ),
    );
  }

  void _showDisclaimer(BuildContext context) {
    showAppAlert<void>(
      context: context,
      title: '免責聲明',
      content: UiText(
        '1. 本軟體僅作為開源閱讀工具使用，不提供任何書籍、書源或訂閱內容。\n\n'
        '2. 使用者應遵守當地法律法規，並對所導入的內容承擔全部法律責任。\n\n'
        '3. 對於使用本軟體產生的任何版權爭議、數據損失，開發者概不負責。',
      ),
      actions: const [
        AppAlertAction(label: '我已閱讀並知曉', value: null, isDefault: true),
      ],
    );
  }
}

/// 頁頂的 App 圖示、名稱與版號。
class _AppLogo extends StatelessWidget implements GroupedSkeletonItem {
  const _AppLogo({required this.package});

  final ValueListenable<({String? version, String buildNumber})> package;

  static const double _iconSize = 80;
  static const double _nameGap = AppSpacing.lg;
  static const double _versionGap = AppSpacing.xs;
  static const TextStyle _nameStyle = AppTextStyles.titleLg;
  static final TextStyle _versionStyle = AppTextStyles.bodySm.copyWith(
    height: 1.4,
  );

  /// 版號讀到前是空字串；行高照字樣固定，讀到時版面不跳。
  static final StrutStyle _versionStrut = StrutStyle.fromTextStyle(
    _versionStyle,
    forceStrutHeight: true,
  );

  /// 圖示一塊，名稱與版號照字置中排；版號還沒讀到時只留它的行高。
  @override
  GroupedItemShape skeletonShape(
    BuildContext context, {
    required double width,
  }) {
    final name = GroupedItemShape.text(
      context,
      '夜讀',
      style: _nameStyle,
      width: width,
    ).centeredIn(width);
    final version = GroupedItemShape.text(
      context,
      _AboutPageState._versionLabel(package.value.version),
      style: _versionStyle,
      width: width,
      strutStyle: _versionStrut,
    ).centeredIn(width);
    const nameTop = _iconSize + _nameGap;
    final versionTop = nameTop + name.height + _versionGap;
    return GroupedItemShape(
      versionTop + version.height,
      marks: [
        SkeletonShape(
          Rect.fromLTWH((width - _iconSize) / 2, 0, _iconSize, _iconSize),
          radius: AppRadius.cardXl,
        ),
        ...name.marksAt(const Offset(0, nameTop)),
        ...version.marksAt(Offset(0, versionTop)),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        ClipRRect(
          borderRadius: AppRadius.cardXl,
          child: Image.asset(
            'assets/ui/app_icon.webp',
            width: _iconSize,
            height: _iconSize,
            fit: BoxFit.cover,
            semanticLabel: context.ui('夜讀應用程式圖示'),
          ),
        ),
        const SizedBox(height: _nameGap),
        UiText(
          '夜讀',
          style: _nameStyle.copyWith(
            color: Theme.of(context).colorScheme.onSurface,
          ),
        ),
        const SizedBox(height: _versionGap),
        ValueListenableBuilder(
          valueListenable: package,
          builder: (context, package, _) => UiText(
            _AboutPageState._versionLabel(package.version),
            strutStyle: _versionStrut,
            style: _versionStyle.copyWith(
              color: AppChrome.of(context).sectionText,
            ),
          ),
        ),
      ],
    );
  }
}
