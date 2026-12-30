import 'package:flutter/material.dart';
import 'package:night_reader/core/ai_find/ai_find_avoid.dart';
import 'package:night_reader/core/ai_find/ai_find_prompt.dart';
import 'package:night_reader/core/ai_repair/ai_repair_settings.dart';
import 'package:night_reader/core/app_update/update_preferences.dart';
import 'package:night_reader/core/assistant/assistant_preference.dart';
import 'package:night_reader/core/chinese/chinese_display.dart';
import 'package:night_reader/core/constant/prefer_key.dart';
import 'package:night_reader/core/fonts/app_font.dart';
import 'package:night_reader/core/playback/tts_service.dart';
import 'package:night_reader/features/audiobook/audiobook_player.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/features/reader/features/brightness/reader_brightness.dart';
import 'package:night_reader/features/reader/features/menu/reader_tap_action.dart';
import 'package:night_reader/features/reader/features/settings/comic_paper_tint.dart';
import 'package:night_reader/features/reader/features/settings/reader_clock_format.dart';
import 'package:night_reader/features/reader/features/settings/reader_highlight_style.dart';
import 'package:night_reader/features/reader/features/settings/reader_info_item.dart';
import 'package:night_reader/features/reader/features/settings/reader_orientation.dart';
import 'package:night_reader/features/reader/features/settings/reader_page_turn_speed.dart';
import 'package:night_reader/features/reader/features/settings/reader_prefs_repository.dart';
import 'package:night_reader/features/reader/layout/reader_layout_constants.dart';
import 'package:night_reader/features/search/ai_find/ai_find_page.dart';
import 'package:night_reader/features/settings/settings_provider.dart';
import 'package:night_reader/features/settings/theme_settings_provider.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/shelf_look.dart';
import 'package:night_reader/shared/theme/app_chrome.dart';
import 'package:night_reader/shared/theme/app_style.dart';
import 'package:night_reader/shared/widgets/glass/tab_bar_look.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 每項只登記一次。新增設定時由測試核對 PreferKey、閱讀設定及同步清單。
List<AssistantPreference<Object?>> assistantPreferences(
  SharedPreferences prefs,
  SettingsProvider app,
  ThemeSettingsProvider theme,
  BookshelfProvider shelf,
) {
  const repository = ReaderPrefsRepository();
  final updates = UpdatePreferences();
  final ai = AiRepairSettings(prefs);

  AssistantPreference<T> reader<T>(
    ReaderSetting<T> setting,
    String label,
    PreferenceValues<T> values,
  ) {
    Future<void> write(T value) async {
      repository.migrate(prefs);
      await repository.save(setting, value);
      if (setting == ReaderSettings.chineseConvert) {
        ChineseDisplay.mode.value = ReaderSettings.chineseConvert.read(prefs);
      }
    }

    return AssistantPreference(
      setting.key,
      label,
      () => setting.read(prefs),
      write,
      values,
      // 沒選過的標題字號跟著正文變。復原成同一個數字會讓它從此不再跟。
      captureUndo: setting != ReaderSettings.titleFontSize
          ? null
          : (before) => prefs.containsKey(setting.key)
                ? () => write(before)
                : () => prefs.remove(setting.key),
    );
  }

  final level = numberRange(0.0, 1.0, 0.01);
  final padding = numberRange(
    ReaderPrefsRepository.minPagePadding,
    ReaderPrefsRepository.maxPagePadding,
    2.0,
  );
  final styles = choices({for (final v in AppStyle.values) v.label: v});
  final fonts = {for (final v in AppFont.values) v.label: v};
  final info = choices({for (final v in ReaderInfoItem.values) v.label: v});
  const zones = ['左上', '上中', '右上', '中左', '中央', '中右', '左下', '下中', '右下'];
  return [
    reader(ReaderSettings.fontSize, '正文字號', numberRange(14.0, 40.0, 0.5)),
    reader(ReaderSettings.titleFontSize, '標題字號', numberRange(14.0, 48.0, 1.0)),
    reader(
      ReaderSettings.lineHeight,
      '行高',
      numberRange(kReaderMinLineHeight, kReaderMaxLineHeight, 0.1),
    ),
    reader(
      ReaderSettings.titleSpacing,
      '標題間距',
      numberRange(
        ReaderPrefsRepository.minTitleSpacing,
        ReaderPrefsRepository.maxTitleSpacing,
        0.1,
      ),
    ),
    reader(ReaderSettings.paragraphSpacing, '段距', numberRange(0.0, 3.0, 0.1)),
    reader(
      ReaderSettings.chapterSpacing,
      '章節間距',
      numberRange(
        ReaderPrefsRepository.minChapterSpacing,
        ReaderPrefsRepository.maxChapterSpacing,
        0.5,
      ),
    ),
    reader(ReaderSettings.letterSpacing, '字距', numberRange(0.0, 4.0, 0.1)),
    reader(ReaderSettings.textIndent, '首行縮排', numberRange(0, 4, 1)),
    reader(
      ReaderSettings.lineChars,
      '每行字數',
      numberRange(
        ReaderPrefsRepository.lineCharsRange.min,
        ReaderPrefsRepository.lineCharsRange.max,
        1,
      ),
    ),
    reader(ReaderSettings.paddingTop, '上方留白', padding),
    reader(ReaderSettings.paddingBottom, '下方留白', padding),
    reader(ReaderSettings.footerOffset, '頁尾位置', padding),
    reader(
      ReaderSettings.edgeFade,
      '上下緣漸隱',
      numberRange(
        ReaderPrefsRepository.minEdgeFade,
        ReaderPrefsRepository.maxEdgeFade,
        2.0,
      ),
    ),
    reader(
      ReaderSettings.infoFontSize,
      '頁首頁尾字級',
      numberRange(
        ReaderPrefsRepository.minInfoFontSize,
        ReaderPrefsRepository.maxInfoFontSize,
        1.0,
      ),
    ),
    reader(
      ReaderSettings.pageTurnOverlap,
      '翻頁保留行數',
      numberRange(
        ReaderPrefsRepository.minPageTurnOverlap,
        ReaderPrefsRepository.maxPageTurnOverlap,
        1,
      ),
    ),
    reader(
      ReaderSettings.progressFractionDigits,
      '全書進度小數位',
      numberRange(0, ReaderPrefsRepository.maxProgressFractionDigits, 1),
    ),
    reader(
      ReaderSettings.autoPageSpeed,
      '自動翻頁速度',
      numberRange(
        ReaderPrefsRepository.minAutoPageSpeed,
        ReaderPrefsRepository.maxAutoPageSpeed,
        0.01,
      ),
    ),
    reader(
      ReaderSettings.highlightStrength,
      '朗讀高亮深淺',
      numberRange(
        ReaderHighlightStrength.min,
        ReaderHighlightStrength.max,
        0.01,
      ),
    ),
    reader(
      ReaderSettings.maxDim,
      '最暗程度',
      numberRange(ReaderBrightness.minMaxDim, ReaderBrightness.maxMaxDim, 0.05),
    ),
    // 和亮度條一樣，調了就改用手動亮度。跟隨系統時只存數字，畫面不會變。
    AssistantPreference<({double level, bool auto})>(
      ReaderSettings.brightness.key,
      '手動亮度',
      () => (
        level: ReaderSettings.brightness.read(prefs),
        auto: ReaderSettings.brightnessAuto.read(prefs),
      ),
      (value) async {
        await repository.save(ReaderSettings.brightness, value.level);
        await repository.save(ReaderSettings.brightnessAuto, value.auto);
      },
      PreferenceValues(
        level.description,
        (text) => (level: level.parse(text), auto: false),
        (value) => value.auto ? '跟隨系統' : level.show(value.level),
      ),
    ),
    reader(
      ReaderSettings.chineseConvert,
      '繁簡轉換',
      choices({'不轉換': 0, '簡轉繁': 1, '繁轉簡': 2}),
    ),
    reader(
      ReaderSettings.readerFont,
      '正文字型',
      choices({...fonts, AppFont.followApp.label: AppFont.followApp}),
    ),
    reader(
      ReaderSettings.clockFormat,
      '時間格式',
      choices({for (final v in ReaderClockFormat.values) v.label: v}),
    ),
    reader(
      ReaderSettings.comicPaperTint,
      '漫畫紙色',
      choices({for (final v in ComicPaperTint.values) v.label: v}),
    ),
    reader(
      ReaderSettings.highlightColor,
      '朗讀高亮顏色',
      choices({for (final v in ReaderHighlightColor.values) v.label: v}),
    ),
    reader(
      ReaderSettings.orientation,
      '閱讀螢幕方向',
      choices({for (final v in ReaderOrientation.values) v.label: v}),
    ),
    reader(
      ReaderSettings.pageTurnSpeed,
      '翻頁捲動速度',
      choices({for (final v in ReaderPageTurnSpeed.values) v.label: v}),
    ),
    for (final (label, setting) in [
      ('頁首', ReaderSettings.headerInfo),
      ('頁尾', ReaderSettings.footerInfo),
    ])
      for (final left in [true, false])
        AssistantPreference<ReaderInfoItem>(
          setting.key,
          '$label${left ? '左' : '右'}欄',
          () {
            final slots = setting.read(prefs);
            return left ? slots.left : slots.right;
          },
          (item) {
            final slots = setting.read(prefs);
            return repository.save(
              setting,
              left ? slots.copyWith(left: item) : slots.copyWith(right: item),
            );
          },
          info,
        ),
    for (final (i, zone) in zones.indexed)
      AssistantPreference<int>(
        ReaderSettings.clickActions.key,
        '點擊$zone',
        () => ReaderSettings.clickActions.read(prefs)[i],
        (code) => repository.save(
          ReaderSettings.clickActions,
          ReaderSettings.clickActions.read(prefs)..[i] = code,
        ),
        choices({for (final a in ReaderTapAction.values) a.label: a.code}),
      ),
    reader(ReaderSettings.bodyBold, '正文粗體', switchValues),
    reader(ReaderSettings.titleBold, '標題粗體', switchValues),
    reader(ReaderSettings.titleCenter, '標題置中', switchValues),
    reader(ReaderSettings.showIllustrations, '顯示插圖', switchValues),
    reader(ReaderSettings.showAddToShelfAlert, '提醒加入書架', switchValues),
    reader(ReaderSettings.justifyText, '左右對齊', switchValues),
    reader(ReaderSettings.hideStatusBar, '隱藏狀態列', switchValues),
    reader(ReaderSettings.hideNavigationBar, '隱藏導覽列', switchValues),
    reader(ReaderSettings.brightnessAuto, '亮度跟隨系統', switchValues),
    reader(ReaderSettings.volumeKeyPage, '音量鍵翻頁', switchValues),
    reader(ReaderSettings.volumeKeyReversed, '音量鍵反向', switchValues),
    reader(ReaderSettings.keepScreenOn, '閱讀時螢幕常亮', switchValues),
    reader(ReaderSettings.fadeRepeatedLines, '翻頁時淡化重複行', switchValues),
    reader(ReaderSettings.ttsFollow, '朗讀跟隨捲動', switchValues),
    AssistantPreference<ThemeMode>(
      PreferKey.themeMode,
      '深淺模式',
      () => app.themeMode,
      app.setThemeMode,
      choices({
        '淺色': ThemeMode.light,
        '深色': ThemeMode.dark,
        '跟隨系統': ThemeMode.system,
      }),
    ),
    AssistantPreference<String>(
      PreferKey.language,
      '介面語言',
      () => app.locale?.toString() ?? 'system',
      app.setUiLanguage,
      choices({'跟隨系統': 'system', '繁體中文': 'zh_TW', '簡體中文': 'zh_CN'}),
    ),
    AssistantPreference<AppStyle>(
      PreferKey.lightStyle,
      '淺色風格',
      () => theme.lightStyle,
      (v) => theme.setStyle(Brightness.light, v),
      styles,
    ),
    AssistantPreference<AppStyle>(
      PreferKey.darkStyle,
      '深色風格',
      () => theme.darkStyle,
      (v) => theme.setStyle(Brightness.dark, v),
      styles,
    ),
    AssistantPreference<bool>(
      PreferKey.eveningText,
      '整晚慢慢變',
      () => theme.eveningText,
      theme.setEveningText,
      switchValues,
      captureUndo: (before) {
        final night = theme.manualTextNight;
        return () async {
          theme.setEveningText(before);
          theme.restoreManualTextNight(night);
        };
      },
    ),
    for (final b in Brightness.values)
      AssistantPreference<ReaderTextStyle?>(
        b == Brightness.dark
            ? PreferKey.darkTextStyle
            : PreferKey.lightTextStyle,
        b == Brightness.dark ? '深色正文風格' : '淺色正文風格',
        () => b == Brightness.dark ? theme.darkTextStyle : theme.lightTextStyle,
        (v) => theme.setTextStyle(b, v),
        choices({
          '跟隨介面': null,
          for (final v in ReaderTextStyle.choicesFor(b)) v.label: v,
        }),
        captureUndo: b != Brightness.dark
            ? null
            : (before) {
                final night = theme.manualTextNight;
                return () async {
                  theme.setTextStyle(b, before);
                  theme.restoreManualTextNight(night);
                };
              },
      ),
    AssistantPreference<AppFont>(
      PreferKey.uiFont,
      '介面字型',
      () => theme.uiFont,
      theme.setUiFont,
      choices(fonts),
    ),
    AssistantPreference<AppContrast>(
      PreferKey.layerContrast,
      '對比',
      () => theme.contrast,
      theme.setContrast,
      choices({for (final v in AppContrast.values) v.label: v}),
    ),
    AssistantPreference<AppAccent>(
      PreferKey.appAccent,
      '強調色',
      () => theme.accent,
      theme.setAccent,
      choices({for (final v in AppAccent.values) v.label: v}),
    ),
    AssistantPreference<GlassStrength>(
      PreferKey.glassStrength,
      '玻璃強度',
      () => theme.glassStrength,
      theme.setGlassStrength,
      choices({for (final v in GlassStrength.values) v.label: v}),
    ),
    AssistantPreference<AppPageTransition>(
      PreferKey.pageTransition,
      '換頁動畫',
      () => theme.pageTransition,
      theme.setPageTransition,
      choices({for (final v in AppPageTransition.values) v.label: v}),
    ),
    AssistantPreference<TabBarLook>(
      PreferKey.tabBarLook,
      '分頁列',
      () => theme.tabBarLook,
      theme.setTabBarLook,
      choices({for (final v in TabBarLook.values) v.label: v}),
    ),
    AssistantPreference<bool>(
      PreferKey.pureBlack,
      '深色用純黑',
      () => theme.pureBlack,
      theme.setPureBlack,
      switchValues,
    ),
    AssistantPreference<bool>(
      PreferKey.autoRefresh,
      '啟動時檢查書架更新',
      () => app.autoRefresh,
      app.setAutoRefresh,
      switchValues,
    ),
    AssistantPreference<bool>(
      PreferKey.replaceEnableDefault,
      '預設啟用替換規則',
      () => app.replaceEnableDefault,
      app.setReplaceEnableDefault,
      switchValues,
    ),
    AssistantPreference<bool>(
      PreferKey.hideUnreadChapterTitles,
      '隱藏未讀章名',
      () => app.hideUnreadChapterTitles,
      app.setHideUnreadChapterTitles,
      switchValues,
    ),
    AssistantPreference<bool>(
      PreferKey.shelfMergedList,
      '列表併成一面',
      () => ShelfLook.mergedList.value,
      shelf.setMergedList,
      switchValues,
    ),
    AssistantPreference<bool>(
      'bookshelf_is_grid',
      '書架顯示',
      () => shelf.isGridView,
      shelf.setGridView,
      choices({'網格': true, '列表': false}),
    ),
    AssistantPreference<bool>(
      'bookshelf_unified_covers',
      '統一封面',
      () => shelf.unifiedCovers,
      shelf.setUnifiedCovers,
      switchValues,
    ),
    AssistantPreference<BookshelfSortMode>(
      PreferKey.bookshelfSort,
      '書架排序',
      () => shelf.sortMode,
      shelf.setSortMode,
      choices({for (final v in BookshelfSortMode.values) v.label: v}),
    ),
    AssistantPreference<double>(
      PreferKey.readerTtsPitch,
      '朗讀音調',
      () => TTSService().pitch,
      (v) => TTSService().setPitch(v),
      numberRange(
        TTSService.minPitch,
        TTSService.maxPitch,
        TTSService.pitchStep,
      ),
    ),
    AssistantPreference<double>(
      PreferKey.readerTtsSpeedMultiplier,
      '朗讀語速',
      () => TTSService().rate,
      (v) => TTSService().setRate(v),
      numberRange(TTSService.minRate, TTSService.maxRate, TTSService.rateStep),
    ),
    AssistantPreference<double>(
      PreferKey.audiobookSpeed,
      '有聲書倍速',
      () =>
          prefs.getDouble(PreferKey.audiobookSpeed) ??
          AudiobookPlayer.defaultSpeed,
      (v) => AudiobookPlayer.instance.setSpeed(v),
      numberRange(AudiobookPlayer.minSpeed, AudiobookPlayer.maxSpeed, 0.1),
    ),
    AssistantPreference<int>(
      AiRepairSettings.concurrencyKey,
      '同時修復網站數',
      ai.concurrency,
      ai.saveConcurrency,
      choices({for (final n in aiConcurrencyChoices) '$n': n}),
    ),
    AssistantPreference<AiFindDepth>(
      aiFindDepthKey,
      '找書深度',
      () => AiFindDepth.fromName(prefs.getString(aiFindDepthKey)),
      (v) => prefs.setString(aiFindDepthKey, v.name),
      choices({for (final v in AiFindDepth.values) v.label: v}),
    ),
    AssistantPreference<int>(
      aiFindCountKey,
      '找書本數',
      () => prefs.getInt(aiFindCountKey) ?? aiFindDefaultCount,
      (v) => prefs.setInt(aiFindCountKey, v),
      numberRange(1, aiFindMaxCount, 1),
    ),
    AssistantPreference<bool>(
      'update.beta_channel',
      '接收測試版更新',
      updates.betaChannel,
      updates.setBetaChannel,
      switchValues,
    ),
    AssistantPreference<bool>(
      'update.auto_check',
      '自動檢查更新',
      updates.autoCheck,
      updates.setAutoCheck,
      switchValues,
    ),
    AssistantPreference<bool>(
      'update.auto_download_unmetered',
      '無計量網路自動下載更新',
      updates.autoDownload,
      updates.setAutoDownload,
      switchValues,
    ),
  ];
}

