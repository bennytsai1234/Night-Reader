import 'dart:async';

import 'package:night_reader/core/chinese/ui_language.dart';
import 'package:flutter/material.dart';
import 'package:night_reader/core/exception/app_exception.dart';
import 'package:night_reader/core/exception/user_error.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/source/book_source.dart';
import 'package:night_reader/core/network/offline_failures.dart';
import 'package:night_reader/core/source/source_interaction.dart';
import 'package:night_reader/core/source_switch/chapter_borrow.dart';
import 'package:night_reader/features/reader/chapter/reader_chapter_repository.dart';
import 'package:night_reader/features/reader/features/menu/reader_menu_departure.dart';
import 'package:night_reader/features/reader/screen/offline_retry.dart';
import 'package:night_reader/features/reader/screen/reader_borrow_chapter.dart';
import 'package:night_reader/features/reader/screen/reader_chapter_info.dart';
import 'package:night_reader/features/reader/screen/reader_change_source.dart';
import 'package:night_reader/features/reader/screen/reader_controller_host.dart';
import 'package:night_reader/features/reader/session/reader_location.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';
import 'package:night_reader/features/reader/session/reader_state.dart';
import 'package:night_reader/features/reader/text_view/overlay/reader_unavailable_message.dart';
import 'package:night_reader/features/source_login/remedy_or_retry.dart';
import 'package:night_reader/features/source_login/source_browser_page.dart';
import 'package:night_reader/features/source_login/source_failure_remedy.dart';
import 'package:night_reader/features/source_login/source_login_page.dart';
import 'package:night_reader/shared/navigation/app_page_transition.dart';
import 'package:night_reader/shared/widgets/app_state_view.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';

/// 讀不到正文時的補救（ADR 0038）：開書失敗時紙中間的原因與動作（重試、
/// 換源、單章借源，需要時重試換成登入或前往驗證），閱讀中提示旁的「登入」「前往驗證」
/// 「借源」，查這本書有登入的書源，登入或驗證回來後重開、跳到取不到的那一
/// 章或重抓這一章；借源（ADR 0080）借好後同樣重開、跳過去或重排這一章。
final class ReaderSourceRemedy {
  ReaderSourceRemedy({
    required this._context,
    required this._mounted,
    required this._book,
    required this._host,
    required this._info,
    required this._changeSource,
    required this._borrowChapter,
    required this._showNotice,
    required this._jumpToChapter,
    required this._jumpToChapterAndWait,
    required this._restoreMenuWhenUncovered,
  });

  final BuildContext Function() _context;
  final bool Function() _mounted;
  final Book _book;
  final ReaderControllerHost _host;
  final ReaderChapterInfo _info;
  final ReaderChangeSource _changeSource;
  final ReaderBorrowChapter _borrowChapter;
  final void Function(String message, {NoticeAction? action}) _showNotice;

  /// 跳到別章，同從目錄點一章（取不到的是別章時）。
  final void Function(int index) _jumpToChapter;

  /// 跳到別章、等跳完（借來取不到的那一章之後）。
  final Future<void> Function(int index) _jumpToChapterAndWait;

  /// 推上去的頁關掉後滑回選單（從選單開的登入）。
  final VoidCallback _restoreMenuWhenUncovered;

  /// 開書那一章是不是因為手機沒有網路取不到；頁面拆掉時才取消。
  final OfflineFailures _offline = OfflineFailures();
  ReaderUnavailable? _seenUnavailable;

  /// runtime 有變時呼叫：記下新的一次開書失敗；開好了就清掉。
  void syncUnavailable() {
    final runtime = _host.runtime;
    if (runtime == null) return;
    if (runtime.state.hasStableWorld) {
      _offline.clear();
      return;
    }
    final unavailable = runtime.unavailable;
    if (unavailable == null || identical(unavailable, _seenUnavailable)) return;
    _seenUnavailable = unavailable;
    _offline.failed(
      unavailable.location.chapterIndex,
      network: isNetworkFailure(unavailable.cause),
    );
  }

