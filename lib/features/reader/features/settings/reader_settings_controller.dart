import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:night_reader/core/di/get_it.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/fonts/app_font.dart';
import 'package:night_reader/core/fonts/font_library.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/features/reader/features/brightness/reader_brightness.dart';
import 'package:night_reader/features/reader/features/settings/comic_paper_tint.dart';
import 'package:night_reader/features/reader/features/settings/reader_clock_format.dart';
import 'package:night_reader/features/reader/features/settings/reader_highlight_style.dart';
import 'package:night_reader/features/reader/features/settings/reader_info_item.dart';
import 'package:night_reader/features/reader/features/settings/reader_orientation.dart';
import 'package:night_reader/features/reader/features/settings/reader_page_turn_speed.dart';
import 'package:night_reader/features/reader/text_view/layout/reader_paragraph_layout.dart';
import 'package:night_reader/features/reader/layout/reader_layout_spec.dart';
import 'package:night_reader/features/reader/layout/reader_style_preferences.dart';
import 'package:night_reader/features/reader/features/settings/reader_prefs_repository.dart';
import 'package:night_reader/features/reader/layout/reader_layout_constants.dart';
import 'package:night_reader/shared/theme/app_tokens.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 「排版」卡每一項的值（含看不到的項目）。
typedef _TypographyValues = ({
  bool bodyBold,
  bool titleBold,
  bool titleCenter,
  AppFont readerFont,
  double fontSize,
  double titleFontSize,
  double lineHeight,
  double paragraphSpacing,
  double chapterSpacing,
  double titleSpacing,
  double letterSpacing,
  int textIndent,
});

/// 「版面」卡每一項的值（含看不到的項目）。
typedef _PageLayoutValues = ({
  double paddingHorizontal,
  double paddingTop,
  double paddingBottom,
  int lineChars,
  bool justifyText,
  double edgeFade,
  double footerOffset,
  bool hideStatusBar,
  bool hideNavigationBar,
  ReaderInfoSlots headerInfo,
  ReaderInfoSlots footerInfo,
  ReaderClockFormat clockFormat,
  int progressFractionDigits,
  double infoFontSize,
});

class ReaderSettingsController extends ChangeNotifier {
  /// 建構時就從已預載的 SharedPreferences 同步讀出使用者的設定：閱讀器第一幀
  /// 就照這些設定畫出正文與頁首頁尾的骨架，不必先等一次非同步載入。讀不出來
  /// （例如還原進來的值型別不對）就用預設值，閱讀器照樣打開。
  ReaderSettingsController({
    this._prefsRepository = const ReaderPrefsRepository(),
  }) {
    try {
      final prefs = getIt<SharedPreferences>();
      _prefsRepository.migrate(prefs);
      _persisted = _prefsRepository.read(prefs);
    } catch (error, stackTrace) {
      AppLog.e('閱讀設定讀取失敗: $error', error: error, stackTrace: stackTrace);
      _persisted = ReaderPrefsSnapshot.defaults();
    }
    _initFromCache(_persisted);
    _fonts.changes.addListener(_onFontsChanged);
    // 另一台選了這台還沒下載的字型：開書時在背景下載，好了再換上。
    unawaited(_fonts.ensure(readerFont));
  }

  FontLibrary get _fonts => FontLibrary.instance;

  /// 手機、App 或個別選擇的字型有變時，讓正文用新的字族重排。
  void _onFontsChanged() {
    if (!_disposed) notifyListeners();
  }

  /// 正文目前用的字族。手機字型還沒讀好時，沿用上次排版的字族。
  String? get readerFontFamily => _fonts.familyOf(readerFont, forReader: true);

  static const double minAutoPageSpeed = ReaderPrefsRepository.minAutoPageSpeed;
  static const double maxAutoPageSpeed = ReaderPrefsRepository.maxAutoPageSpeed;
  static const double minPagePadding = ReaderPrefsRepository.minPagePadding;
  static const double maxPagePadding = ReaderPrefsRepository.maxPagePadding;
  static const double minChapterSpacing =
      ReaderPrefsRepository.minChapterSpacing;
  static const double maxChapterSpacing =
      ReaderPrefsRepository.maxChapterSpacing;
  static const double minTitleSpacing = ReaderPrefsRepository.minTitleSpacing;
  static const double maxTitleSpacing = ReaderPrefsRepository.maxTitleSpacing;

  final ReaderPrefsRepository _prefsRepository;

  double fontSize = ReaderPrefsSnapshot.defaults().fontSize;
  double titleFontSize = ReaderPrefsSnapshot.defaults().titleFontSize;
  double lineHeight = ReaderPrefsSnapshot.defaults().lineHeight;
  double paragraphSpacing = ReaderPrefsSnapshot.defaults().paragraphSpacing;
  double chapterSpacing = ReaderPrefsSnapshot.defaults().chapterSpacing;
  double letterSpacing = ReaderPrefsSnapshot.defaults().letterSpacing;
  int textIndent = ReaderPrefsSnapshot.defaults().textIndent;

