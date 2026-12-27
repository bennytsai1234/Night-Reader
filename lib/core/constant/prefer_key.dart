/// PreferKey - 全域配置項 Key 定義 (原 Android constant/PreferKey.kt)
class PreferKey {
  PreferKey._();

  static const String language = 'language';
  static const String fontScale = 'fontScale';
  static const String themeMode = 'themeMode';

  /// 淺色、深色各用的外觀風格（[AppStyle.name]）。
  static const String lightStyle = 'app_style_light';
  static const String darkStyle = 'app_style_dark';

  /// 正文（閱讀紙與字）淺色、深色另選的風格（[AppStyle.name]）；沒存時跟
  /// [lightStyle]、[darkStyle]。
  static const String lightTextStyle = 'reader_text_style_light';
  static const String darkTextStyle = 'reader_text_style_dark';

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
  static const String userAgent = 'userAgent';
  static const String showUnread = 'showUnread';
  static const String bookGroupStyle = 'bookGroupStyle';
  static const String useDefaultCover = 'useDefaultCover';
  static const String loadCoverOnlyWifi = 'loadCoverOnlyWifi';
  static const String coverShowName = 'coverShowName';
  static const String coverShowAuthor = 'coverShowAuthor';
  static const String coverShowNameN = 'coverShowNameN';
  static const String coverShowAuthorN = 'coverShowAuthorN';
  static const String hideStatusBar = 'hideStatusBar';

  static const String clickActionTL = 'clickActionTopLeft';
  static const String clickActionTC = 'clickActionTopCenter';
  static const String clickActionTR = 'clickActionTopRight';
  static const String clickActionML = 'clickActionMiddleLeft';
  static const String clickActionMC = 'clickActionMiddleCenter';
  static const String clickActionMR = 'clickActionMiddleRight';
  static const String clickActionBL = 'clickActionBottomLeft';
  static const String clickActionBC = 'clickActionBottomCenter';
  static const String clickActionBR = 'clickActionBottomRight';

  static const String precisionSearch = 'precisionSearch';
  static const String readAloudByPage = 'readAloudByPage';
  static const String ttsEngine = 'appTtsEngine';
  static const String ttsVoice = 'appTtsVoice';
  static const String ttsSource = 'readerTtsSource';
  static const String ttsFollowSys = 'ttsFollowSys';
  static const String ttsSpeechRate = 'ttsSpeechRate';
  static const String prevKeys = 'prevKeyCodes';
  static const String nextKeys = 'nextKeyCodes';
  static const String enableReview = 'enableReview';
  static const String bookshelfSort = 'bookshelfSort';
  static const String shelfCategoryFilter = 'bookshelf_category_filter';
  static const String shelfTagFilter = 'bookshelf_tag_filter';

  static const String bookExportFileName = 'bookExportFileName';
  static const String bookImportFileName = 'bookImportFileName';
  static const String episodeExportFileName = 'episodeExportFileName';
  static const String recordLog = 'recordLog';

  /// 上次讀到的手機內建瀏覽器標識（`WebViewUserAgent`）：開 App 時先用它，
  /// 不必為了讀標識載入瀏覽器元件。
  static const String webViewUserAgent = 'webViewUserAgent';
  static const String processText = 'process_text';
  static const String cleanCache = 'cleanCache';
  static const String saveTabPosition = 'saveTabPosition';
  static const String fontFolder = 'fontFolder';
  static const String backupPath = 'backupUri';
  static const String restoreIgnore = 'restoreIgnore';

  /// 一次搜尋同時送幾個書源（[SearchModel.threadCount]），沒有設定頁。
  static const String threadCount = 'thread_count';
  static const String keepLight = 'keep_light';

  static const String enableCustomExport = 'enableCustomExport';
  static const String exportNoChapterName = 'exportNoChapterName';
  static const String exportType = 'exportType';
  static const String exportPictureFile = 'exportPictureFile';

