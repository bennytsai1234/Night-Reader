import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/local_book/local_book_formats.dart';
import 'package:night_reader/core/local_book/local_book_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/storage/book_toc_reverser.dart';
import 'package:night_reader/features/book_detail/book_detail_page.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_departure.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_panel.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_sheet.dart';
import 'package:night_reader/features/reader/features/replace_rule/reader_replace_rule_page.dart';
import 'package:night_reader/features/reader/features/tts/reader_tts_sheet.dart';
import 'package:night_reader/features/reader/screen/reader_chapter_info.dart';
import 'package:night_reader/features/reader/screen/reader_change_source.dart';
import 'package:night_reader/features/reader/screen/reader_controller_host.dart';
import 'package:night_reader/features/reader/screen/reader_source_remedy.dart';
import 'package:night_reader/features/reader/session/reader_open_target.dart';
import 'package:night_reader/features/reader/use_cases/reader_page_coordinator.dart';
import 'package:night_reader/features/settings/reading_settings_page.dart';
import 'package:night_reader/features/settings/settings_page.dart';
import 'package:night_reader/features/settings/sync_status_text.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/navigation/book_open_route.dart';
import 'package:night_reader/shared/navigation/transition_settled.dart';
import 'package:night_reader/shared/widgets/popups/app_dialogs.dart';
import 'package:night_reader/core/storage/moved_chapters.dart';

/// 從閱讀選單開出去的東西：「進階」面板、推一整頁設定、替換規則管理頁、
/// 書籍詳情，與從選單開的面板（進階、排版、朗讀、替換規則）。推頁前等選單滑出
/// 畫面、確認閱讀器仍在最上面；推上去的頁關掉後等返回動畫播完，才重讀設定、
/// 把選單滑回來（ADR 0018）。
final class ReaderMenuPages {
  ReaderMenuPages({
    required this._context,
    required this._mounted,
    required this._book,
    required this._initialChapters,
    required this._host,
    required this._info,
    required this._coordinator,
    required this._remedy,
    required this._changeSource,
    required this._openBookMap,
    required this._showNotice,
    required this._retire,
    required this._resume,
  });

  final BuildContext Function() _context;
  final bool Function() _mounted;
  final Book _book;
  final List<BookChapter> _initialChapters;
  final ReaderControllerHost _host;
  final ReaderChapterInfo _info;
  final ReaderPageCoordinator _coordinator;
  final ReaderSourceRemedy _remedy;
  final ReaderChangeSource _changeSource;

  /// 打開讀過的地圖；正文還沒排好、開不了時傳回 false。
  final bool Function() _openBookMap;
  final void Function(String message) _showNotice;

  /// 換目錄（改編碼）前讓舊閱讀器停止寫進度與正文，失敗時恢復。
  final VoidCallback _retire;
  final VoidCallback _resume;

  /// 從選單推一整頁時，等選單滑出畫面（見 [_pushOverMenu]）。
  late final ReaderMenuDeparture _menuDeparture = ReaderMenuDeparture(
    _host.menu,
  );

  /// 「進階」正在查登入用的書源：第一次要讀資料庫，這段按鈕還點得到，連點
  /// 兩下會疊兩個面板。面板推上去之後點擊就落在面板上。
  bool _lookingUpAdvanced = false;

