import 'dart:async';

import 'package:flutter/material.dart';
import 'package:night_reader/core/app_lock/app_lock.dart';
import 'package:night_reader/core/database/dao/book_dao.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/platform/continue_shortcut.dart';
import 'package:night_reader/features/bookshelf/bookshelf_provider.dart';
import 'package:night_reader/features/reader/session/reader_open_target.dart';
import 'package:night_reader/shared/navigation/book_open_route.dart';
import 'package:night_reader/shared/navigation/open_book_routes.dart';
import 'package:night_reader/shared/navigation/root_navigator.dart';
import 'package:night_reader/shared/widgets/popups/app_notice.dart';
import 'package:provider/provider.dart';

/// 點了桌面捷徑（[ContinueShortcut]）：照平常從書架開書打開那本，有聲書停著
/// 等使用者按播放。已經在看那本就不動；在看別本先照返回鍵離開，進度與「加入
/// 書架？」都和平常一樣。
class ContinueShortcutOpener {
  ContinueShortcutOpener({
    required this._platform,
    required this._books,
    required this._launchSettled,
    AppLock? lock,
    OpenBookRoutes? routes,
    NavigatorState? Function()? navigator,
  }) : _lock = lock ?? AppLock.instance,
       _routes = routes ?? openBookRoutes,
       _navigator = navigator ?? (() => rootNavigatorKey.currentState);

  /// 按一次返回後畫面沒換（收了選單、正在存進度）時，隔多久再按。
  static const Duration _quiet = Duration(milliseconds: 300);

  /// 離開一頁最多按幾次返回：正在做不能打斷的事的頁面按了沒反應，留在那裡。
  static const int _maxBacks = 6;

  /// 回答了「加入書架？」這類問題之後，等那一頁收掉的上限。
  static const Duration _leaveLimit = Duration(seconds: 10);

  final ContinueShortcutPlatform _platform;
  final BookDao _books;

  /// 開 App 的進場播完；外面進來的都等它（ADR 0093）。
  final Future<void> _launchSettled;
  final AppLock _lock;
  final OpenBookRoutes _routes;
  final NavigatorState? Function() _navigator;

  /// 最後點的那一次；還沒處理時又點了就換掉。
  String? _wanted;
  bool _opening = false;
  bool _disposed = false;

  void start() {
    _platform.onOpened = () => unawaited(_take());
    // 點捷徑開的 App：那一下比這裡早。
    unawaited(_take());
  }

  void dispose() {
    _disposed = true;
    _platform.onOpened = null;
  }

  Future<void> _take() async {
    try {
      final bookUrl = await _platform.takeOpened();
      if (bookUrl == null) return;
      _wanted = bookUrl;
      if (_opening) return;
      _opening = true;
      try {
        await _openWanted();
      } finally {
        _opening = false;
      }
    } catch (error, stackTrace) {
      AppLog.e('從桌面捷徑開書失敗：$error', error: error, stackTrace: stackTrace);
    }
  }

  Future<void> _openWanted() async {
    while (_wanted != null) {
      await _launchSettled;
      // 選了會解鎖的「離開時」：鎖的畫面收掉才換頁（ADR 0083）。
      await _lock.whenOpen();
      if (_disposed) return;
      final bookUrl = _wanted!;
      _wanted = null;
      await _open(bookUrl);
    }
  }

  Future<void> _open(String bookUrl) async {
    if (_routes.reading?.book.bookUrl == bookUrl) return;
    if (await _onShelf(bookUrl) == null) return;
    // 書上面可能又開了別本（從書籍詳情）：一本一本離開。
    for (
      var reading = _routes.reading;
      reading != null;
      reading = _routes.reading
    ) {
      if (reading.book.bookUrl == bookUrl) return;
      if (!await _leave(reading)) return;
    }
    // 離開手上那本時可能等了一陣子：照現在存的進度開。
    final book = await _onShelf(bookUrl);
    final navigator = _navigator();
    if (_disposed || book == null) return;
    if (navigator == null || !navigator.mounted) return;
    navigator.context.read<BookshelfProvider>().reloadWhenUncovered();
    unawaited(
      navigator.push(
        BookOpenRoute(
          book: book,
          openTarget: ReaderOpenTarget.resume(book),
          playAudio: false,
        ),
      ),
    );
  }

  /// 釘在桌面上的舊捷徑可能指著已經移出書架的書：說一聲，不開。
  Future<Book?> _onShelf(String bookUrl) async {
    final book = await _books.getByUrl(bookUrl);
    if (book != null && book.isInBookshelf) return book;
    final navigator = _navigator();
    if (!_disposed && navigator != null && navigator.mounted) {
      AppNotice.of(navigator.context).show('這本書已移出書架');
    }
    return null;
  }

  /// 照返回鍵一頁一頁收，到 [reading] 收完、返回動畫播完；傳回離開了沒。
  Future<bool> _leave(BookOpenRoute reading) async {
    while (_routes.contains(reading)) {
      if (!await _back()) return false;
    }
    await reading.completed;
    return true;
  }

  /// 收掉最上面那一頁。頁面自己問的問題（「加入書架？」「放棄這次的修改？」）
  /// 由使用者回答，取消就留在那裡。
  Future<bool> _back() async {
    final page = _routes.top!;
    // 點捷徑之前就開著的提示框：按返回等於替使用者回答，一樣等他選。
    if (page is RawDialogRoute) return _agreed(page);
    for (var i = 0; i < _maxBacks; i++) {
      final navigator = _navigator();
      if (_disposed || navigator == null) return false;
      await navigator.maybePop();
      if (_routes.top == page) await _changed(_quiet);
      if (!_routes.contains(page)) return true;
      final question = _routes.top!;
      if (question == page) continue;
      if (!await _agreed(question)) return false;
      if (_routes.contains(page)) await _changed(_leaveLimit);
      return !_routes.contains(page);
    }
    // 存進度或清檔比平常久：離開的動作還在做，等它做完。
    await _changed(_leaveLimit);
    return !_routes.contains(page);
  }

  /// 等使用者回答；取消、點框外都是留在原處。
  Future<bool> _agreed(Route<dynamic> question) async {
    final answer = await question.popped;
    return answer != null && answer != false;
  }

  /// 頁面有增減，或過了 [limit]。
  Future<void> _changed(Duration limit) {
    final changed = Completer<void>();
    void done() {
      if (!changed.isCompleted) changed.complete();
    }

    final timer = Timer(limit, done);
    _routes.addListener(done);
    return changed.future.whenComplete(() {
      timer.cancel();
      _routes.removeListener(done);
    });
  }
}
