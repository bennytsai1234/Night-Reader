import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/di/get_it.dart';
import 'package:night_reader/core/fonts/app_font.dart';
import 'package:night_reader/core/fonts/font_library.dart';
import 'package:night_reader/core/sync/settings_sync.dart';
import 'package:night_reader/features/reader/features/settings/evening_text.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/widgets/glass/tab_bar_look.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 會改變介面頁面底色的設定。正文風格與強調色不影響底色。
typedef PageAppearance = ({
  AppStyle light,
  AppStyle dark,
  bool pureBlack,
  AppContrast contrast,
});

/// 外觀風格、強調色、玻璃強度與換頁動畫；深淺模式由
/// [SettingsProvider.themeMode] 決定，淺色與深色各用自己選的風格。正文
/// （閱讀紙與字）可以另選風格，沒選時跟介面風格。
class ThemeSettingsProvider extends ChangeNotifier {
  ThemeSettingsProvider() : _prefs = getIt<SharedPreferences>() {
    _splitSharedStyle();
    _load();
    SettingsSync.applied.addListener(_reload);
    _shownUiFontFamily = uiFontFamily;
    FontLibrary.instance.changes.addListener(_onFontsChanged);
  }

  // 還原舊備份後，先把共用風格分給兩邊，再寫讀者新選的那一邊。
  void _splitSharedStyle() {
    final shared = _prefs.get(PreferKey.sharedStyle);
    if (shared is String) {
      _prefs.setString(PreferKey.lightStyle, shared);
      _prefs.setString(PreferKey.darkStyle, shared);
      _prefs.remove(PreferKey.sharedStyle);
    }
  }

  /// 主題目前用的介面字族；有字型下載好時只在它變了才重建整個 App（正文字型
  /// 下載好不影響介面）。
  String? _shownUiFontFamily;

  void _onFontsChanged() {
    final family = uiFontFamily;
    if (family == _shownUiFontFamily) return;
    _shownUiFontFamily = family;
    notifyListeners();
  }

  PageAppearance get pageAppearance => (
    light: lightStyle,
    dark: darkStyle,
    pureBlack: pureBlack,
    contrast: contrast,
  );

  /// 手動還原後先讀下次開啟的配色，不改動正在顯示的介面。
  PageAppearance readPageAppearance() {
    String? stored(String key) => switch (_prefs.get(key)) {
      final String name => name,
      _ => null,
    };
    final shared = stored(PreferKey.sharedStyle);
    final black = _prefs.get(PreferKey.pureBlack);
    return (
      light: AppStyle.fromStorage(
        shared ?? stored(PreferKey.lightStyle),
        fallback: defaultLightStyle,
      ),
      dark: AppStyle.fromStorage(
        shared ?? stored(PreferKey.darkStyle),
        fallback: defaultDarkStyle,
      ),
      pureBlack: black is bool ? black : defaultPureBlack,
      contrast: AppContrast.fromStorage(stored(PreferKey.layerContrast)),
    );
  }

  void _load() {
    final appearance = readPageAppearance();
    lightStyle = appearance.light;
    darkStyle = appearance.dark;
    pureBlack = appearance.pureBlack;
    contrast = appearance.contrast;
    lightTextStyle = ReaderTextStyle.fromStorage(
      _prefs.getString(PreferKey.lightTextStyle),
      Brightness.light,
    );
    darkTextStyle = ReaderTextStyle.fromStorage(
      _prefs.getString(PreferKey.darkTextStyle),
      Brightness.dark,
    );
    eveningText = _prefs.get(PreferKey.eveningText) == true;
    manualTextNight = switch (_prefs.get(PreferKey.manualTextNight)) {
      final int night => night,
      _ => null,
    };
    accent = AppAccent.fromStorage(_prefs.getString(PreferKey.appAccent));
    glassStrength = GlassStrength.fromStorage(
      _prefs.getString(PreferKey.glassStrength),
    );
    FontLibrary.instance.setAppFont(
      AppFont.fromStorage(_prefs.getString(PreferKey.uiFont)),
    );
    // 另一台選了這台還沒下載的字型：在背景下載，好了再換上。
    unawaited(FontLibrary.instance.ensure(uiFont));
  }

  /// 同步套用了另一台的設定。
  void _reload() {
    _load();
    TabBarLook.restore(_prefs);
    AppPageTransition.restore(_prefs);
    _shownUiFontFamily = uiFontFamily;
    notifyListeners();
  }

  @override
  void dispose() {
    SettingsSync.applied.removeListener(_reload);
    FontLibrary.instance.changes.removeListener(_onFontsChanged);
    super.dispose();
  }

  static const AppStyle defaultLightStyle = AppStyle.kraft;
  static const AppStyle defaultDarkStyle = AppStyle.plain;
  static const bool defaultPureBlack = true;

  final SharedPreferences _prefs;

  /// 淺色時 App 介面與閱讀選單的風格（介面風格）。
  late AppStyle lightStyle;

  /// 深色時的介面風格。
  late AppStyle darkStyle;

  /// 淺色時正文（閱讀紙與字）另選的風格；null 跟 [lightStyle]。
  ReaderTextStyle? lightTextStyle;

  /// 深色時正文另選的風格，多了 [NightTextStyle]；null 跟 [darkStyle]。
  ReaderTextStyle? darkTextStyle;

  late bool eveningText;
  int? manualTextNight;

  /// 復原手動選色或「整晚慢慢變」時，一起還原當晚是否暫停。
  void restoreManualTextNight(int? value) {
    if (manualTextNight == value) return;
    manualTextNight = value;
    if (value == null) {
      _prefs.remove(PreferKey.manualTextNight);
    } else {
      _prefs.setInt(PreferKey.manualTextNight, value);
    }
    notifyListeners();
  }