  /// 正文兩側最少留白；實際的左右邊距照 [lineChars] 算（[paddingHorizontalFor]）。
  double paddingHorizontal = ReaderPrefsSnapshot.defaults().paddingHorizontal;
  int lineChars = ReaderPrefsSnapshot.defaults().lineChars;
  bool justifyText = ReaderPrefsSnapshot.defaults().justifyText;
  double paddingTop = ReaderPrefsSnapshot.defaults().paddingTop;
  double paddingBottom = ReaderPrefsSnapshot.defaults().paddingBottom;
  double footerOffset = ReaderPrefsSnapshot.defaults().footerOffset;
  bool hideStatusBar = ReaderPrefsSnapshot.defaults().hideStatusBar;
  ReaderInfoSlots headerInfo = ReaderPrefsSnapshot.defaults().headerInfo;
  ReaderInfoSlots footerInfo = ReaderPrefsSnapshot.defaults().footerInfo;
  int chineseConvert = ReaderPrefsSnapshot.defaults().chineseConvert;
  bool showIllustrations = ReaderPrefsSnapshot.defaults().showIllustrations;
  double autoPageSpeed = ReaderPrefsSnapshot.defaults().autoPageSpeed;
  bool showAddToShelfAlert = ReaderPrefsSnapshot.defaults().showAddToShelfAlert;
  List<int> clickActions = ReaderPrefsSnapshot.defaults().clickActions;
  ReaderHighlightColor highlightColor =
      ReaderPrefsSnapshot.defaults().highlightColor;
  double highlightStrength = ReaderPrefsSnapshot.defaults().highlightStrength;
  ComicPaperTint comicPaperTint = ReaderPrefsSnapshot.defaults().comicPaperTint;
  bool brightnessAuto = ReaderPrefsSnapshot.defaults().brightnessAuto;
  double brightness = ReaderPrefsSnapshot.defaults().brightness;
  bool volumeKeyPage = ReaderPrefsSnapshot.defaults().volumeKeyPage;
  bool volumeKeyReversed = ReaderPrefsSnapshot.defaults().volumeKeyReversed;
  double titleSpacing = ReaderPrefsSnapshot.defaults().titleSpacing;
  bool keepScreenOn = ReaderPrefsSnapshot.defaults().keepScreenOn;
  ReaderOrientation orientation = ReaderPrefsSnapshot.defaults().orientation;
  bool hideNavigationBar = ReaderPrefsSnapshot.defaults().hideNavigationBar;
  bool fadeRepeatedLines = ReaderPrefsSnapshot.defaults().fadeRepeatedLines;
  int pageTurnOverlap = ReaderPrefsSnapshot.defaults().pageTurnOverlap;
  ReaderPageTurnSpeed pageTurnSpeed =
      ReaderPrefsSnapshot.defaults().pageTurnSpeed;
  ReaderClockFormat clockFormat = ReaderPrefsSnapshot.defaults().clockFormat;
  int progressFractionDigits =
      ReaderPrefsSnapshot.defaults().progressFractionDigits;
  double maxDim = ReaderPrefsSnapshot.defaults().maxDim;
  double edgeFade = ReaderPrefsSnapshot.defaults().edgeFade;
  bool ttsFollow = ReaderPrefsSnapshot.defaults().ttsFollow;
  bool bodyBold = ReaderPrefsSnapshot.defaults().bodyBold;
  bool titleBold = ReaderPrefsSnapshot.defaults().titleBold;
  bool titleCenter = ReaderPrefsSnapshot.defaults().titleCenter;
  double infoFontSize = ReaderPrefsSnapshot.defaults().infoFontSize;
  AppFont readerFont = ReaderPrefsSnapshot.defaults().readerFont;
  int _contentSettingsGeneration = 0;

  /// 最後一次確定落地（載入或保存成功）的設定；保存失敗時據此還原。
  late ReaderPrefsSnapshot _persisted;
  final Map<String, int> _saveGenerations = <String, int>{};
  final StreamController<String> _saveFailures =
      StreamController<String>.broadcast();
  bool _disposed = false;

  /// 設定保存失敗（已還原為先前的值）時發出的提示訊息。
  Stream<String> get saveFailures => _saveFailures.stream;

  int get contentSettingsGeneration => _contentSettingsGeneration;

  /// 重新讀一次設定，接上別處（例如「閱讀偏好」頁）寫入的改動。
  Future<void> loadSettings() async {
    try {
      final snapshot = await _prefsRepository.load();
      _persisted = snapshot;
      // 別處（例如「閱讀偏好」頁）改了繁簡轉換時，重新載入也必須讓正文重轉。
      if (snapshot.chineseConvert != chineseConvert ||
          snapshot.showIllustrations != showIllustrations) {
        _contentSettingsGeneration += 1;
      }
      _initFromCache(snapshot);
      unawaited(_fonts.ensure(readerFont));
      ChineseDisplay.mode.value = chineseConvert;
    } catch (error, stackTrace) {
      // 讀不到就沿用目前的值。
      AppLog.e('閱讀設定載入失敗: $error', error: error, stackTrace: stackTrace);
    } finally {
      if (!_disposed) notifyListeners();
    }
  }

