/// PreferKey - 全域配置項 Key 定義 (原 Android constant/PreferKey.kt)
class PreferKey {
  PreferKey._();

  static const String language = 'language';
  static const String themeMode = 'themeMode';

  /// 淺色、深色各用的外觀風格（[AppStyle.name]）。
  static const String lightStyle = 'app_style_light';
  static const String darkStyle = 'app_style_dark';

  /// 正文（閱讀紙與字）淺色、深色另選的風格（[AppStyle.name]）；沒存時跟
  /// [lightStyle]、[darkStyle]。
  static const String lightTextStyle = 'reader_text_style_light';
  static const String darkTextStyle = 'reader_text_style_dark';

  /// 整晚慢慢變。手動選色的那一晚只在本機判斷，不跟著開關同步。
  static const String eveningText = 'reader_evening_text';
  static const String manualTextNight = 'reader_manual_text_night';

  /// 淺深共用一個風格時存的鍵；讀到就搬到 [lightStyle]、[darkStyle] 後刪掉。
  static const String sharedStyle = 'app_style';

  /// 層次對比（[AppContrast.name]）。
  static const String layerContrast = 'app_layer_contrast';

  /// 深色用純黑（bool，預設開）。
  static const String pureBlack = 'app_pure_black';

  /// 強調色（[AppAccent.name]）。
  static const String appAccent = 'app_accent';

  /// 玻璃材質強度（[GlassStrength.name]）。
  static const String glassStrength = 'theme_glass_strength_v1';

  /// 換頁動畫（[AppPageTransition.name]）。
  static const String pageTransition = 'page_transition';

  /// 主頁分頁列與搜尋鈕的樣子（[TabBarLook.name]）。
  static const String tabBarLook = 'tab_bar_look';

  /// 書架列表併成一面（`ShelfLook.mergedList`）。名稱是試用時取的，沿用下來，
  /// 開著的手機升級後照樣開著。
  static const String shelfMergedList = 'trial_shelf_merged_list';

  /// 發現頁小說、漫畫與有聲分組順序鍵名的前綴；偏好會進完整備份，不加入
  /// 跨裝置設定同步。
  static const String exploreGroupOrderPrefix = 'explore_group_order_';

  static const String ttsEngine = 'appTtsEngine';
  static const String ttsVoice = 'appTtsVoice';
  static const String ttsSource = 'readerTtsSource';
  static const String ttsSpeechRate = 'ttsSpeechRate';
  static const String bookshelfSort = 'bookshelfSort';

  /// 上次讀到的手機內建瀏覽器標識（`WebViewUserAgent`）：開 App 時先用它，
  /// 不必為了讀標識載入瀏覽器元件。
  static const String webViewUserAgent = 'webViewUserAgent';

  /// 要一直送手機內建瀏覽器標識的網站（`WebViewUserAgent.usedFor`）。
  static const String webViewUserAgentSites = 'webViewUserAgentSites';

  static const String hiddenBooks = 'hidden_books';

  /// 一次搜尋同時送幾個書源（[SearchModel.threadCount]），沒有設定頁。
  static const String threadCount = 'thread_count';

  static const String autoReadSpeed = 'autoReadSpeed';
  static const String hideUnreadChapterTitles = 'hideUnreadChapterTitles';
  static const String replaceEnableDefault = 'replaceEnableDefault';

  /// 背景下載佇列按了「暫停全部」（bool）：重開 App 也照樣停著，按「繼續
  /// 全部」才接著下載。
  static const String downloadsPausedAll = 'downloads_paused_all';

  /// 「離開時」蓋住畫面那格（bool，ADR 0083）。這台手機自己的：不同步、不進備份。
  static const String appCoverOnLeave = 'app_cover_on_leave';

  /// 「離開時」解鎖那格（`AppLockMode.name`，ADR 0083）。這台手機自己的：不同步、
  /// 不進備份；另一台不一定有指紋。
  static const String appLockMode = 'app_lock_mode';

  /// 這台已經替書源不在了的書架網路書找過一次替代書源（bool，ADR 0069）：
  /// 自動換源之前就沒有書源的書，更新後只找一次。只屬於這台，不進備份。
  static const String orphanedBooksSwitched = 'orphaned_books_switched';
  static const String autoRefresh = 'auto_refresh';
  static const String checkSource = 'checkSource';
  static const String checkSourceKeyword = 'checkSourceKeyword';
  static const String checkSourceTimeout = 'checkSourceTimeout';
  static const String checkSourceSearch = 'checkSourceSearch';
  static const String checkSourceDiscovery = 'checkSourceDiscovery';
  static const String checkSourceInfo = 'checkSourceInfo';
  static const String checkSourceCategory = 'checkSourceCategory';
  static const String checkSourceContent = 'checkSourceContent';

  static const String showAddToShelfAlert = 'showAddToShelfAlert';
  static const String ttsTimer = 'ttsTimer';
  static const String ttsTimerCustomMinutes = 'ttsTimerCustomMinutes';

  /// 有聲書的倍速（double），全部書共用。
  static const String audiobookSpeed = 'audiobook_speed';