  /// 開書取不到正文時的原因與動作。
  Widget failure(ReaderRuntime runtime) {
    final message = runtime.state.unavailableMessage ?? '';
    if (_verificationFor(message) case final request?) {
      // 書源要在網頁上驗證：「前往驗證」取代「重試」，關掉就重開（ADR 0038）。
      return _failureWith(
        runtime,
        SourceFailureRemedy(
          label: '前往驗證',
          icon: Icons.open_in_browser_rounded,
          run: (_) async {
            await _openVerification(request);
            return true;
          },
        ),
      );
    }
    if (LoginCheckException.describes(message)) {
      // 要登入才讀得到：「登入」取代「重試」，登入完自動重開（ADR 0038）。
      return FutureBuilder<BookSource?>(
        future: loginSource(),
        builder: (_, snapshot) => _failureWith(runtime, switch (snapshot.data) {
          final source? => SourceFailureRemedy(
            label: '登入',
            icon: Icons.login_rounded,
            run: (_) => openSourceLogin(_context(), source),
          ),
          null => null,
        }),
      );
    }
    return _failureWith(runtime, null);
  }

  /// 三格固定（ADR 0059）：重試（或 [remedy]）、換源、單章借源；返回在左上角。
  Widget _failureWith(ReaderRuntime runtime, SourceFailureRemedy? remedy) =>
      RemedyOrRetry(
        remedy: remedy,
        onRetry: () => unawaited(_retryReader(runtime)),
        builder: (_, first) => OfflineRetry(
          failures: _offline,
          place: runtime.unavailableLocation?.chapterIndex,
          onRetry: () => unawaited(_retryReader(runtime)),
          builder: (_, offline) => _failureMessage(runtime, first, offline),
        ),
      );

  Widget _failureMessage(
    ReaderRuntime runtime,
    AppStateAction first,
    bool offline,
  ) {
    final actions = [
      first,
      // 本地書沒有換源，灰著留在原位。
      AppStateAction(
        label: '換源',
        icon: Icons.swap_horiz_rounded,
        onPressed: _book.isLocal ? null : _changeSource.show,
      ),
      // 開不起來的那一章（ADR 0080）；本地書、還沒有目錄、付費章節灰著。
      AppStateAction(
        label: '單章借源',
        icon: Icons.content_paste_go_rounded,
        onPressed: switch (runtime.unavailableLocation) {
          final failed? when _canBorrow(runtime, failed.chapterIndex) =>
            () => unawaited(_borrowUnavailable(runtime, failed)),
          _ => null,
        },
      ),
    ];
    return offline
        ? ReaderUnavailableMessage(
            message: offlineTitle,
            description: offlineHint,
            actions: actions,
          )
        : ReaderUnavailableMessage(actions: actions);
  }

  bool _canBorrow(ReaderRuntime runtime, int chapterIndex) {
    if (_book.isLocal) return false;
    final chapter = runtime.chapterAt(chapterIndex);
    return chapter != null && chapterBorrowable(chapter);
  }

  /// 開書失敗的「單章借源」：借開不起來的那一章，借好在那個位置重開；
  /// 開在那一章才算換好。
  Future<void> _borrowUnavailable(
    ReaderRuntime runtime,
    ReaderLocation failed,
  ) => _borrowChapter.show(
    failed.chapterIndex,
    apply: () async {
      if (!await _rereadBorrowed(runtime, failed.chapterIndex)) return false;
      await runtime.openBook(at: failed);
      return !runtime.disposed &&
          runtime.state.hasStableWorld &&
          runtime.state.visibleLocation.chapterIndex == failed.chapterIndex;
    },
  );

  /// 「進階」的「單章借源」：借目前這一章，借好照目前的位置重排。
  Future<void> borrowCurrentChapter() async {
    final runtime = _host.runtime;
    if (runtime == null || !runtime.state.hasStableWorld) return;
    await _borrowChapter.show(
      _info.currentChapterIndex(runtime),
      apply: () => runtime.disposed
          ? Future.value(false)
          : runtime.reloadContentPreservingLocation(),
    );
  }

  /// 跳章或捲到下一章取不到時提示旁的「借源」：借好跳過去；取不到的就是
  /// 正在讀的這一章（例如重新取得本章抓不到）時照目前的位置重排。
  Future<void> _borrowFailed(int chapterIndex) async {
    final runtime = _host.runtime;
    if (runtime == null) return;
    await _borrowChapter.show(
      chapterIndex,
      apply: () async {
        if (runtime.disposed) return false;
        if (_info.currentChapterIndex(runtime) == chapterIndex) {
          return runtime.reloadContentPreservingLocation();
        }
        if (!await _rereadBorrowed(runtime, chapterIndex)) return false;
        await _jumpToChapterAndWait(chapterIndex);
        return !runtime.disposed &&
            runtime.state.visibleLocation.chapterIndex == chapterIndex;
      },
    );
  }