  Future<void> showAdvanced() async {
    if (_lookingUpAdvanced) return;
    final isLocal = _book.isLocal;
    _lookingUpAdvanced = true;
    final BookSource? loginSource;
    try {
      loginSource = await _remedy.loginSource();
    } finally {
      _lookingUpAdvanced = false;
    }
    if (!_mounted()) return;
    final menu = _host.menu;
    final fromMenu = menu.controlsVisible.value;
    // 面板開著時選單收起來，自動捲動照樣停著，做完選的事才接著捲。
    _host.holdAutoPageWhileAway();
    final action = await openReaderMenuPanel(
      _context(),
      open: () => ReaderMenuSheet.showActions<_ReaderAdvancedAction>(
        _context(),
        settings: _host.settings,
        title: '進階',
        // 本地書與沒有登入的書源用不到的項目灰著留在原位（ADR 0059）。
        groups: [
          // 內容來源。
          [
            AppSheetAction(
              label: '換源',
              icon: Icons.swap_horiz_rounded,
              value: _ReaderAdvancedAction.changeSource,
              enabled: !isLocal,
            ),
            AppSheetAction(
              label: '單章借源',
              icon: Icons.content_paste_go_rounded,
              value: _ReaderAdvancedAction.borrowChapter,
              enabled: !isLocal,
            ),
            AppSheetAction(
              label: '重新取得本章',
              icon: Icons.refresh_rounded,
              value: _ReaderAdvancedAction.refetchChapter,
              enabled: !isLocal,
            ),
            AppSheetAction(
              label: '登入',
              icon: Icons.login_rounded,
              value: _ReaderAdvancedAction.login,
              enabled: loginSource != null,
            ),
          ],
          // 這本書的內文。
          [
            AppSheetAction(
              label: '重新分段',
              icon: Icons.wrap_text_rounded,
              value: _ReaderAdvancedAction.reSegment,
              selected: _host.book.getReSegment(),
              exclusive: false,
            ),
            // 本地書的目錄照檔案的順序，灰掉。
            AppSheetAction(
              label: '反轉目錄',
              icon: Icons.swap_vert_rounded,
              value: _ReaderAdvancedAction.reverseToc,
              enabled: !isLocal,
              selected: _host.book.getReverseToc(),
              exclusive: false,
            ),
            // 只有本地 TXT 有編碼可改；EPUB 與網路書灰掉。
            AppSheetAction(
              label: '設定編碼',
              icon: Icons.text_fields_rounded,
              value: _ReaderAdvancedAction.charset,
              enabled: _isLocalTxt,
            ),
          ],
          // 前往別的頁。
          const [
            AppSheetAction(
              label: '讀過的地圖',
              icon: Icons.grid_view_rounded,
              value: _ReaderAdvancedAction.bookMap,
            ),
            AppSheetAction(
              label: '書籍詳情',
              icon: Icons.info_outline_rounded,
              value: _ReaderAdvancedAction.bookDetail,
            ),
            AppSheetAction(
              label: '閱讀偏好',
              icon: Icons.tune_rounded,
              value: _ReaderAdvancedAction.readingPreferences,
            ),
            AppSheetAction(
              label: '全域系統設定',
              icon: Icons.settings_suggest_rounded,
              value: _ReaderAdvancedAction.globalSettings,
            ),
          ],
        ],
      ),
      hideMenu: menu.dismissControls,
      // 從書架直接打開「進階」時選單沒開過，關掉就回到正文。
      showMenu: fromMenu ? menu.showControls : _host.releaseAutoPage,
    );
    if (!_mounted() || action == null) return;
    // 要推一整頁的由推頁那一段接手（[_departMenu]）。
    if (!action.opensPage) _host.releaseAutoPage();
    switch (action) {
      case _ReaderAdvancedAction.readingPreferences:
        await openReadingPreferences();
      case _ReaderAdvancedAction.changeSource:
        await _changeSource.show();
      case _ReaderAdvancedAction.borrowChapter:
        await _remedy.borrowCurrentChapter();
      case _ReaderAdvancedAction.refetchChapter:
        await _remedy.refetchCurrentChapter();
      case _ReaderAdvancedAction.reSegment:
        await _toggleReSegment();
      case _ReaderAdvancedAction.reverseToc:
        await _toggleReverseToc();
      case _ReaderAdvancedAction.charset:
        await _changeCharset();
      case _ReaderAdvancedAction.login:
        if (loginSource != null) {
          await _remedy.login(loginSource, ticket: _departMenu());
        }
      case _ReaderAdvancedAction.bookMap:
        final ticket = _departMenu();
        final gone = await ticket.menusGone;
        if (!_mounted()) return;
        if (!gone || !ticket.canDepart || !_openBookMap()) {
          _host.releaseAutoPage();
        }
      case _ReaderAdvancedAction.bookDetail:
        await showBookDetail();
      case _ReaderAdvancedAction.globalSettings:
        final pushed = await _pushOverMenu(
          _departMenu(),
          MaterialPageRoute<void>(builder: (_) => const SettingsPage()),
        );
        if (!_mounted() || pushed == null) return;
        final restored = await _host.inUse?.replacement(
          _host.dependencies.bookDao,
        );
        if (!_mounted()) return;
        if (restored != null) {
          await TransitionSettled.uncovered(_context());
          if (!_mounted() || pageRouteOf(_context())?.isCurrent != true) {
            return;
          }
          _retire();
          _reopen(restored, ReaderOpenTarget.resume(restored));
          return;
        }
        // 「閱讀偏好」頁以自己的 controller 寫入同一組偏好設定；
        // 回到閱讀器時重新載入，正文才會反映在那裡做的調整。等返回動畫
        // 播完才載入：設定變了會重排正文，不和返回動畫疊在一起（ADR 0018）。
        restoreMenuWhenUncovered(
          beforeMenu: () => unawaited(_host.settings.loadSettings()),
        );
    }
  }

