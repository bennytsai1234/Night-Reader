import 'dart:async';
import 'dart:convert';

import 'package:night_reader/core/database/dao/chapter_trace_dao.dart';
import 'package:night_reader/core/diagnostics/app_log_service.dart';
import 'package:night_reader/core/models/book/book.dart';
import 'package:night_reader/core/models/book/book_chapter.dart';
import 'package:night_reader/core/models/reading/return_place.dart';
import 'package:night_reader/features/reader/features/bookmark/reader_bookmarks.dart'
    show locationFromAnchor;
import 'package:night_reader/features/reader/session/reader_location.dart';

import 'read_trace_save_exception.dart';

/// 原處：讀者跳走之前在讀的地方，地圖上點它就回去（ADR 0105）。
///
/// 只有讀者自己的跳轉才算，朗讀跟著走、同步進度與跳過付費章都不經過這裡。
/// 連續跳時留著第一個；在新位置讀滿 [settledAfter] 後，下一次跳轉才換成新的。
class ReaderReturnPlace {
  ReaderReturnPlace({
    required this._book,
    required this._dao,
    required this._chapterAt,
    required this._find,
  });

  static const Duration settledAfter = Duration(minutes: 2);

  final Book _book;
  final ChapterTraceDao? _dao;
  final BookChapter? Function(int index) _chapterAt;
  final int? Function({required String url, required String title}) _find;

  ReturnPlace? _place;

  /// 開書時查不到原處，不能當作沒有。保留第一跳之前讀了多久，
  /// 以及之後要留下的那一跳，不累積每一次的操作。
  _PendingRead? _pending;
  bool _initialized = false;

  /// 照順序一筆一筆寫，換源時才擋得住途中的。
  Future<void> _writing = Future.value();
  bool _handedOver = false;

  /// 原處只有一筆，後來的寫入或清除取代前一次失敗的動作。
  Future<void> Function(ChapterTraceDao)? _retry;

  Future<void> flush() => _writing = _writing.then((_) => _retrySave());

  Future<void> _retrySave() async {
    if (_handedOver) return;
    if (_pending != null) return _restore();
    final pending = _retry;
    if (pending != null) await _save(pending);
  }

  /// 讀出上次留下的。原處和閱讀時間都依序處理，讀不到就等下次再試。
  Future<void> load() {
    if (_initialized || _handedOver || _dao == null) return _writing;
    _pending ??= _PendingRead();
    return _writing = _writing.then((_) => _restore());
  }

  Future<void> _restore() async {
    final pending = _pending;
    if (pending == null || _handedOver) return;
    final ReturnPlace? saved;
    try {
      saved = await _dao!.returnPlaceOf(_book.recordName, _book.author);
    } catch (error, stackTrace) {
      AppLog.e('讀取原處失敗', error: error, stackTrace: stackTrace);
      return;
    }
    _pending = null;
    _initialized = true;
    _place = saved;
    final jump = pending.jump;
    if (jump == null) {
      if (saved == null ||
          pending.before == 0 ||
          saved.readMillis >= settledAfter.inMilliseconds) {
        return;
      }
      _place = saved.copyWith(readMillis: saved.readMillis + pending.before);
    } else if (saved != null &&
        saved.readMillis + pending.before < settledAfter.inMilliseconds) {
      // 第一次跳走時還沒讀滿兩分鐘。留下前次的原處，從最後一次跳走重新計時。
      _place = saved.copyWith(readMillis: jump.readMillis);
    } else {
      _place = jump;
    }
    final place = _place!;
    await _save((dao) => dao.setReturnPlace(place));
  }

  /// 原處在現在的目錄裡的位置；沒有跳走，或那一章已經對不上時是 null。
  ReaderLocation? get location {
    final place = _place;
    if (place == null) return null;
    final chapter = _find(url: place.chapterUrl, title: place.chapterTitle);
    if (chapter == null) return null;
    return locationFromAnchor(
      place.anchor,
      chapterIndex: chapter,
      charOffset: place.charOffset,
    );
  }