  /// 借好了要開過去、跳過去的那一章，閱讀器手上可能還是主書源的（例如面板
  /// 開著時預載又抓到了）：先重讀存著的。讀不到就不算換好。
  Future<bool> _rereadBorrowed(ReaderRuntime runtime, int chapterIndex) async {
    if (runtime.disposed) return false;
    try {
      await runtime.rereadStoredContent(chapterIndex);
    } on ReaderContentUnavailableException {
      return false;
    }
    return !runtime.disposed;
  }

  /// 開書失敗頁的「重試」，登入、驗證回來也走這裡：照開書要開的那一處
  /// （[ReaderRuntime.unavailableLocation]）重開。畫面上的位置這時還是建立
  /// 閱讀器時給的，開書前才拿到的較新位置（例如剛同步來的）不在那裡；照它
  /// 重開會退回舊的那一章，讀到之後存進度就蓋掉較新的。
  Future<void> _retryReader(ReaderRuntime runtime) async {
    if (runtime.chapterCount <= 0) {
      await runtime.openBook();
      return;
    }
    if (runtime.state.lifecycle == ReaderLifecycle.unavailable) {
      if (runtime.unavailableLocation case final failed?) {
        await runtime.openBook(at: failed);
        return;
      }
    }
    await runtime.reloadContentPreservingLocation();
  }

  /// 按了提示旁的動作：打開的面板或登入、驗證頁一路做完為止，自動捲動停在
  /// 原處。
  void _runAction(Future<void> Function() work) =>
      unawaited(_host.holdAutoPageDuring(_context(), work));

  /// 某一章取不到的提示旁沒有登入、驗證可給時的動作：能借這一章就是別的
  /// 書源借這一章（ADR 0080）；不能借（付費章節、沒有正文可借）而且不是本地
  /// 書就是「換源」，換到取不到的那一章；本地書沒有換源（ADR 0059）。不是
  /// 哪一章取不到的提示（[chapterIndex] 是 null）沒有動作。
  NoticeAction? _failedChapterAction(int? chapterIndex) {
    final runtime = _host.runtime;
    if (chapterIndex == null || runtime == null) return null;
    if (_canBorrow(runtime, chapterIndex)) {
      return (
        label: '借源',
        onPressed: () => _runAction(() => _borrowFailed(chapterIndex)),
      );
    }
    if (_book.isLocal) return null;
    // 換過去停在取不到的那一章，不是目前讀到的位置（例如捲到下一章是付費
    // 章節時，畫面還停在上一章）。
    return (
      label: '換源',
      onPressed: () =>
          _runAction(() => _changeSource.show(chapterIndex: chapterIndex)),
    );
  }

  void drainNotice() {
    final notice = _host.runtime?.takeUserNotice();
    if (!_mounted() || notice == null || notice.message.isEmpty) return;
    _reportFailure(notice.message, notice.chapterIndex, _showNotice);
  }

  void _reportFailure(
    String message,
    int? chapterIndex,
    void Function(String message, {NoticeAction? action}) report,
  ) {
    if (_verificationFor(message) case final request?) {
      // 書源要在網頁上驗證：提示旁給「前往驗證」，關掉就重抓取不到的那一章。
      report(
        message,
        action: (
          label: '前往驗證',
          onPressed: () =>
              _runAction(() => _verify(request, failedChapter: chapterIndex)),
        ),
      );
      return;
    }
    if (!LoginCheckException.describes(message)) {
      report(message, action: _failedChapterAction(chapterIndex));
      return;
    }
    // 要登入才讀得到：提示旁給「登入」，登入完重抓取不到的那一章（ADR 0038）。
    unawaited(
      loginSource().then((source) {
        if (!_mounted()) return;
        report(
          message,
          action: source == null
              ? null
              : (
                  label: '登入',
                  onPressed: () => _runAction(
                    () => login(source, failedChapter: chapterIndex),
                  ),
                ),
        );
      }),
    );
  }