  void _initFromCache(ReaderPrefsSnapshot snapshot) {
    fontSize = snapshot.fontSize;
    titleFontSize = snapshot.titleFontSize;
    lineHeight = normalizeReaderLineHeight(snapshot.lineHeight);
    paragraphSpacing = snapshot.paragraphSpacing;
    chapterSpacing = snapshot.chapterSpacing;
    letterSpacing = snapshot.letterSpacing;
    textIndent = snapshot.textIndent;
    autoPageSpeed = _normalizeAutoPageSpeed(snapshot.autoPageSpeed);
    chineseConvert = snapshot.chineseConvert;
    showIllustrations = snapshot.showIllustrations;
    showAddToShelfAlert = snapshot.showAddToShelfAlert;
    clickActions = List<int>.from(snapshot.clickActions);
    paddingHorizontal = snapshot.paddingHorizontal;
    lineChars = snapshot.lineChars;
    justifyText = snapshot.justifyText;
    paddingTop = snapshot.paddingTop;
    paddingBottom = snapshot.paddingBottom;
    footerOffset = snapshot.footerOffset;
    hideStatusBar = snapshot.hideStatusBar;
    headerInfo = snapshot.headerInfo;
    footerInfo = snapshot.footerInfo;
    highlightColor = snapshot.highlightColor;
    highlightStrength = snapshot.highlightStrength;
    comicPaperTint = snapshot.comicPaperTint;
    brightnessAuto = snapshot.brightnessAuto;
    brightness = snapshot.brightness;
    volumeKeyPage = snapshot.volumeKeyPage;
    volumeKeyReversed = snapshot.volumeKeyReversed;
    titleSpacing = snapshot.titleSpacing;
    keepScreenOn = snapshot.keepScreenOn;
    orientation = snapshot.orientation;
    hideNavigationBar = snapshot.hideNavigationBar;
    pageTurnOverlap = snapshot.pageTurnOverlap;
    fadeRepeatedLines = snapshot.fadeRepeatedLines;
    pageTurnSpeed = snapshot.pageTurnSpeed;
    clockFormat = snapshot.clockFormat;
    progressFractionDigits = snapshot.progressFractionDigits;
    maxDim = snapshot.maxDim;
    edgeFade = snapshot.edgeFade;
    ttsFollow = snapshot.ttsFollow;
    bodyBold = snapshot.bodyBold;
    titleBold = snapshot.titleBold;
    titleCenter = snapshot.titleCenter;
    infoFontSize = snapshot.infoFontSize;
    readerFont = snapshot.readerFont;
  }

  @override
  void dispose() {
    _disposed = true;
    _fonts.changes.removeListener(_onFontsChanged);
    unawaited(_saveFailures.close());
    super.dispose();
  }

  /// 寫入偏好設定。記憶體中的值先行更新讓畫面即時反應；寫入失敗時，
  /// 以最後一次成功落地的值還原並通知，避免畫面顯示一個重開後就消失的設定。
  ///
  /// [field] 區分各設定的寫入序號：連續調整時只有該設定最新一次寫入的
  /// 失敗會觸發還原，較早的失敗不得把較新的值蓋回去。
  void _persist(
    String field,
    Future<void> Function() write, {
    required ReaderPrefsSnapshot Function(ReaderPrefsSnapshot persisted)
    onSaved,
    required void Function(ReaderPrefsSnapshot persisted) restore,
  }) {
    final generation = (_saveGenerations[field] ?? 0) + 1;
    _saveGenerations[field] = generation;
    unawaited(
      Future<void>.sync(write).then(
        (_) => _persisted = onSaved(_persisted),
        onError: (Object error, StackTrace stack) {
          final message = failureMessage('儲存閱讀設定', error, stack);
          if (_disposed || _saveGenerations[field] != generation) return;
          restore(_persisted);
          notifyListeners();
          _saveFailures.add('$message，已恢復原本的值');
        },
      ),
    );
  }

  /// 存一個單純設定；寫入失敗時還原成最後落地的值（經 [restoreAs] 修正）。
  void _save<T>(
    ReaderSetting<T> setting,
    T value, {
    required void Function(T value) put,
    T Function(T persisted)? restoreAs,
  }) {
    _persist(
      setting.key,
      () => _prefsRepository.save(setting, value),
      onSaved: (persisted) => persisted.withValue(setting, value),
      restore: (persisted) {
        final restored = persisted.valueOf(setting);
        put(restoreAs == null ? restored : restoreAs(restored));
      },
    );
  }