  bool get _isLocalTxt =>
      _book.isLocal && localBookExtensionFromPath(_book.bookUrl) == 'txt';

  /// 「進階」的「閱讀偏好」：自動翻頁、繁簡、點擊區域、音量鍵這些不常邊讀邊
  /// 調的設定只在「閱讀偏好」一個地方（ADR 0030），不另開一個內容相同的
  /// 面板。和全域系統設定一樣等返回動畫播完才重讀設定（ADR 0018）。
  Future<void> openReadingPreferences() =>
      openSettingsPage(const ReadingSettingsPage());

  /// 推一整頁設定（「進階」與圓鈕長按）：選單先滑出才推，返回動畫播完才
  /// 重讀閱讀設定、再滑回選單（ADR 0018）。[whenUncovered] 和重讀設定
  /// 同時做。
  Future<void> openSettingsPage(
    Widget page, {
    VoidCallback? whenUncovered,
  }) async {
    final pushed = await _pushOverMenu(
      _departMenu(),
      MaterialPageRoute<void>(builder: (_) => page),
    );
    if (!_mounted() || pushed == null) return;
    restoreMenuWhenUncovered(
      beforeMenu: () {
        unawaited(_host.settings.loadSettings());
        whenUncovered?.call();
      },
    );
  }

  /// 替換規則鈕長按：直接進規則管理頁。回來時規則有改動才照新規則重載
  /// 正文；推頁前讀不到規則時當作有改動。
  Future<void> openReplaceRulePage() async {
    final replaceDao = _host.dependencies.replaceDao;
    if (replaceDao == null) {
      _showNotice(failureMessage('開啟替換規則', '替換規則資料庫不可用'));
      return;
    }
    Future<String?> snapshot() async {
      try {
        return jsonEncode([
          for (final rule in await replaceDao.getAll()) rule.toJson(),
        ]);
      } catch (error) {
        AppLog.w('讀取替換規則失敗，回來時照樣重載正文: $error');
        return null;
      }
    }

    final before = snapshot();
    await openSettingsPage(
      const ReaderReplaceRulePage(),
      whenUncovered: () => unawaited(_reloadIfRulesChanged(before, snapshot)),
    );
  }

  /// 從規則管理頁回來：規則和推頁前一樣就不動；有改動（或讀不到、比不出）
  /// 才照新規則重載正文。讀規則的期間閱讀器可能已經關掉或換了一份正文，
  /// 這時不重載；重載失敗和面板一樣提示，原本的正文留著。
  Future<void> _reloadIfRulesChanged(
    Future<String?> before,
    Future<String?> Function() snapshot,
  ) async {
    final runtime = _host.runtime;
    if (runtime == null) return;
    final previous = await before;
    if (previous != null && await snapshot() == previous) return;
    if (!_mounted() || runtime.disposed || !identical(_host.runtime, runtime)) {
      return;
    }
    try {
      await runtime.reloadContentPreservingLocation();
    } catch (error, stackTrace) {
      final message = failureMessage('套用替換規則', error, stackTrace);
      _showNotice(message);
    }
  }