  /// 這本書的書源，有登入（ADR 0038）時才有；換源會換掉整個閱讀頁，所以
  /// 一個書源網址查一次（書源搬家時網址換了才再查）。
  Future<BookSource?> loginSource() {
    final origin = _book.origin;
    final lookup = _loginSourceLookup;
    if (lookup != null && lookup.origin == origin) return lookup.source;
    final source = () async {
      if (_book.isLocal) return null;
      final source = await _host.dependencies.sourceDao.getByUrl(origin);
      return source != null && source.hasLogin ? source : null;
    }();
    _loginSourceLookup = (origin: origin, source: source);
    return source;
  }

  ({String origin, Future<BookSource?> source})? _loginSourceLookup;

  /// 開書源的登入；登入資料變了就重抓（[_refetchFailed]）。[ticket] 是從
  /// 選單開的那一次：等選單滑出才推頁，回來後選單滑回來。
  Future<void> login(
    BookSource source, {
    ReaderMenuDepartureTicket? ticket,
    int? failedChapter,
  }) async {
    final changed = await openSourceLogin(
      _context(),
      source,
      beforePush: ticket == null
          ? null
          : () async {
              final ready =
                  await ticket.menusGone &&
                  _mounted() &&
                  ticket.canDepart &&
                  (pageRouteOf(_context())?.isCurrent ?? false);
              if (!ready && _mounted()) _host.releaseAutoPage();
              return ready;
            },
    );
    if (!_mounted()) return;
    if (ticket != null) _restoreMenuWhenUncovered();
    if (!changed) return;
    await _refetchFailed(failedChapter);
  }

  /// 失敗是因為書源要在網頁上驗證時，書源要開的那一頁（ADR 0038）。
  SourceBrowseRequest? _verificationFor(String message) {
    if (_book.isLocal || !SourceVerificationException.describes(message)) {
      return null;
    }
    return SourceInteraction.verificationFor(_book.origin);
  }

  /// 「前往驗證」：開書源要的那一頁，關掉就重抓（[_refetchFailed]；不論
  /// 有沒有按完成，網頁的 Cookie 都存了）。
  Future<void> _verify(
    SourceBrowseRequest request, {
    int? failedChapter,
  }) async {
    await _openVerification(request);
    if (_mounted()) await _refetchFailed(failedChapter);
  }

  Future<void> _openVerification(SourceBrowseRequest request) =>
      openSourceVerification(
        _context(),
        sourceUrl: _book.origin,
        sourceName: _book.originName,
        request: request,
      );

  /// 登入或驗證回來之後重抓：開書失敗的重開；取不到的是別章
  /// （[failedChapter]，例如跳章或捲到下一章時）就跳過去；否則重抓這一章、
  /// 停在原位。
  Future<void> _refetchFailed([int? failedChapter]) async {
    final runtime = _host.runtime;
    if (runtime == null) return;
    if (runtime.state.lifecycle == ReaderLifecycle.unavailable) {
      await _retryReader(runtime);
    } else if (failedChapter != null &&
        failedChapter != _info.currentChapterIndex(runtime)) {
      _jumpToChapter(failedChapter);
    } else {
      await refetchCurrentChapter();
    }
  }

  ProgressNotice? _refetch;

  void dispose() {
    _refetch?.close();
    _offline.dispose();
  }

  /// 書源回了擋爬蟲頁或不完整的正文時，向書源重抓這一章、停在原位；
  /// 抓不到時保留原本的正文並顯示原因。
  Future<void> refetchCurrentChapter() async {
    final runtime = _host.runtime;
    if (runtime == null || !runtime.state.hasStableWorld) return;
    _refetch?.close();
    final progress = _refetch = AppNotice.of(_context()).progress('正在重新取得本章…');
    bool active() => _mounted() && _refetch == progress;
    var reported = false;
    try {
      final succeeded = await runtime.reloadContentPreservingLocation(
        refetch: true,
        onUnavailable: (error, chapter) {
          if (!active()) return;
          reported = true;
          _reportFailure(error.message, chapter, (_, {action}) {
            if (!active()) return;
            progress.finish(
              failureMessage('重新取得本章', error),
              action: action == null
                  ? null
                  : (
                      label: _context().ui(action.label),
                      onPressed: () {
                        if (active()) action.onPressed();
                      },
                    ),
            );
          });
        },
      );
      if (!active() || (!succeeded && !reported)) {
        progress.close();
      } else if (succeeded) {
        progress.finish('已重新取得本章');
      }
    } catch (error, stackTrace) {
      final message = failureMessage('重新取得本章', error, stackTrace);
      if (active()) {
        progress.finish(message);
      } else {
        progress.close();
      }
    }
  }
}