  /// 改一個單純設定：與目前值相同就不動（[force] 時照寫）；否則更新欄位、
  /// 存檔並通知。[same] 決定「相同」的判斷，預設用 `==`。
  void _set<T>(
    ReaderSetting<T> setting,
    T value, {
    required T current,
    required void Function(T value) put,
    bool force = false,
    bool Function(T current, T value)? same,
    T Function(T persisted)? restoreAs,
  }) {
    final unchanged = same == null ? current == value : same(current, value);
    if (unchanged && !force) return;
    put(value);
    _save(setting, value, put: put, restoreAs: restoreAs);
    notifyListeners();
  }

  /// 排版的一項：有變才更新欄位，存檔每次都做（排版那幾項每次都寫）。回傳欄位有沒有變。
  bool _typography<T>(
    ReaderSetting<T> setting,
    T current,
    T value,
    void Function(T value) put, {
    T Function(T persisted)? restoreAs,
  }) {
    final changed = current != value;
    if (changed) put(value);
    _save(setting, value, put: put, restoreAs: restoreAs);
    return changed;
  }

  static bool _nearlyEqual(double current, double value) =>
      (current - value).abs() < 0.001;

  /// 正文一個字格的寬度（含字距與正文粗細）；量不到時是 null。
  double? get cellWidth => const ReaderParagraphLayout().measureCellWidth(
    fontSize: fontSize,
    letterSpacing: letterSpacing,
    bold: bodyBold,
    fontFamily: readerFontFamily,
  );

  /// 畫面寬 [viewportWidth] 時一行最多放得下幾個字（兩側留最少留白）。
  int lineCapacityFor(double viewportWidth) {
    final cell = cellWidth;
    if (cell == null) return 0;
    return ReaderTextLayoutFrame.lineCapacity(
      viewportWidth: viewportWidth,
      minPadding: paddingHorizontal,
      cellWidth: cell,
    );
  }

  /// 畫面寬 [viewportWidth] 時正文的左右邊距，頁首頁尾的左右內距也用它：
  /// 照每行字數把正文欄收窄置中，放不下就撐滿、只留最少留白。
  double paddingHorizontalFor(double viewportWidth) =>
      ReaderTextLayoutFrame.sidePadding(
        viewportWidth: viewportWidth,
        minPadding: paddingHorizontal,
        cellWidth: cellWidth,
        lineChars: lineChars,
      );

  /// 閱讀選單與面板最窄的寬度：下方選單的一排圓鈕與面板的步進列在這個
  /// 寬度都放得下（一般手機的寬度）。
  static const double menuMinWidth = 360;

  /// 閱讀選單與面板左右對齊的位置（畫面寬 [viewportWidth]）：正文欄照
  /// 每行字數收窄時，上下選單與面板的左右緣對齊正文的左右邊，但不窄過
  /// [menuMinWidth]，面板也不寬過其他底部面板（`ReaderMenuSheet.widthFor`）；
  /// 沒收窄（手機直拿）時是 null，上下選單的位置照
  /// [menuInsetFor]、面板照預設寬度。
  double? menuSideFor(double viewportWidth) {
    final side = math.min(
      paddingHorizontalFor(viewportWidth),
      (viewportWidth - menuMinWidth) / 2,
    );
    return side > paddingHorizontal ? side : null;
  }

  /// 沒收窄時上下選單比正文的左右邊再往外推多少：膠囊兩端連圓角一起蓋住
  /// 每一行的頭尾（使用者 2026-11-05 從「對齊正文」「外推 4」選定）。
  static const double menuTextOverhang = 4;

  /// 上下選單離畫面左右邊最少多遠：正文貼著畫面邊時，選單也不貼死。
  static const double menuMinInset = 4;

  /// 上下選單離畫面左右邊多遠（畫面寬 [viewportWidth]）：正文欄
  /// 收窄時是 [menuSideFor]；沒收窄時比正文的左右邊再往外
  /// [menuTextOverhang]，正文留白夠寬時照原本離邊 16，最少 [menuMinInset]。
  double menuInsetFor(double viewportWidth) =>
      menuSideFor(viewportWidth) ??
      (paddingHorizontalFor(viewportWidth) - menuTextOverhang)
          .clamp(menuMinInset, AppGrouped.margin)
          .toDouble();

  ReaderStylePreferences readStyleFor(
    EdgeInsets mediaPadding, {
    required double viewportWidth,
    bool topInfoReservedExternally = false,
    bool bottomInfoReservedExternally = false,
  }) {
    final horizontal = paddingHorizontalFor(viewportWidth);
    final top =
        (topInfoReservedExternally
            ? 0.0
            : mediaPadding.top * kReaderContentTopSafeAreaFactor) +
        kReaderContentTopSpacing;
    final bottom = bottomInfoReservedExternally ? 0.0 : mediaPadding.bottom;
    return ReaderStylePreferences(
      fontSize: fontSize,
      lineHeight: normalizeReaderLineHeight(lineHeight),
      letterSpacing: letterSpacing,
      paragraphSpacing: paragraphSpacing,
      chapterSpacing: chapterSpacing,
      paddingTop: top,
      paddingBottom: bottom,
      paddingLeft: horizontal,
      paddingRight: horizontal,
      justify: justifyText,
      bold: bodyBold,
      titleBold: titleBold,
      titleCenter: titleCenter,
      fontFamily: readerFontFamily,
      textIndent: textIndent,
      titleFontSize: titleFontSize,
      titleSpacing: titleSpacing,
    );
  }