  /// 讀者從 [from] 跳到別處，而且跳成了。
  void left(ReaderLocation from) {
    final last = _place;
    if (last != null && last.readMillis < settledAfter.inMilliseconds) {
      // 連續跳：留著第一個，在新的地方重新計。
      if (last.readMillis > 0) _put(last.copyWith(readMillis: 0));
      return;
    }
    final chapter = _chapterAt(from.chapterIndex);
    if (chapter == null) return;
    final origin = ReturnPlace(
      bookName: _book.recordName,
      bookAuthor: _book.author,
      chapterUrl: chapter.url,
      chapterTitle: chapter.title,
      chapterIndex: from.chapterIndex,
      charOffset: from.charOffset,
      anchor: jsonEncode(from.toJson()),
    );
    final pending = _pending;
    if (pending != null) {
      pending.left(origin);
      _writing = _writing.then((_) => _restore());
      return;
    }
    _put(origin);
  }

  /// 在目前這裡又自己讀了 [time]。隔天重開也接著算；滿了就不必再記。
  void readFor(Duration time) {
    if (time == Duration.zero) return;
    final pending = _pending;
    if (pending != null) {
      pending.readFor(time.inMilliseconds);
      return;
    }
    final place = _place;
    if (place == null || place.readMillis >= settledAfter.inMilliseconds) {
      return;
    }
    _put(place.copyWith(readMillis: place.readMillis + time.inMilliseconds));
  }

  /// 書名、作者可能剛被改過，寫在現在的身分底下。
  void _put(ReturnPlace place) {
    final own = place.copyWith(
      bookName: _book.recordName,
      bookAuthor: _book.author,
    );
    _change(own, (dao) => dao.setReturnPlace(own));
  }

  /// 回到原處了。
  void clear() {
    if (_place == null) return;
    _change(
      null,
      (dao) => dao.clearReturnPlace(_book.recordName, _book.author),
    );
  }

  /// 換源：[move] 會把原處搬到新的書名、作者底下，途中不寫。搬成之後由新的
  /// 閱讀頁接著記，這裡不再寫；沒搬成照舊。
  Future<void> handOver(Future<void> Function() move) {
    final moved = _writing.then((_) async {
      await _retrySave();
      if (_pending != null || _retry != null) throw ReadTraceSaveException();
      await move();
      _handedOver = true;
    });
    _writing = moved.catchError((_) {});
    return moved;
  }

  void _change(
    ReturnPlace? place,
    Future<void> Function(ChapterTraceDao) save,
  ) {
    _initialized = true;
    _place = place;
    if (_dao == null) return;
    _writing = _writing.then((_) => _save(save));
  }

  Future<void> _save(Future<void> Function(ChapterTraceDao) save) async {
    if (_handedOver) return;
    try {
      await save(_dao!);
      _retry = null;
    } catch (error, stackTrace) {
      _retry = save;
      AppLog.e('記下原處失敗', error: error, stackTrace: stackTrace);
    }
  }
}

/// 還沒讀到上次的原處。連續幾次跳轉只需要記住一個位置和兩段時間。
class _PendingRead {
  int before = 0;
  ReturnPlace? jump;

  void readFor(int millis) {
    final last = jump;
    if (last == null) {
      before += millis;
    } else if (last.readMillis <
        ReaderReturnPlace.settledAfter.inMilliseconds) {
      jump = last.copyWith(readMillis: last.readMillis + millis);
    }
  }

  void left(ReturnPlace origin) {
    final last = jump;
    if (last == null) {
      jump = origin;
    } else if (last.readMillis <
        ReaderReturnPlace.settledAfter.inMilliseconds) {
      jump = last.copyWith(readMillis: 0);
    } else {
      // 已經在新位置讀滿兩分鐘，之前的原處不再適用。
      before = last.readMillis;
      jump = origin;
    }
  }
}