/// 不可呼叫項目只記原因，不建立讀寫入口。
const assistantUnavailablePreferences = {
  AiRepairSettings.serviceKey: '包含金鑰與服務目的地',
  PreferKey.appCoverOnLeave: '保護隱私，須本人設定',
  PreferKey.appLockMode: '解鎖方式須本人設定',
  PreferKey.readerPaddingHorizontal: '舊版留白，由每行字數取代',
  PreferKey.sharedStyle: '舊版風格，已拆成深淺兩項',
  PreferKey.exploreGroupOrderPrefix: '發現分類依當前書源排列',
  PreferKey.ttsEngine: '需從本機引擎選取',
  PreferKey.ttsVoice: '需從本機聲音選取',
  PreferKey.ttsSource: '舊版語音來源',
  PreferKey.ttsSpeechRate: '舊版語速',
  PreferKey.readerTtsRate: '舊版語速',
  PreferKey.readerTtsLanguage: '舊版語言',
  PreferKey.speechPitch: '舊版音調',
  PreferKey.ttsTimer: '定時依當前播放狀態設定',
  PreferKey.ttsTimerCustomMinutes: '定時依當前播放狀態設定',
  PreferKey.audiobookListener: '收聽識別碼',
  PreferKey.threadCount: '搜尋內部參數',
  PreferKey.webViewUserAgent: '系統瀏覽器資料',
  PreferKey.webViewUserAgentSites: '系統瀏覽器資料',
  PreferKey.autoReadSpeed: '舊版自動翻頁速度',
  PreferKey.orphanedBooksSwitched: '換源完成標記',
  PreferKey.scrollBoost: '捲動加速在這台比較的結果',
  PreferKey.downloadsPausedAll: '下載佇列的執行狀態',
  PreferKey.checkSource: '書源校驗須在原頁選取範圍',
  PreferKey.checkSourceKeyword: '書源校驗的搜尋內容',
  PreferKey.checkSourceTimeout: '書源校驗須在原頁設定',
  PreferKey.checkSourceSearch: '書源校驗須在原頁設定',
  PreferKey.checkSourceDiscovery: '書源校驗須在原頁設定',
  PreferKey.checkSourceInfo: '書源校驗須在原頁設定',
  PreferKey.checkSourceCategory: '書源校驗須在原頁設定',
  PreferKey.checkSourceContent: '書源校驗須在原頁設定',
  AiFindAvoid.key: '含自由輸入內容，留在找書頁管理',
  aiFindDescriptionKey: '尚未送出的草稿',
  PreferKey.manualTextNight: '手動選色當晚的暫停記號，隨配色自動管理',
  'bookshelf_show_last_update': '舊版書架顯示',
  'precision_search': '搜尋頁的篩選',
  'search_blocked_words': '含讀者自行輸入的篩選詞',
};
