import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';

/// 系統啟動畫面用風格名稱選資源，視窗與隱私遮罩用含對比的頁面底色。
/// 兩種深淺一起送，跟隨系統時原生端能直接切換。
class LaunchScreenThemeSync extends StatefulWidget {
  const LaunchScreenThemeSync({super.key, required this.child});

  final Widget child;

  /// 手動還原後，等下次開啟的配色送完再提示讀者重新啟動。
  static Future<void> prepareNextLaunch(BuildContext context) async {
    final state = context
        .findAncestorStateOfType<_LaunchScreenThemeSyncState>();
    if (state == null) return;
    state._restored = true;
    await state._schedule();
  }

  @override
  State<LaunchScreenThemeSync> createState() => _LaunchScreenThemeSyncState();
}

typedef _Colors = ({
  String light,
  String dark,
  String mode,
  int lightColor,
  int darkColor,
});

_Colors _colors(PageAppearance appearance, String mode) {
  final (:light, :dark, :pureBlack, :contrast) = appearance;
  final darkPalette = pureBlack ? dark.dark.toPureBlack() : dark.dark;
  return (
    light: light.name,
    dark: darkPalette.background == const Color(0xFF000000)
        ? 'black'
        : dark.name,
    mode: mode,
    lightColor: light.light.withContrast(contrast.factor).background.toARGB32(),
    darkColor: darkPalette.withContrast(contrast.factor).background.toARGB32(),
  );
}

class _LaunchScreenThemeSyncState extends State<LaunchScreenThemeSync>
    with WidgetsBindingObserver {
  static const MethodChannel _channel = MethodChannel(
    'night_reader/launch_screen',
  );

  late final SettingsProvider _settings = context.read<SettingsProvider>();
  late final ThemeSettingsProvider _themeSettings = context
      .read<ThemeSettingsProvider>();
  _Colors? _active;
  _Colors? _nextLaunch;
  bool _restored = false;
  bool _pending = false;
  Future<void>? _sending;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _settings.addListener(_sync);
    _themeSettings.addListener(_sync);
    _sync();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _settings.removeListener(_sync);
    _themeSettings.removeListener(_sync);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _sync();
  }

  void _sync() => unawaited(_schedule());

  /// 同步套用深淺與風格時，等兩邊都讀好再取色。上一筆尚未完成時只記得
  /// 要再讀一次，回覆後取最新值，避免舊配色蓋掉新配色。
  Future<void> _schedule() {
    _pending = true;
    return _sending ??= Future.microtask(_drain);
  }

  Future<void> _drain() async {
    try {
      while (mounted && _pending) {
        _pending = false;
        final current = _colors(
          _themeSettings.pageAppearance,
          _settings.themeMode.name,
        );
        if (_active != current) {
          final sent = await _send(current);
          _active = _nextLaunch = sent ? current : null;
        }
        if (!_restored || !mounted || _pending) continue;

        // 還原後讀者仍可改外觀。畫面沿用舊設定，開啟時則會讀到備份和
        // 新操作合起來的結果，兩者各自更新。
        final storedMode = getIt<SharedPreferences>().get(PreferKey.themeMode);
        final next = _colors(
          _themeSettings.readPageAppearance(),
          _settings.parseThemeMode(storedMode).name,
        );
        if (_nextLaunch != next) {
          _nextLaunch = await _send(next, nextLaunchOnly: true) ? next : null;
        }
      }
    } finally {
      _sending = null;
    }
  }

  static Future<bool> _send(
    _Colors colors, {
    bool nextLaunchOnly = false,
  }) async {
    try {
      return await _channel.invokeMethod<bool>('setTheme', {
            'light': colors.light,
            'dark': colors.dark,
            'mode': colors.mode,
            'lightColor': colors.lightColor,
            'darkColor': colors.darkColor,
            if (nextLaunchOnly) 'nextLaunchOnly': true,
          }) ==
          true;
    } on MissingPluginException {
      return false;
    } on PlatformException {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