  void setTypography({
    double? fontSize,
    double? titleFontSize,
    double? lineHeight,
    double? paragraphSpacing,
    double? chapterSpacing,
    double? titleSpacing,
    double? letterSpacing,
    int? textIndent,
  }) {
    var changed = false;
    if (titleSpacing != null) {
      changed |= _typography(
        ReaderSettings.titleSpacing,
        this.titleSpacing,
        titleSpacing,
        (value) => this.titleSpacing = value,
      );
    }
    if (textIndent != null) {
      changed |= _typography(
        ReaderSettings.textIndent,
        this.textIndent,
        textIndent,
        (value) => this.textIndent = value,
      );
    }
    if (fontSize != null) {
      changed |= _typography(
        ReaderSettings.fontSize,
        this.fontSize,
        fontSize,
        (value) => this.fontSize = value,
      );
    }
    if (titleFontSize != null) {
      changed |= _typography(
        ReaderSettings.titleFontSize,
        this.titleFontSize,
        titleFontSize,
        (value) => this.titleFontSize = value,
      );
    }
    if (lineHeight != null) {
      changed |= _typography(
        ReaderSettings.lineHeight,
        this.lineHeight,
        normalizeReaderLineHeight(lineHeight),
        (value) => this.lineHeight = value,
        restoreAs: normalizeReaderLineHeight,
      );
    }
    if (paragraphSpacing != null) {
      changed |= _typography(
        ReaderSettings.paragraphSpacing,
        this.paragraphSpacing,
        paragraphSpacing,
        (value) => this.paragraphSpacing = value,
      );
    }
    if (chapterSpacing != null) {
      changed |= _typography(
        ReaderSettings.chapterSpacing,
        this.chapterSpacing,
        chapterSpacing,
        (value) => this.chapterSpacing = value,
      );
    }
    if (letterSpacing != null) {
      changed |= _typography(
        ReaderSettings.letterSpacing,
        this.letterSpacing,
        letterSpacing,
        (value) => this.letterSpacing = value,
      );
    }
    if (changed) notifyListeners();
  }

  /// 排版這張卡的每一項（含看不到的）；恢復預設與復原都照這份清單寫。
  _TypographyValues get _typographyValues => (
    bodyBold: bodyBold,
    titleBold: titleBold,
    titleCenter: titleCenter,
    readerFont: readerFont,
    fontSize: fontSize,
    titleFontSize: titleFontSize,
    lineHeight: lineHeight,
    paragraphSpacing: paragraphSpacing,
    chapterSpacing: chapterSpacing,
    titleSpacing: titleSpacing,
    letterSpacing: letterSpacing,
    textIndent: textIndent,
  );

  static _TypographyValues get _defaultTypographyValues {
    final defaults = ReaderPrefsSnapshot.defaults();
    return (
      bodyBold: defaults.bodyBold,
      titleBold: defaults.titleBold,
      titleCenter: defaults.titleCenter,
      readerFont: defaults.readerFont,
      fontSize: defaults.fontSize,
      titleFontSize: defaults.titleFontSize,
      lineHeight: defaults.lineHeight,
      paragraphSpacing: defaults.paragraphSpacing,
      chapterSpacing: defaults.chapterSpacing,
      titleSpacing: defaults.titleSpacing,
      letterSpacing: defaults.letterSpacing,
      textIndent: defaults.textIndent,
    );
  }

  void _applyTypography(_TypographyValues values) {
    setBodyBold(values.bodyBold, force: true);
    setTitleBold(values.titleBold, force: true);
    setTitleCenter(values.titleCenter, force: true);
    setReaderFont(values.readerFont, force: true);
    setTypography(
      fontSize: values.fontSize,
      titleFontSize: values.titleFontSize,
      lineHeight: values.lineHeight,
      paragraphSpacing: values.paragraphSpacing,
      chapterSpacing: values.chapterSpacing,
      titleSpacing: values.titleSpacing,
      letterSpacing: values.letterSpacing,
      textIndent: values.textIndent,
    );
  }

  /// 將字號、標題、行高、字距、段距、章節間距、首行縮排、粗細、標題對齊與
  /// 正文字型恢復為預設值。傳回把它們寫回重設前的函式（「復原」用）；
  /// 控制器已釋放時什麼都不做。
  VoidCallback resetTypography() {
    final before = _typographyValues;
    _applyTypography(_defaultTypographyValues);
    return () {
      if (!_disposed) _applyTypography(before);
    };
  }

