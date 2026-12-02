import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/chinese/ui_language.dart';

/// App 的系統介面字：輸入框與可選文字的「剪下、複製、貼上、全選」、返回與
/// 更多這類提示，以及讀屏用的遮罩名稱。
///
/// App 的介面固定是中文（ADR 0066），但 `MaterialApp` 刻意沒有宣告中文語系：
/// 一宣告，`Localizations.localeOf` 就從 en_US 變成 zh_TW，`RichText` 用它
/// 選漢字字形，整個介面的字形會跟著變。這裡只換系統元件的字，語系維持原樣，
/// 不動字型挑選與排版量測。
///
/// 介面是簡體時，[AppLocalizationsScope] 會用帶 `simplified` 的 delegate
/// 換一次資源；字一樣走 [UiLanguageText.toSimplified]，不另寫一份簡體表。
class AppMaterialLocalizations extends DefaultMaterialLocalizations {
  const AppMaterialLocalizations({this.simplified = false});

  /// 介面是簡體時，系統元件的字也照介面語言轉。
  final bool simplified;

  static const LocalizationsDelegate<MaterialLocalizations> delegate =
      _AppMaterialLocalizationsDelegate();

  static LocalizationsDelegate<MaterialLocalizations> delegateFor({
    required bool simplified,
  }) => _AppMaterialLocalizationsDelegate(simplified: simplified);

  String _text(String text) =>
      simplified ? UiLanguageText.toSimplified(text) : text;

  @override
  String get cutButtonLabel => _text('剪下');

  @override
  String get copyButtonLabel => _text('複製');

  @override
  String get pasteButtonLabel => _text('貼上');

  @override
  String get selectAllButtonLabel => _text('全選');

  @override
  String get shareButtonLabel => _text('分享');

  @override
  String get searchWebButtonLabel => _text('搜尋');

  @override
  String get lookUpButtonLabel => _text('查詢');

  @override
  String get scanTextButtonLabel => _text('掃描文字');

  @override
  String get deleteButtonTooltip => _text('刪除');

  @override
  String get moreButtonTooltip => _text('更多');

  @override
  String get backButtonTooltip => _text('返回');

  @override
  String get closeButtonTooltip => _text('關閉');

  @override
  String get clearButtonTooltip => _text('清除');

  @override
  String get showMenuTooltip => _text('顯示選單');

  @override
  String get popupMenuLabel => _text('彈出選單');

  @override
  String get menuDismissLabel => _text('關閉選單');

  @override
  String get modalBarrierDismissLabel => _text('關閉');

  @override
  String get scrimLabel => _text('遮罩');

  @override
  String scrimOnTapHint(String modalRouteContentName) =>
      _text('關閉「$modalRouteContentName」');

  @override
  String get bottomSheetLabel => _text('底部面板');

  @override
  String get dialogLabel => _text('提示框');

  @override
  String get alertDialogLabel => _text('提示框');

  @override
  String get drawerLabel => _text('導覽選單');

  @override
  String get openAppDrawerTooltip => _text('開啟導覽選單');

  @override
  String get refreshIndicatorSemanticLabel => _text('重新整理');
}

class _AppMaterialLocalizationsDelegate
    extends LocalizationsDelegate<MaterialLocalizations> {
  const _AppMaterialLocalizationsDelegate({this.simplified = false});

  final bool simplified;

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<MaterialLocalizations> load(Locale locale) =>
      SynchronousFuture<MaterialLocalizations>(
        AppMaterialLocalizations(simplified: simplified),
      );

  @override
  bool shouldReload(_AppMaterialLocalizationsDelegate old) =>
      simplified != old.simplified;
}

/// iOS 的選取工具列字（`CupertinoTextSelectionToolbarButton`）走的不是
/// Material 那一套，另外給一份；同樣不改語系。
class AppCupertinoLocalizations extends DefaultCupertinoLocalizations {
  const AppCupertinoLocalizations({this.simplified = false});

  /// 介面是簡體時，系統元件的字也照介面語言轉。
  final bool simplified;

  static const LocalizationsDelegate<CupertinoLocalizations> delegate =
      _AppCupertinoLocalizationsDelegate();

  static LocalizationsDelegate<CupertinoLocalizations> delegateFor({
    required bool simplified,
  }) => _AppCupertinoLocalizationsDelegate(simplified: simplified);

  String _text(String text) =>
      simplified ? UiLanguageText.toSimplified(text) : text;

  @override
  String get cutButtonLabel => _text('剪下');

  @override
  String get copyButtonLabel => _text('複製');

  @override
  String get pasteButtonLabel => _text('貼上');

  @override
  String get selectAllButtonLabel => _text('全選');

  @override
  String get shareButtonLabel => _text('分享…');

  @override
  String get searchWebButtonLabel => _text('搜尋');

  @override
  String get lookUpButtonLabel => _text('查詢');

  @override
  String get clearButtonLabel => _text('清除');

  @override
  String get cancelButtonLabel => _text('取消');

  @override
  String get backButtonLabel => _text('返回');
}

class _AppCupertinoLocalizationsDelegate
    extends LocalizationsDelegate<CupertinoLocalizations> {
  const _AppCupertinoLocalizationsDelegate({this.simplified = false});

  final bool simplified;

  @override
  bool isSupported(Locale locale) => true;

  @override
  Future<CupertinoLocalizations> load(Locale locale) =>
      SynchronousFuture<CupertinoLocalizations>(
        AppCupertinoLocalizations(simplified: simplified),
      );

  @override
  bool shouldReload(_AppCupertinoLocalizationsDelegate old) =>
      simplified != old.simplified;
}

/// 讓系統元件的字跟著介面的繁簡換；掛在 `UiLanguageScope` 與
/// `ChineseDisplayScope` 底下，[Localizations.localeOf] 仍是 en_US。
///
/// 只換資源、不改語系：`Localizations.override` 沿用目前的 en_US，換上
/// 帶 `simplified` 的 delegate；切換介面語言時 delegate 的 `shouldReload`
/// 讓這棵子樹重新載入字，不用重開 App。
class AppLocalizationsScope extends StatelessWidget {
  const AppLocalizationsScope({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final simplified = UiLanguageScope.isSimplified(context);
    if (simplified) {
      // 字典還沒載完時先顯示繁體；載完由這裡登記的重建換成簡體。
      ChineseDisplay.readyOf(context);
    }
    return Localizations.override(
      context: context,
      delegates: <LocalizationsDelegate<dynamic>>[
        AppMaterialLocalizations.delegateFor(simplified: simplified),
        AppCupertinoLocalizations.delegateFor(simplified: simplified),
      ],
      child: child,
    );
  }
}
