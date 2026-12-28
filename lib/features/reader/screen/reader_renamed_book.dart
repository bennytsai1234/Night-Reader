import 'dart:async';

import 'package:night_reader/core/database/dao/read_book_print_dao.dart';
import 'package:night_reader/core/di/injection.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/read_books/read_book_recognizer.dart';
import 'package:night_reader/features/reader/session/reader_read_time_controller.dart';
import 'package:night_reader/features/reader/session/reader_runtime.dart';

/// 開著的小說以前用別的書名看過時提醒一次（ADR 0103）。正文出現、畫面停下
/// 之後才開始比，之後換一章再比一次：開頭幾章邊讀邊存，讀過了也在這時記下
/// 指紋。
final class ReaderRenamedBook {
  ReaderRenamedBook({
    required this._book,
    required this._runtime,
    required this._onFound,
  }) : _lastRead = _book.durChapterTime;

  /// 剛開的書下一章還在抓，隔一下再比，最多這麼多次。
  static const int _retries = 3;
  static const Duration _retryDelay = Duration(seconds: 3);

  final Book _book;
  final ReaderRuntime? Function() _runtime;

  /// 找到了：當時的書名，與按下「知道了」要做的事。
  final bool Function(String readAs, void Function() acknowledge) _onFound;

  /// 開書前上次讀它的時刻；讀的途中 [_book] 的會跟著變。
  final int _lastRead;

  ReaderReadTimeController? _reading;
  Timer? _deferred;
  Timer? _retry;
  int _retried = 0;
  int? _checkedChapter;
  bool _checking = false;
  bool _reminded = false;

  /// 不必再比：指紋記好了，或閱讀器關掉了。
  bool _done = false;

  void start(ReaderReadTimeController? reading) {
    if (_done || _reading != null || reading == null) return;
    _reading = reading..addListener(_readingChanged);
    _readingChanged();
  }

  void _readingChanged() {
    _retry?.cancel();
    if (!_done && _reading?.currentPeriod != null) unawaited(_check());
  }

  /// 閱讀器的狀態變了；換到別章才再比。
  void chapterMayHaveChanged() {
    if (_done || _checking || _reading == null) return;
    final chapter = _runtime()?.state.visibleLocation.chapterIndex;
    if (chapter == null || chapter == _checkedChapter) return;
    unawaited(_check());
  }

  Future<void> _check() async {
    final runtime = _runtime();
    final period = _reading?.currentPeriod;
    if (_done || _checking || runtime == null || period == null) return;
    _retry?.cancel();
    final chapter = runtime.state.visibleLocation.chapterIndex;
    _checkedChapter = chapter;
    final opening = novelOpeningOf(
      _book,
      runtime.chapters,
      chapterIndex: chapter,
      lastRead: _lastRead,
    );
    if (opening == null || !getIt.isRegistered<ReadBookPrintDao>()) return;
    _checking = true;
    try {
      final result = await checkOpening(opening, period);
      if (_done || _reading?.currentPeriod == null) return;
      _done = result.settled;
      if (result.readAs case final title? when !_reminded) {
        _reminded = true;
        _offer(title, opening);
      }
      if (!_done) {
        if (result.recordAfter case final delay?) {
          _retry = Timer(delay, () => unawaited(_check()));
        } else if (!result.compared && _retried < _retries) {
          _retried++;
          _retry = Timer(_retryDelay, () => unawaited(_check()));
        }
      }
    } catch (error, stackTrace) {
      AppLog.e('比對看過的書失敗', error: error, stackTrace: stackTrace);
    } finally {
      _checking = false;
    }
    chapterMayHaveChanged();
  }

  /// 選單、朗讀面板或其他提示先用完底部的位置。短暫讓開，等不到就下次開書再提。
  void _offer(String title, NovelOpening opening, [int attempts = 0]) {
    if (_reading == null) return;
    final shown =
        _reading!.currentPeriod != null &&
        _onFound(
          title,
          () => unawaited(_acknowledge(opening.name, opening.author)),
        );
    if (!shown && attempts < 10) {
      _deferred = Timer(
        const Duration(seconds: 1),
        () => _offer(title, opening, attempts + 1),
      );
    }
  }

  static Future<void> _acknowledge(String name, String author) async {
    try {
      await getIt<ReadBookPrintDao>().acknowledge(name, author);
    } catch (error, stackTrace) {
      AppLog.e('記下「知道了」失敗', error: error, stackTrace: stackTrace);
    }
  }

  void dispose() {
    _done = true;
    _reading?.removeListener(_readingChanged);
    _reading = null;
    _deferred?.cancel();
    _retry?.cancel();
  }
}