  /// 正文粗細、標題粗細、標題對齊與正文字型是否都是預設值。
  bool get isTypographyChoicesDefault {
    final defaults = ReaderPrefsSnapshot.defaults();
    return bodyBold == defaults.bodyBold &&
        titleBold == defaults.titleBold &&
        titleCenter == defaults.titleCenter &&
        readerFont == defaults.readerFont;
  }

  void setBodyBold(bool value, {bool force = false}) => _set(
    ReaderSettings.bodyBold,
    value,
    current: bodyBold,
    put: (v) => bodyBold = v,
    force: force,
  );

  void setTitleBold(bool value, {bool force = false}) => _set(
    ReaderSettings.titleBold,
    value,
    current: titleBold,
    put: (v) => titleBold = v,
    force: force,
  );

  void setTitleCenter(bool value, {bool force = false}) => _set(
    ReaderSettings.titleCenter,
    value,
    current: titleCenter,
    put: (v) => titleCenter = v,
    force: force,
  );

  /// 正文字型；選了還沒下載的就開始下載，好了才換上（[_onFontsChanged]）。
  void setReaderFont(AppFont value, {bool force = false}) {
    if (readerFont == value && !force) return;
    readerFont = value;
    _save(ReaderSettings.readerFont, value, put: (v) => readerFont = v);
    unawaited(_fonts.ensure(value));
    notifyListeners();
  }

  /// 頁首頁尾資訊的字級；那一列跟著變高，正文區跟著讓出位置。
  void setInfoFontSize(double value, {bool force = false}) {
    final normalized = ReaderPrefsRepository.normalizeInfoFontSize(value);
    _set(
      ReaderSettings.infoFontSize,
      normalized,
      current: infoFontSize,
      put: (v) => infoFontSize = v,
      force: force,
    );
  }

  void setAutoPageSpeed(double value) {
    final normalized = _normalizeAutoPageSpeed(value);
    _set(
      ReaderSettings.autoPageSpeed,
      normalized,
      current: autoPageSpeed,
      put: (v) => autoPageSpeed = v,
      same: _nearlyEqual,
      restoreAs: _normalizeAutoPageSpeed,
    );
  }

  void setHighlightColor(ReaderHighlightColor value) => _set(
    ReaderSettings.highlightColor,
    value,
    current: highlightColor,
    put: (v) => highlightColor = v,
  );

  void setComicPaperTint(ComicPaperTint value) => _set(
    ReaderSettings.comicPaperTint,
    value,
    current: comicPaperTint,
    put: (v) => comicPaperTint = v,
  );

  void setHighlightStrength(double value) {
    final normalized = ReaderHighlightStrength.normalize(value);
    _set(
      ReaderSettings.highlightStrength,
      normalized,
      current: highlightStrength,
      put: (v) => highlightStrength = v,
      same: _nearlyEqual,
    );
  }

  /// 亮度改回跟隨系統，或改用自己的亮度（沿用上次調的位置）。
  void setBrightnessAuto(bool value) => _set(
    ReaderSettings.brightnessAuto,
    value,
    current: brightnessAuto,
    put: (v) => brightnessAuto = v,
  );

  /// 拖動亮度條：改用自己的亮度並立刻套用。拖動中 [persist] 為 false，
  /// 放開時再寫入一次，不在每一格都寫偏好設定。
  void setBrightness(double value, {bool persist = true}) {
    final normalized = ReaderBrightness.normalize(value);
    final changed = brightness != normalized || brightnessAuto;
    brightness = normalized;
    if (brightnessAuto) setBrightnessAuto(false);
    if (persist) {
      _save(ReaderSettings.brightness, normalized, put: (v) => brightness = v);
    }
    if (changed) notifyListeners();
  }

  void setVolumeKeyPage(bool value) => _set(
    ReaderSettings.volumeKeyPage,
    value,
    current: volumeKeyPage,
    put: (v) => volumeKeyPage = v,
  );

  void setVolumeKeyReversed(bool value) => _set(
    ReaderSettings.volumeKeyReversed,
    value,
    current: volumeKeyReversed,
    put: (v) => volumeKeyReversed = v,
  );

  void setKeepScreenOn(bool value) => _set(
    ReaderSettings.keepScreenOn,
    value,
    current: keepScreenOn,
    put: (v) => keepScreenOn = v,
  );

  void setOrientation(ReaderOrientation value) => _set(
    ReaderSettings.orientation,
    value,
    current: orientation,
    put: (v) => orientation = v,
  );

  void setHideNavigationBar(bool value, {bool force = false}) => _set(
    ReaderSettings.hideNavigationBar,
    value,
    current: hideNavigationBar,
    put: (v) => hideNavigationBar = v,
    force: force,
  );

  void setPageTurnOverlap(int value) {
    final normalized = ReaderPrefsRepository.normalizePageTurnOverlap(value);
    _set(
      ReaderSettings.pageTurnOverlap,
      normalized,
      current: pageTurnOverlap,
      put: (v) => pageTurnOverlap = v,
    );
  }