  static const String changeSourceCheckAuthor = 'changeSourceCheckAuthor';
  static const String changeSourceLoadToc = 'changeSourceLoadToc';
  static const String changeSourceLoadInfo = 'changeSourceLoadInfo';
  static const String changeSourceLoadWordCount = 'changeSourceLoadWordCount';

  static const String chineseConverterType = 'chineseConverterType';
  static const String shareLayout = 'shareLayout';
  static const String comicStyleSelect = 'comicStyleSelect';
  static const String readStyleSelect = 'readStyleSelect';
  static const String systemTypefaces = 'system_typefaces';
  static const String autoReadSpeed = 'autoReadSpeed';
  static const String barElevation = 'barElevation';
  static const String transparentStatusBar = 'transparentStatusBar';
  static const String immNavigationBar = 'immNavigationBar';
  static const String defaultCover = 'defaultCover';
  static const String defaultCoverDark = 'defaultCoverDark';
  static const String replaceEnableDefault = 'replaceEnableDefault';
  static const String autoClearExpired = 'autoClearExpired';
  static const String importKeepName = 'importKeepName';
  static const String importKeepGroup = 'importKeepGroup';
  static const String cronet = 'Cronet';
  static const String antiAlias = 'antiAlias';
  static const String bitmapCacheSize = 'bitmapCacheSize';
  static const String imageRetainNum = 'imageRetainNum';
  static const String preDownloadNum = 'preDownloadNum';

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
  static const String mangaPreDownloadNum = 'mangaPreDownloadNum';
  static const String mangaAutoPageSpeed = 'mangaAutoPageSpeed';
  static const String mangaFooterConfig = 'mangaFooterConfig';
  static const String disableClickScroll = 'disableClickScroll';
  static const String enableMangaHorizontalScroll =
      'enableMangaHorizontalScroll';
  static const String hideMangaTitle = 'hideMangaTitle';
  static const String mangaColorFilter = 'mangaColorFilter';
  static const String enableMangaEInk = 'enableMangaEInk';
  static const String mangaEInkThreshold = 'mangaEInkThreshold';
  static const String disableHorizontalPageSnap = 'disableHorizontalPageSnap';
  static const String enableMangaGray = 'enableMangaGray';
  static const String autoRefresh = 'auto_refresh';
  static const String defaultToRead = 'defaultToRead';
  static const String exportCharset = 'exportCharset';
  static const String exportUseReplace = 'exportUseReplace';
  static const String doublePageHorizontal = 'doubleHorizontalPage';
  static const String readUrlOpenInBrowser = 'readUrlInBrowser';
  static const String defaultBookTreeUri = 'defaultBookTreeUri';
  static const String checkSource = 'checkSource';
  static const String checkSourceKeyword = 'checkSourceKeyword';
  static const String checkSourceTimeout = 'checkSourceTimeout';
  static const String checkSourceSearch = 'checkSourceSearch';
  static const String checkSourceDiscovery = 'checkSourceDiscovery';
  static const String checkSourceInfo = 'checkSourceInfo';
  static const String checkSourceCategory = 'checkSourceCategory';
  static const String checkSourceContent = 'checkSourceContent';
  static const String uploadRule = 'uploadRule';
  static const String tocUiUseReplace = 'tocUiUseReplace';
  static const String tocCountWords = 'tocCountWords';
  static const String localBookImportSort = 'localBookImportSort';