  /// 「進階」的「重新分段」：切換這本書的開關、存起來，照新的設定重載正文
  /// （ADR 0078）；替換規則面板的同一個開關看的也是這本書的設定。
  Future<void> _toggleReSegment() async {
    final book = _host.book;
    final config = book.readConfig ??= ReadConfig();
    final enabled = !config.reSegment;
    config.reSegment = enabled;
    try {
      await _host.dependencies.bookDao.saveReadConfig(book);
      await _host.runtime?.reloadContentPreservingLocation();
    } catch (error, stackTrace) {
      final message = failureMessage('更新重新分段設定', error, stackTrace);
      config.reSegment = !enabled;
      try {
        await _host.dependencies.bookDao.saveReadConfig(book);
      } catch (rollbackError, rollbackStack) {
        AppLog.e(
          '更新重新分段設定 rollback 持久化失敗: $rollbackError',
          error: rollbackError,
          stackTrace: rollbackStack,
        );
      }
      if (_mounted()) _showNotice(message);
      return;
    }
    if (_mounted()) _showNotice(enabled ? '已打開重新分段' : '已關閉重新分段');
  }

  /// 改目錄或重載前若寫不進去，保留手上的位置和原來的目錄。null 是
  /// 寫入失敗，還沒開好書、沒有位置可以記則照原本的流程。
  Future<({int? chapter})?> _saveBeforeChange() async {
    try {
      final saved = await _host.flushProgress();
      return (chapter: saved?.chapterIndex);
    } catch (error, stack) {
      final message = failureMessage('儲存閱讀進度', error, stack);
      if (_mounted()) _showNotice(message);
      return null;
    }
  }

  /// 「進階」的「反轉目錄」：這本書存著的目錄整個翻過來、之後抓的也照翻
  /// （[BookTocReverser]，同 Legado 的「反轉目錄」）。進度、書籤、標註跟著
  /// 同一章；照翻過來的目錄重開閱讀器，停在同一個位置（同「設定編碼」）。
  Future<void> _toggleReverseToc() async {
    final reversed = !_host.book.getReverseToc();
    // 先寫回畫面這一刻的進度，翻過來才對得到同一個位置。
    if (await _saveBeforeChange() == null || !_mounted()) return;
    // 翻目錄前讓舊閱讀器停止寫進度與正文；它關掉時不會拿舊目錄的序號把
    // 進度寫回去。
    _retire();
    final ({Book book, List<BookChapter> chapters})? result;
    try {
      result = await BookTocReverser(
        bookDao: _host.dependencies.bookDao,
        chapterDao: _host.dependencies.chapterDao,
        bookmarkDao: _host.dependencies.bookmarkDao,
        highlightDao: _host.dependencies.highlightDao,
      ).setReversed(_host.book, reversed);
    } catch (error, stackTrace) {
      final message = failureMessage('反轉目錄', error, stackTrace);
      _resume();
      if (_mounted()) _showNotice(message);
      return;
    }
    if (!_mounted()) return;
    if (result == null) {
      _resume();
      return;
    }
    _reopen(
      result.book,
      ReaderOpenTarget.resume(result.book),
      chapters: result.chapters,
    );
  }

  /// 關掉這個閱讀器，在原處重新打開 [book]。
  void _reopen(
    Book book,
    ReaderOpenTarget target, {
    List<BookChapter> chapters = const [],
  }) => unawaited(
    Navigator.of(_context()).pushReplacement(
      BookOpenRoute(book: book, openTarget: target, initialChapters: chapters),
    ),
  );