  /// 主動重新打開時，當晚就接回自動換色。
  void setEveningText(bool value) {
    if (eveningText == value) return;
    eveningText = value;
    if (manualTextNight != null) {
      manualTextNight = null;
      _prefs.remove(PreferKey.manualTextNight);
    }
    _prefs.setBool(PreferKey.eveningText, value);
    notifyListeners();
  }

  /// 深色時頁面與閱讀紙一律純黑（[StylePalette.toPureBlack]）。
  late bool pureBlack;

  /// 層次對比，淺色、深色一起調。
  late AppContrast contrast;

  /// 開關、選取與強調按鈕的顏色；預設見 [AppAccent.defaultAccent]。
  late AppAccent accent;

  /// 浮動列、選單等玻璃材質的強度；App 介面與閱讀選單共用。
  late GlassStrength glassStrength;

  /// 全 App 換頁共用的轉場；開 App 時在第一幀前讀
  /// （[AppPageTransition.restore]）。
  AppPageTransition get pageTransition => AppPageTransition.current.value;

  /// 主頁分頁列與搜尋鈕的樣子；開 App 時在第一幀前讀（[TabBarLook.restore]）。
  TabBarLook get tabBarLook => TabBarLook.current.value;

  /// App 的字型（ADR 0045）；閱讀正文可另外選。
  AppFont get uiFont => FontLibrary.instance.appFont;

  /// 移除字型前核對這台手機的兩個選擇，不用打開閱讀器。
  bool fontInUse(AppFont font) =>
      uiFont == font || _prefs.getString(PreferKey.readerFont) == font.id;

  /// 介面目前用的字族。null 交給平台排字。
  String? get uiFontFamily => FontLibrary.instance.familyOf(uiFont);

  AppStyle styleFor(Brightness brightness) =>
      brightness == Brightness.dark ? darkStyle : lightStyle;

  /// 這個深淺的正文風格：另選過的，或跟介面風格。
  ReaderTextStyle textStyleFor(Brightness brightness) =>
      (brightness == Brightness.dark ? darkTextStyle : lightTextStyle) ??
      styleFor(brightness);

  /// 這個深淺實際套用的配色（含強調色、純黑、正文風格與對比）。
  StylePalette paletteFor(Brightness brightness) => styleFor(brightness)
      .paletteFor(brightness, accent, pureBlack: pureBlack)
      .withText(
        textStyleFor(brightness)
            .paletteFor(brightness, accent, pureBlack: pureBlack),
      )
      .withContrast(contrast.factor);

  void setStyle(Brightness brightness, AppStyle value) {
    if (styleFor(brightness) == value) return;
    _splitSharedStyle();
    if (brightness == Brightness.dark) {
      darkStyle = value;
      _prefs.setString(PreferKey.darkStyle, value.name);
    } else {
      lightStyle = value;
      _prefs.setString(PreferKey.lightStyle, value.name);
    }
    notifyListeners();
  }

  /// 選過一次就和介面風格分開，之後換介面風格不再帶著正文換。
  void setTextStyle(
    Brightness brightness,
    ReaderTextStyle? value, {
    DateTime? now,
  }) {
    final dark = brightness == Brightness.dark;
    // 點已選的色票也算手動選色。跨午夜、換書或重開後仍以這次選擇為準。
    final night = dark && eveningText
        ? EveningText.nightOf(now ?? DateTime.now())
        : null;
    final pause = night != null && manualTextNight != night;
    if (pause) {
      manualTextNight = night;
      _prefs.setInt(PreferKey.manualTextNight, night);
    }
    if ((dark ? darkTextStyle : lightTextStyle) == value) {
      if (pause) notifyListeners();
      return;
    }
    if (dark) {
      darkTextStyle = value;
    } else {
      lightTextStyle = value;
    }
    final key = dark ? PreferKey.darkTextStyle : PreferKey.lightTextStyle;
    if (value == null) {
      _prefs.remove(key);
    } else {
      _prefs.setString(key, value.name);
    }
    notifyListeners();
  }

  void setContrast(AppContrast value) {
    if (contrast == value) return;
    contrast = value;
    _prefs.setString(PreferKey.layerContrast, value.name);
    notifyListeners();
  }

  void setPureBlack(bool value) {
    if (pureBlack == value) return;
    pureBlack = value;
    _prefs.setBool(PreferKey.pureBlack, value);
    notifyListeners();
  }

  void setAccent(AppAccent value) {
    if (accent == value) return;
    accent = value;
    _prefs.setString(PreferKey.appAccent, value.name);
    notifyListeners();
  }

  void setGlassStrength(GlassStrength value) {
    if (glassStrength == value) return;
    glassStrength = value;
    _prefs.setString(PreferKey.glassStrength, value.name);
    notifyListeners();
  }

  /// 選了還沒下載的字型就開始下載，好了才換上（[FontLibrary.changes]）。
  void setUiFont(AppFont value) {
    if (uiFont == value) return;
    _prefs.setString(PreferKey.uiFont, value.id);
    _shownUiFontFamily = FontLibrary.instance.familyOf(value);
    FontLibrary.instance.setAppFont(value);
    unawaited(FontLibrary.instance.ensure(value));
    notifyListeners();
  }

  void setPageTransition(AppPageTransition value) {
    if (pageTransition == value) return;
    AppPageTransition.current.value = value;
    _prefs.setString(PreferKey.pageTransition, value.name);
    notifyListeners();
  }

  void setTabBarLook(TabBarLook value) {
    if (tabBarLook == value) return;
    TabBarLook.current.value = value;
    _prefs.setString(PreferKey.tabBarLook, value.name);
    notifyListeners();
  }
}