  static const String pageTouchSlop = 'pageTouchSlop';
  static const String showAddToShelfAlert = 'showAddToShelfAlert';
  static const String ignoreAudioFocus = 'ignoreAudioFocus';
  static const String parallelExportBook = 'parallelExportBook';
  static const String progressBarBehavior = 'progressBarBehavior';
  static const String sourceEditMaxLine = 'sourceEditMaxLine';
  static const String ttsTimer = 'ttsTimer';
  static const String ttsTimerCustomMinutes = 'ttsTimerCustomMinutes';
  static const String showLastUpdateTime = 'showLastUpdateTime';
  static const String showWaitUpCount = 'showWaitUpCount';
  static const String clearWebViewData = 'clearWebViewData';
  static const String shrinkDatabase = 'shrinkDatabase';
  static const String batchChangeSourceDelay = 'batchChangeSourceDelay';
  static const String openBookInfoByClickTitle = 'openBookInfoByClickTitle';
  static const String defaultHomePage = 'defaultHomePage';
  static const String showBookshelfFastScroller = 'showBookshelfFastScroller';
  static const String importKeepEnable = 'importKeepEnable';
  static const String recordHeapDump = 'recordHeapDump';
  static const String updateToVariant = 'updateToVariant';
  static const String streamReadAloudAudio = 'streamReadAloudAudio';
  static const String pauseReadAloudWhilePhoneCalls =
      'pauseReadAloudWhilePhoneCalls';
  static const String readAloudByMediaButton = 'readAloudByMediaButton';
  static const String showMangaUi = 'showMangaUi';
  static const String disableMangaScale = 'disableMangaScale';
  static const String disableMangaPageAnim = 'disableMangaPageAnim';

  static const String contentSelectSpeakMod = 'contentReadAloudMod';

  // Reader settings
  static const String readerFontSize = 'reader_font_size';
  static const String readerTitleFontSize = 'reader_title_font_size';
  static const String readerLineHeight = 'reader_line_height';
  static const String readerParagraphSpacing = 'reader_paragraph_spacing';
  static const String readerChapterSpacing = 'reader_chapter_spacing';
  static const String readerLetterSpacing = 'reader_letter_spacing';
  static const String readerTextIndent = 'reader_text_indent';
  static const String readerPageTurnMode = 'reader_page_turn_mode';

  /// 閱讀模式：`vertical`（上下滾動）或 `horizontal`（左右翻頁）。
  /// 舊的 [readerPageTurnMode] 已廢棄，不重用。
  static const String readerReadingMode = 'reader_reading_mode';
  static const String readerAutoPageSpeed = 'reader_auto_page_speed';
  static const String readerChineseConvert = 'reader_chinese_convert_v2';

  /// 「顯示插圖」（ADR 0050），預設關。
  static const String readerShowIllustrations = 'reader_show_illustrations';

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

  /// 舊捲動翻頁時上一屏留在畫面上的行數（拍不到快照時退回才用）。
  static const String readerPageTurnOverlap = 'reader_page_turn_overlap';

  /// 翻頁動畫的快慢（`ReaderPageTurnSpeed.name`）。
  static const String readerPageTurnSpeed = 'reader_page_turn_speed';

  /// 翻頁效果（`ReaderPageTurnEffect.name`）。
  static const String readerPageTurnEffect = 'reader_page_turn_effect';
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

  // Explore settings
  static const String exploreLastSource = 'explore_last_source';
  static const String exploreLastGroup = 'explore_last_group';
  static const String exploreLastKind = 'explore_last_kind';

  // 兼容性舊鍵名
  static const String appCrash = 'app_crash';
  static const String lastVersionCode = 'last_version_code';

  // 備份與同步
  static const String lastBackup = 'last_backup';

  // 音訊與朗讀
  static const String speechPitch = 'speech_pitch';
  static const String ignoreAudioFocusAloud = 'ignore_audio_focus_aloud';
  static const String systemMediaControlCompat = 'system_media_control_compat';
  static const String mediaButtonPerNext = 'media_button_per_next';
  static const String mediaButtonOnExit = 'media_button_on_exit';

  // 介面與其他
  static const String privacyAgreed = 'privacy_agreed';
  static const String bookStorageDir = 'book_storage_dir';

  // 封面進階
  static const String coverSearchPriority = 'cover_search_priority';
  static const String coverTimeout = 'cover_timeout';
  static const String globalCoverRule = 'global_cover_rule';
}