  /// 「進階」的「設定編碼」（L6，只有本地 TXT）：照選的編碼重新解碼、重新
  /// 分章，閱讀進度與書籤留在同一章，再用新的章節重開這本書。
  Future<void> _changeCharset() async {
    final picked = await ReaderMenuSheet.showActions<String>(
      _context(),
      settings: _host.settings,
      title: '設定編碼',
      groups: [
        [
          for (final choice in _charsetChoices)
            AppSheetAction(
              label: choice,
              value: choice,
              selected: _isCharsetSelected(choice, _book.charset),
            ),
        ],
      ],
    );
    if (!_mounted() || picked == null) return;
    // 先寫回畫面這一刻的進度，換編碼後才對得到同一個位置。
    if (await _saveBeforeChange() == null || !_mounted()) return;
    // 換目錄前讓舊閱讀器停止寫進度與正文；換好之後它被新的閱讀器取代，
    // 關掉時也不會拿舊目錄把進度寫回去。
    _retire();
    final dialog = showClosableAppAlert<void>(
      context: _context(),
      barrierDismissible: false,
      builder: (context, _) => PopScope(
        canPop: false,
        child: AppAlert<void>(
          title: '設定編碼',
          content: const SyncProgressView(value: null, label: '正在重新解碼與分章…'),
          actions: const [],
        ),
      ),
    );
    Book? updated;
    String? failure;
    try {
      updated = await LocalBookService().changeCharset(
        _book,
        picked,
        bookDao: _host.dependencies.bookDao,
        chapterDao: _host.dependencies.chapterDao,
        bookmarkDao: _host.dependencies.bookmarkDao,
        highlightDao: _host.dependencies.highlightDao,
        contentDao: _host.dependencies.readerChapterContentDao,
      );
    } catch (error, stackTrace) {
      failure = failureMessage('設定編碼', error, stackTrace);
    } finally {
      dialog.close();
      await dialog.closed;
    }
    if (!_mounted()) return;
    if (updated == null) {
      _resume();
      _showNotice(failure ?? failureMessage('設定編碼', '沒有取得重新解碼後的書籍'));
      return;
    }
    _reopen(updated, ReaderOpenTarget.resume(updated));
  }

  /// 選編碼的清單照 Legado（`AppConst.charsets`），只去掉夜讀解不了的
  /// Unicode 與 ASCII。
  static const List<String> _charsetChoices = [
    'UTF-8',
    'GB2312',
    'GB18030',
    'GBK',
    'Big5',
    'UTF-16',
    'UTF-16LE',
  ];

  /// 目前這本書的編碼是不是 [choice]。只寫 UTF-16 時實際會照 BOM 存成
  /// 大端或小端，選單上仍畫在 UTF-16 那一項。
  static bool _isCharsetSelected(String choice, String? current) {
    String normalized(String value) =>
        value.trim().toUpperCase().replaceAll('_', '-');
    final now = normalized(current ?? 'UTF-8');
    final label = normalized(choice);
    if (label == 'UTF-8') return now == 'UTF-8' || now == 'UTF8';
    if (label == 'UTF-16') {
      return now == 'UTF-16' ||
          now == 'UTF16' ||
          now == 'UNICODE' ||
          now == 'UTF-16BE' ||
          now == 'UTF16BE';
    }
    return now == label;
  }

  void menusHidden() => _menuDeparture.menusHidden();

  /// 收起選單、開一張推頁請求；推頁期間自動捲動保持暫停，選單再打開時
  /// 解除（見 [ReaderControllerHost.holdAutoPageWhileAway]）。
  ReaderMenuDepartureTicket _departMenu() {
    _host.holdAutoPageWhileAway();
    return _menuDeparture.depart();
  }

  /// 從選單推一整頁（書籍詳情、全域設定）：等選單滑出畫面才推（見
  /// [ReaderMenuDeparture]）。推之前再確認這次請求沒有作廢（選單又打開、
  /// 改選了別的、離開閱讀器）、閱讀器仍是最上面的一頁、選單完全收著；
  /// 沒有推頁時回傳 null，推了就回傳那一頁關掉時的結果。
  Future<(T?,)?> _pushOverMenu<T>(
    ReaderMenuDepartureTicket ticket,
    Route<T> route,
  ) async {
    final pushed = await ticket.push(_context(), route);
    if (pushed == null && _mounted()) _host.releaseAutoPage();
    return pushed;
  }

  /// 推上去的頁關掉後，等返回動畫播完再把選單滑回來，回到打開選單的
  /// 樣子；滑入不和返回動畫疊在一起，也不在淡入中的閱讀器裡出現。
  /// [beforeMenu] 在返回動畫播完、選單滑回之前呼叫（閱讀器已經被別頁
  /// 蓋住時也照樣呼叫）。
  void restoreMenuWhenUncovered({VoidCallback? beforeMenu}) {
    unawaited(
      TransitionSettled.uncovered(_context()).then((_) {
        if (!_mounted()) return;
        beforeMenu?.call();
        if (!(pageRouteOf(_context())?.isCurrent ?? false)) return;
        _host.menu.showControls();
      }),
    );
  }