  void setFadeRepeatedLines(bool value) => _set(
    ReaderSettings.fadeRepeatedLines,
    value,
    current: fadeRepeatedLines,
    put: (v) => fadeRepeatedLines = v,
  );

  void setPageTurnSpeed(ReaderPageTurnSpeed value) => _set(
    ReaderSettings.pageTurnSpeed,
    value,
    current: pageTurnSpeed,
    put: (v) => pageTurnSpeed = v,
  );

  void setClockFormat(ReaderClockFormat value, {bool force = false}) => _set(
    ReaderSettings.clockFormat,
    value,
    current: clockFormat,
    put: (v) => clockFormat = v,
    force: force,
  );

  void setProgressFractionDigits(int value, {bool force = false}) {
    final normalized = ReaderPrefsRepository.normalizeProgressFractionDigits(
      value,
    );
    _set(
      ReaderSettings.progressFractionDigits,
      normalized,
      current: progressFractionDigits,
      put: (v) => progressFractionDigits = v,
      force: force,
    );
  }

  void setMaxDim(double value) {
    final normalized = ReaderBrightness.normalizeMaxDim(value);
    _set(
      ReaderSettings.maxDim,
      normalized,
      current: maxDim,
      put: (v) => maxDim = v,
    );
  }

  void setEdgeFade(double value, {bool force = false}) {
    final normalized = ReaderPrefsRepository.normalizeEdgeFade(value);
    _set(
      ReaderSettings.edgeFade,
      normalized,
      current: edgeFade,
      put: (v) => edgeFade = v,
      force: force,
    );
  }

  void setTtsFollow(bool value) => _set(
    ReaderSettings.ttsFollow,
    value,
    current: ttsFollow,
    put: (v) => ttsFollow = v,
  );

  /// 繁簡轉換：換了才讓正文重轉（[_contentSettingsGeneration]）並更新顯示模式。
  void setChineseConvert(int value) => _set(
    ReaderSettings.chineseConvert,
    value,
    current: chineseConvert,
    put: _putChineseConvert,
  );

  void _putChineseConvert(int value) {
    if (chineseConvert == value) return;
    chineseConvert = value;
    _contentSettingsGeneration += 1;
    ChineseDisplay.mode.value = value;
  }

  /// 顯示插圖（ADR 0050）：換了讓正文重轉，插圖跟著出現或拿掉。
  void setShowIllustrations(bool value) => _set(
    ReaderSettings.showIllustrations,
    value,
    current: showIllustrations,
    put: (v) {
      if (showIllustrations == v) return;
      showIllustrations = v;
      _contentSettingsGeneration += 1;
    },
  );

  void setClickAction(int zone, int action) {
    if (zone < 0 || zone >= clickActions.length) return;
    _setClickActions(List<int>.from(clickActions)..[zone] = action);
  }

  /// 點擊區域恢復預設。傳回寫回重設前的函式（「復原」用）；控制器已釋放時
  /// 什麼都不做。
  VoidCallback resetClickActions() {
    final before = List<int>.of(clickActions);
    _setClickActions(ReaderPrefsSnapshot.defaults().clickActions);
    return () {
      if (!_disposed) _setClickActions(before);
    };
  }

  void _setClickActions(List<int> next) {
    clickActions = next;
    _save(
      ReaderSettings.clickActions,
      next,
      put: (v) => clickActions = v,
      restoreAs: (v) => List<int>.from(v),
    );
    notifyListeners();
  }

  void setPagePadding({
    double? horizontal,
    double? top,
    double? bottom,
    bool force = false,
  }) {
    var changed = false;
    if (horizontal != null) {
      final value = _normalizePagePadding(horizontal);
      if (force || paddingHorizontal != value) {
        paddingHorizontal = value;
        changed = true;
        _save(
          ReaderSettings.paddingHorizontal,
          value,
          put: (v) => paddingHorizontal = v,
        );
      }
    }
    if (top != null) {
      final value = _normalizePagePadding(top);
      if (force || paddingTop != value) {
        paddingTop = value;
        changed = true;
        _save(ReaderSettings.paddingTop, value, put: (v) => paddingTop = v);
      }
    }
    if (bottom != null) {
      final value = _normalizePagePadding(bottom);
      if (force || paddingBottom != value) {
        paddingBottom = value;
        changed = true;
        _save(
          ReaderSettings.paddingBottom,
          value,
          put: (v) => paddingBottom = v,
        );
      }
    }
    if (changed) notifyListeners();
  }

  void setLineChars(int value, {bool force = false}) {
    final normalized = ReaderPrefsRepository.normalizeLineChars(value);
    _set(
      ReaderSettings.lineChars,
      normalized,
      current: lineChars,
      put: (v) => lineChars = v,
      force: force,
    );
  }