  /// 這台手機聽有聲書的代號：書裡存的「上次聽到的時間」帶著它，還原別台的
  /// 備份時認得出不是在這台聽的。只屬於這台，不同步、不進備份。
  static const String audiobookListener = 'audiobook_listener';

  // 閱讀偏好
  static const String readerFontSize = 'reader_font_size';
  static const String readerTitleFontSize = 'reader_title_font_size';
  static const String readerLineHeight = 'reader_line_height';
  static const String readerParagraphSpacing = 'reader_paragraph_spacing';
  static const String readerChapterSpacing = 'reader_chapter_spacing';
  static const String readerLetterSpacing = 'reader_letter_spacing';
  static const String readerTextIndent = 'reader_text_indent';
  static const String readerAutoPageSpeed = 'reader_auto_page_speed';
  static const String readerChineseConvert = 'reader_chinese_convert_v2';

  /// 「顯示插圖」（ADR 0050），預設關。
  static const String readerShowIllustrations = 'reader_show_illustrations';

  static const String readerMineWords = 'reader_mine_words';

  /// 舊版語速（flutter_tts 刻度，0.5 = 正常）；僅作遷移來源。
  static const String readerTtsRate = 'reader_tts_rate';

  /// 語速倍率（1.0 = 正常速度）。
  static const String readerTtsSpeedMultiplier = 'reader_tts_speed_multiplier';
  static const String readerTtsPitch = 'reader_tts_pitch';
  static const String readerTtsLanguage = 'reader_tts_language';

  /// 朗讀高亮與選字反白的顏色（[ReaderHighlightColor.name]）。
  static const String readerHighlightColor = 'reader_highlight_color';

  /// 朗讀高亮的深淺（不透明度）。
  static const String readerHighlightStrength = 'reader_highlight_strength';

  /// 漫畫閱讀器深色時的紙色（`ComicPaperTint.name`）。
  static const String comicPaperTint = 'comic_paper_tint';
  static const String readerClickActions = 'reader_click_actions';
  static const String readerPaddingHorizontal = 'reader_padding_horizontal';
  static const String readerLineChars = 'reader_line_chars';
  static const String readerPaddingTop = 'reader_padding_top';
  static const String readerPaddingBottom = 'reader_padding_bottom';
  static const String readerFooterOffset = 'reader_footer_offset';
  static const String readerHideStatusBar = 'reader_hide_status_bar';
  static const String readerJustifyText = 'reader_justify_text';
  static const String readerHeaderInfo = 'reader_header_info';
  static const String readerFooterInfo = 'reader_footer_info';

  /// 頁首頁尾資訊的字級。
  static const String readerInfoFontSize = 'reader_info_font_size';

  /// 正文加粗；章節標題加粗、置中。
  static const String readerBodyBold = 'reader_body_bold';
  static const String readerTitleBold = 'reader_title_bold';
  static const String readerTitleCenter = 'reader_title_center';

  /// 正文字型與 App 介面字型（[AppFont.id]，ADR 0045）。
  static const String readerFont = 'reader_font';
  static const String uiFont = 'ui_font';

  /// 閱讀器亮度跟隨系統；關閉時用 [readerBrightness]。
  static const String readerBrightnessAuto = 'reader_brightness_auto';

  /// 閱讀器亮度條的位置（0–1，見 `ReaderBrightness`）。
  static const String readerBrightness = 'reader_brightness';
  static const String readerVolumeKeyPage = 'reader_volume_key_page';

  /// 音量鍵翻頁方向對調：音量上是下一頁。
  static const String readerVolumeKeyReversed = 'reader_volume_key_reversed';
  static const String readerKeepScreenOn = 'reader_keep_screen_on';

  /// 閱讀器的螢幕方向（`ReaderOrientation.name`）。
  static const String readerOrientation = 'reader_orientation';

  /// 隱藏狀態列時一起隱藏系統導覽列。
  static const String readerHideNavigationBar = 'reader_hide_navigation_bar';

  /// 章節標題與正文之間的空白（行）。
  static const String readerTitleSpacing = 'reader_title_spacing';

  /// 翻頁時上一屏留在畫面上的行數。
  static const String readerPageTurnOverlap = 'reader_page_turn_overlap';

  static const String readerFadeRepeatedLines = 'reader_fade_repeated_lines';

  /// 翻頁捲動的快慢（`ReaderPageTurnSpeed.name`）。
  static const String readerPageTurnSpeed = 'reader_page_turn_speed';
  static const String readerUse24HourClock = 'reader_use_24_hour_clock';

  /// 全書進度顯示到小數第幾位。
  static const String readerProgressFractionDigits =
      'reader_progress_fraction_digits';

  /// 亮度條拉到底時疊上的黑色不透明度。
  static const String readerMaxDim = 'reader_max_dim';

  /// 正文上下緣漸隱的最大高度（px）。
  static const String readerEdgeFade = 'reader_edge_fade';

  /// 朗讀時畫面跟著念到的句子捲動。
  static const String readerTtsFollow = 'reader_tts_follow';

  static const String speechPitch = 'speech_pitch';

  /// 捲動時請系統維持處理器速度，在這台手機上比出來有沒有用（`ScrollBoost`）。
  static const String scrollBoost = 'scroll_boost';
}