  /// 從閱讀器開的詳情：點章節回來跳到那一章（見 [resolveDetailChapter]），
  /// 按閱讀鈕直接回來。
  Future<void> showBookDetail() async {
    final departure = _departMenu();
    final flushed = await _saveBeforeChange();
    if (!_mounted()) return;
    if (flushed == null) {
      restoreMenuWhenUncovered();
      return;
    }
    final chapterDao = _host.dependencies.chapterDao;
    final index = flushed.chapter ?? _info.currentChapterIndex(_host.runtime);
    final storedIndex = await MovedChapters.indexOf(
      chapterDao,
      _book.bookUrl,
      _info.chapterUrlAt(index),
    );
    if (!_mounted()) return;
    final book = _book.copyWith(
      chapterIndex: storedIndex ?? index,
      durChapterTitle: _info.rawChapterTitleAt(index),
    );
    // 寫入進度、查章節的期間選單可能又被打開：推之前由 [_pushOverMenu]
    // 再確認一次。
    final pushed = await _pushOverMenu(
      departure,
      MaterialPageRoute<String>(
        builder: (_) => BookDetailPage(book: book, fromReader: true),
      ),
    );
    if (!_mounted() || pushed == null) return;
    final (targetUrl,) = pushed;
    if (targetUrl == null) {
      restoreMenuWhenUncovered();
      return;
    }
    // 點了章節回來：直接跳過去、不滑回選單，自動捲動照常接著捲。
    _host.releaseAutoPage();
    final target = await resolveDetailChapter(
      url: targetUrl,
      readerChapters: _host.runtime?.chapters ?? _initialChapters,
      loadLatest: () async {
        if (await _saveBeforeChange() == null) return const <BookChapter>[];
        return chapterDao.getByBook(_book.bookUrl);
      },
    );
    if (!_mounted() || target == null) return;
    final latest = target.latest;
    if (latest == null) {
      await _coordinator.jumpToChapter(target.index);
      return;
    }
    _reopen(
      _book,
      ReaderOpenTarget.chapterStart(target.index),
      chapters: latest,
    );
  }

  /// 從選單開面板，見 [openReaderMenuPanel]。
  void openPanel(Future<void> Function() open) => unawaited(
    openReaderMenuPanel<void>(
      _context(),
      open: open,
      hideMenu: _host.menu.dismissControls,
      showMenu: _host.menu.showControls,
    ),
  );

  Future<void> showTts() async {
    final tts = _host.tts;
    if (tts == null) return;
    await ReaderMenuSheet.show<void>(
      _context(),
      settings: _host.settings,
      builder: (_) => ReaderTtsPanel(tts: tts, settings: _host.settings),
    );
  }

  void dispose() => _menuDeparture.dispose();
}

/// 從閱讀器開的詳情點了章節 [url]，閱讀器要開哪一章。
///
/// 閱讀器整段閱讀都用開書時的目錄 [readerChapters]；詳情頁讀的是資料庫裡
/// 的目錄，可能已經被書架檢查或詳情的「檢查更新」換過，序號對不上，所以
/// 兩邊用章節網址對應：閱讀器的目錄裡有這一章就原地跳（`latest` 為 null）；
/// 沒有（新章節）就到 [loadLatest] 讀到的最新目錄裡找，找到就用最新目錄
/// 重開；都沒有回傳 null。
@visibleForTesting
Future<({int index, List<BookChapter>? latest})?> resolveDetailChapter({
  required String url,
  required List<BookChapter> readerChapters,
  required Future<List<BookChapter>> Function() loadLatest,
}) async {
  final index = readerChapters.indexWhere((c) => c.url == url);
  if (index >= 0) return (index: index, latest: null);
  final latest = await loadLatest();
  final latestIndex = latest.indexWhere((c) => c.url == url);
  if (latestIndex < 0) return null;
  return (index: latestIndex, latest: latest);
}

enum _ReaderAdvancedAction {
  changeSource,
  borrowChapter,
  refetchChapter,
  reSegment,
  reverseToc,
  charset,
  login(opensPage: true),
  bookMap(opensPage: true),
  bookDetail(opensPage: true),
  readingPreferences(opensPage: true),
  globalSettings(opensPage: true);

  const _ReaderAdvancedAction({this.opensPage = false});

  /// 蓋住整個閱讀器的那幾項；其他的在閱讀器裡做完。
  final bool opensPage;
}