  /// 頁尾資訊列底部到畫面底部的距離。
  void setFooterOffset(double value, {bool force = false}) {
    final normalized = _normalizePagePadding(value);
    _set(
      ReaderSettings.footerOffset,
      normalized,
      current: footerOffset,
      put: (v) => footerOffset = v,
      force: force,
    );
  }

  void setJustifyText(bool value, {bool force = false}) => _set(
    ReaderSettings.justifyText,
    value,
    current: justifyText,
    put: (v) => justifyText = v,
    force: force,
  );

  /// 版面這張卡的每一項（含看不到的頁首頁尾項目、時間格式）；恢復預設與
  /// 復原都照這份清單寫。
  _PageLayoutValues get _pageLayoutValues => (
    paddingHorizontal: paddingHorizontal,
    paddingTop: paddingTop,
    paddingBottom: paddingBottom,
    lineChars: lineChars,
    justifyText: justifyText,
    edgeFade: edgeFade,
    footerOffset: footerOffset,
    hideStatusBar: hideStatusBar,
    hideNavigationBar: hideNavigationBar,
    headerInfo: headerInfo,
    footerInfo: footerInfo,
    clockFormat: clockFormat,
    progressFractionDigits: progressFractionDigits,
    infoFontSize: infoFontSize,
  );

  static _PageLayoutValues get _defaultPageLayoutValues {
    final defaults = ReaderPrefsSnapshot.defaults();
    return (
      paddingHorizontal: defaults.paddingHorizontal,
      paddingTop: defaults.paddingTop,
      paddingBottom: defaults.paddingBottom,
      lineChars: defaults.lineChars,
      justifyText: defaults.justifyText,
      edgeFade: defaults.edgeFade,
      footerOffset: defaults.footerOffset,
      hideStatusBar: defaults.hideStatusBar,
      hideNavigationBar: defaults.hideNavigationBar,
      headerInfo: defaults.headerInfo,
      footerInfo: defaults.footerInfo,
      clockFormat: defaults.clockFormat,
      progressFractionDigits: defaults.progressFractionDigits,
      infoFontSize: defaults.infoFontSize,
    );
  }

  /// 一律把 [values] 寫入（`force`），不看記憶體裡的值：畫面開著時另一台
  /// 的設定同步進來，記憶體裡還是舊值，看起來已是預設就不寫，另一台的值會
  /// 留著。排版那幾項（[setTypography]）本來就每次都寫。
  void _applyPageLayout(_PageLayoutValues values) {
    setPagePadding(
      horizontal: values.paddingHorizontal,
      top: values.paddingTop,
      bottom: values.paddingBottom,
      force: true,
    );
    setLineChars(values.lineChars, force: true);
    setJustifyText(values.justifyText, force: true);
    setEdgeFade(values.edgeFade, force: true);
    setFooterOffset(values.footerOffset, force: true);
    setHideStatusBar(values.hideStatusBar, force: true);
    setHideNavigationBar(values.hideNavigationBar, force: true);
    setHeaderInfo(values.headerInfo, force: true);
    setFooterInfo(values.footerInfo, force: true);
    setClockFormat(values.clockFormat, force: true);
    setProgressFractionDigits(values.progressFractionDigits, force: true);
    setInfoFontSize(values.infoFontSize, force: true);
  }

  /// 將每行字數、邊距、左右對齊、上下緣漸隱、頁尾位置、系統列與頁首／頁尾（含時間
  /// 與進度的格式）恢復為預設值。傳回把它們寫回重設前的函式（「復原」用）；
  /// 控制器已釋放時什麼都不做。
  VoidCallback resetPageLayout() {
    final before = _pageLayoutValues;
    _applyPageLayout(_defaultPageLayoutValues);
    return () {
      if (!_disposed) _applyPageLayout(before);
    };
  }

  bool get isPageLayoutDefault => _pageLayoutValues == _defaultPageLayoutValues;

  void setHideStatusBar(bool value, {bool force = false}) => _set(
    ReaderSettings.hideStatusBar,
    value,
    current: hideStatusBar,
    put: (v) => hideStatusBar = v,
    force: force,
  );

  void setHeaderInfo(ReaderInfoSlots value, {bool force = false}) => _set(
    ReaderSettings.headerInfo,
    value,
    current: headerInfo,
    put: (v) => headerInfo = v,
    force: force,
  );

  void setFooterInfo(ReaderInfoSlots value, {bool force = false}) => _set(
    ReaderSettings.footerInfo,
    value,
    current: footerInfo,
    put: (v) => footerInfo = v,
    force: force,
  );

  double _normalizePagePadding(double value) {
    if (!value.isFinite) return 0.0;
    return value.clamp(minPagePadding, maxPagePadding).toDouble();
  }

  double _normalizeAutoPageSpeed(double value) {
    if (!value.isFinite) return ReaderPrefsSnapshot.defaults().autoPageSpeed;
    return value.clamp(minAutoPageSpeed, maxAutoPageSpeed).toDouble();
  }
}
